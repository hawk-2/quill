//! One trusted local job per isolated process. Only a fully validated draft
//! reaches stdout. The parent discards output unless the process exits zero.
const std = @import("std");
const q = @import("quilldoc");
const pack = @import("pack");
const pdf = @import("pdf");
const pdf_import = @import("pdf_import");
const epub_import = @import("epub_import");
const Job = @import("quill_proto").IngestDraft;

fn id(bytes: []const u8) !q.Id {
    if (bytes.len != 16 or !q.validId(bytes[0..16].*)) return error.InvalidIdentity;
    return bytes[0..16].*;
}
fn optional(s: []const u8) ?[]const u8 {
    return if (s.len == 0) null else s;
}

fn run() !void {
    const a = std.heap.page_allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const temp = arena.allocator();
    const dir = std.fs.cwd();
    const message = try dir.readFileAlloc(temp, "job.pb", 4 << 20);
    var reader = std.Io.Reader.fixed(message);
    const job = try Job.decode(&reader, temp);
    const src = job.source orelse return error.MissingSource;
    if (!job.authorized_ingest) return error.PermissionDenied;
    if (src.blake3.len != 32 or src.bucket.len == 0 or job.nodes.items.len == 0 or job.nodes.items.len > 100000) return error.InvalidJob;
    if (job.max_source_bytes == 0 or job.max_source_bytes > 256 << 20 or job.max_depth == 0 or job.max_depth > 128) return error.InvalidLimits;
    const bytes = try dir.readFileAlloc(a, "source", job.max_source_bytes);
    defer a.free(bytes);
    const snapshot = pack.source.Snapshot{ .name = src.object_name, .generation = src.generation, .bytes = bytes };
    const registration = try pack.source.Registration.register(.{
        .work = job.work,
        .edition = job.edition,
        .filename = job.filename,
        .registered_ms = job.registered_ms,
        .translation = optional(job.translation),
        .abridgment = optional(job.abridgment),
        .rights = .{ .evidence = job.rights_evidence, .ingest = job.authorized_ingest },
    }, .{ .subject = job.uploader, .can_ingest = job.authorized_ingest }, snapshot, job.max_source_bytes);
    if (!std.mem.eql(u8, src.blake3, &registration.digest)) return error.SourceChanged;
    // Reserve the fixed worker budget without eagerly touching every page in Debug.
    const posix = std.posix;
    const workspace = try posix.mmap(null, 388 << 20, posix.PROT.READ | posix.PROT.WRITE, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
    defer posix.munmap(workspace);
    const output = workspace[0 .. 256 << 20];
    const directory = workspace[256 << 20 .. 260 << 20];
    const scratch = workspace[260 << 20 ..];
    var w = q.writer.Writer{ .allocator = a, .output = output, .directory = directory, .document = try id(src.document_id), .revision = try id(src.revision_id) };
    const metadata = q.writer.Metadata{
        .title = job.work,
        .edition = job.edition,
        .authors = job.authors.items,
        .root = try id(job.nodes.items[0].id),
        .language = optional(job.language) orelse "und",
        .rights = job.rights_statement,
        .indexes = undefined,
        .sources = &.{},
    };
    const validation = q.validate.Limits{ .tree_depth = job.max_depth };
    const draft = switch (registration.format) {
        .pdf => blk: {
            const labels = job.pages.items;
            if (labels.len > job.max_pages or labels.len * 2 + 1 != job.nodes.items.len) return error.IdentityMismatch;
            const pages = try temp.alloc(pdf_import.PageIdentity, labels.len);
            for (pages, labels, 0..) |*page, label, i| {
                page.* = .{ .namespace = label.namespace, .correction = optional(label.correction), .boundary = try id(job.nodes.items[i * 2 + 1].id), .paragraph = try id(job.nodes.items[i * 2 + 2].id) };
            }
            pdf.init();
            defer pdf.deinit();
            const result = try pdf_import.convert(&w, registration, snapshot, metadata, pages, .{ .bytes = job.max_source_bytes, .pages = job.max_pages, .glyphs = 262144, .objects = 65536, .pixels = 16000000, .label_bytes = 8192 }, scratch, validation);
            defer result.deinit(a);
            break :blk result.bytes;
        },
        .epub => blk: {
            if (job.max_entries == 0 or job.max_entries > 65536 or job.max_inflated_bytes == 0 or job.max_inflated_bytes > 512 << 20 or job.pages.items.len != 0) return error.InvalidLimits;
            const ids = try temp.alloc(epub_import.Identity, job.nodes.items.len);
            for (ids, job.nodes.items) |*identity, node| identity.* = .{ .id = try id(node.id), .passage = optional(node.passage) };
            break :blk try epub_import.convert(&w, registration, snapshot, metadata, ids, .{ .archive = .{ .bytes = job.max_source_bytes, .entries = job.max_entries, .inflated = job.max_inflated_bytes, .member = 32 << 20, .depth = job.max_depth }, .elements = 500000, .depth = job.max_depth }, scratch, validation);
        },
    };
    try std.fs.File.stdout().writeAll(draft);
}

pub fn main() void {
    run() catch |err| {
        std.debug.print("ingest: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

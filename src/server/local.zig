//! Development entry point. Production never reads this directory or accepts
//! the local credential. Keep originals and catalog files immutable while open.
const std = @import("std");
const backend = @import("backend");
const q = @import("quilldoc");
const Allocator = std.mem.Allocator;
const Publication = backend.catalog.Publication;
const Artifact = backend.catalog.Artifact;
const sample = @embedFile("example");

const Entry = struct {
    file: []const u8,
    original: ?[]const u8 = null,
    verified: bool = false,
    original_display: bool = false,
};
const Object = struct {
    desc: Artifact,
    file: ?std.fs.File,
    modified: i128,

    fn open(dir: std.fs.Dir, path: []const u8) !Object {
        // Only regular files directly under the explicitly configured root.
        if (path.len == 0 or path[0] == '.' or std.mem.indexOfAny(u8, path, "/\\\x00") != null) return error.InvalidPath;
        const f = std.fs.File{ .handle = try std.posix.openat(dir.fd, path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NOFOLLOW = true, .NONBLOCK = true }, 0) };
        errdefer f.close();
        const stat = try f.stat();
        if (stat.kind != .file or stat.size == 0 or stat.size > 256 << 20) return error.InvalidFile;
        var hasher = std.crypto.hash.Blake3.init(.{});
        var buf: [65536]u8 = undefined;
        var offset: u64 = 0;
        while (offset < stat.size) {
            const n = try f.preadAll(buf[0..@min(stat.size - offset, buf.len)], offset);
            if (n == 0) return error.SourceChanged;
            hasher.update(buf[0..n]);
            offset += n;
        }
        var digest: q.Hash = undefined;
        hasher.final(&digest);
        return .{ .desc = .{ .bucket = "local", .object = path, .generation = 1, .bytes = stat.size, .digest = digest }, .file = f, .modified = stat.mtime };
    }
    fn check(self: Object, f: std.fs.File) !void {
        const stat = try f.stat();
        if (stat.mtime != self.modified or stat.size != self.desc.bytes) return error.SourceChanged;
    }
};

const Local = struct {
    dir: std.fs.Dir,
    token: [64]u8,
    items: []Publication,
    objects: std.ArrayList(Object) = .empty,
    guard: std.Thread.Mutex = .{},
    definitions: []const Definition,
    const Definition = struct { input: backend.jobs.Input, max_attempts: u16 };

    const notes = backend.annotations;
    const community = backend.community;
    fn solutions(ctx: *anyopaque, a: Allocator, target: community.Target, action: community.Action) ![]const community.Entry {
        const self = get(ctx);
        if (target.scope.visibility != .private or !std.mem.eql(u8, &target.scope.member, &q.hash("local-operator"))) return error.Forbidden;
        self.guard.lock();
        defer self.guard.unlock();
        const path = try std.fmt.allocPrint(a, ".solutions-{s}.json", .{std.fmt.bytesToHex(try target.partition(), .lower)});
        const raw = self.dir.readFileAlloc(a, path, 8 << 20) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        const items = if (raw) |json| try std.json.parseFromSliceLeaky([]community.Revision, a, json, .{}) else &.{};
        if (items.len > 128) return error.ResourceLimit;
        var last: q.Id = .{0} ** 16;
        for (items) |item| {
            try item.check(target);
            if (std.mem.order(u8, &last, &item.id) != .lt) return error.InvalidSolution;
            last = item.id;
        }
        const id = switch (action) {
            .vote, .moderate, .report, .review => return error.Forbidden,
            .recommended => return error.BadRequest,
            .list => |after| after orelse .{0} ** 16,
            .put => |item| item.id,
        };
        var i: usize = 0;
        while (i < items.len and std.mem.order(u8, &items[i].id, &id) == .lt) i += 1;
        const exists = i < items.len and std.mem.eql(u8, &items[i].id, &id);
        if (action == .list) {
            if (exists) i += 1;
            const selected = items[i..@min(items.len, i + community.page_size)];
            const entries = try a.alloc(community.Entry, selected.len);
            for (entries, selected) |*entry, item| entry.* = .{ .item = item };
            return entries;
        }
        try action.put.check(target);
        if (exists) {
            try items[i].retry(a, action.put);
            return &.{};
        }
        if (items.len >= 128) return error.ResourceLimit;
        const updated = try a.alloc(community.Revision, items.len + 1);
        @memcpy(updated[0..i], items[0..i]);
        updated[i] = action.put;
        @memcpy(updated[i + 1 ..], items[i..]);
        const json = try std.json.Stringify.valueAlloc(a, updated, .{});
        if (json.len > 8 << 20) return error.ResourceLimit;
        try write(self.dir, path, json);
        return &.{};
    }
    fn annotations(ctx: *anyopaque, a: Allocator, scope: notes.Scope, action: notes.Action) ![]const notes.Note {
        const self = get(ctx);
        if (scope.visibility != .private or !std.mem.eql(u8, &scope.member, &q.hash("local-operator"))) return error.Forbidden;
        self.guard.lock();
        defer self.guard.unlock();
        const path = try std.fmt.allocPrint(a, ".annotations-{s}.json", .{std.fmt.bytesToHex(try scope.partition(), .lower)});
        const raw = self.dir.readFileAlloc(a, path, 8 << 20) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        const items = if (raw) |json| try std.json.parseFromSliceLeaky([]notes.Note, a, json, .{}) else &.{};
        for (items) |item| try item.check(scope);
        const id = switch (action) {
            .put => |note| note.id,
            .remove => |key| key,
            .list => |cursor| cursor orelse .{0} ** 16,
        };
        var i: usize = 0;
        while (i < items.len and std.mem.order(u8, &items[i].id, &id) == .lt) i += 1;
        const exists = i < items.len and std.mem.eql(u8, &items[i].id, &id);
        if (action == .list) {
            if (exists) i += 1;
            return items[i..@min(items.len, i + notes.page_size)];
        }
        var updated: std.ArrayList(notes.Note) = .empty;
        try updated.appendSlice(a, items[0..i]);
        if (action == .put) {
            try action.put.check(scope);
            if (exists) {
                if (!items[i].same(action.put)) return error.Conflict;
                return &.{};
            }
            if (items.len >= 512) return error.ResourceLimit;
            try updated.append(a, action.put);
        } else if (!exists) return &.{};
        try updated.appendSlice(a, items[i + @as(usize, @intFromBool(exists)) ..]);
        const json = try std.json.Stringify.valueAlloc(a, updated.items, .{});
        if (json.len > 8 << 20) return error.ResourceLimit;
        try write(self.dir, path, json);
        return &.{};
    }

    fn job(ctx: *anyopaque, a: Allocator, uid: []const u8, key: q.Hash, action: backend.jobs.Action) !backend.jobs.Job {
        if (!std.mem.eql(u8, uid, "local-operator")) return error.Forbidden;
        const self = get(ctx);
        self.guard.lock();
        defer self.guard.unlock();
        const definition = for (self.definitions) |d| {
            if (std.mem.eql(u8, &key, &try d.input.key())) break d;
        } else return error.NotFound;
        const path = try std.fmt.allocPrint(a, "jobs/{s}.json", .{std.fmt.bytesToHex(key, .lower)});
        const bytes = self.dir.readFileAlloc(a, path, 65536) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        var record = if (bytes) |json| try std.json.parseFromSliceLeaky(backend.jobs.Job, a, json, .{}) else blk: {
            if (action != .enqueue) return error.NotFound;
            break :blk backend.jobs.Job{ .input = definition.input, .max_attempts = definition.max_attempts };
        };
        if (!std.mem.eql(u8, &key, &try record.input.key())) return error.InvalidJob;
        if (action == .cancel) try record.apply(.cancel, std.time.timestamp());
        if (bytes == null or action == .cancel) try write(self.dir, path, try std.json.Stringify.valueAlloc(a, record, .{}));
        return record;
    }

    fn get(ctx: *anyopaque) *Local {
        return @ptrCast(@alignCast(ctx));
    }
    fn verify(ctx: *anyopaque, _: Allocator, token: []const u8) !backend.auth.Identity {
        if (token.len != 64 or !std.crypto.timing_safe.eql([64]u8, token[0..64].*, get(ctx).token)) return error.Unauthorized;
        return .{ .uid = "local-operator", .provider = .local, .expires_at = std.math.maxInt(i64) };
    }
    fn member(_: *anyopaque, _: Allocator, uid: []const u8) !?backend.auth.Membership {
        if (!std.mem.eql(u8, uid, "local-operator")) return null;
        return .{ .state = .approved, .operator = true };
    }
    fn current(ctx: *anyopaque, _: Allocator, _: []const u8, id: q.Id) !?Publication {
        for (get(ctx).items) |item| if (std.mem.eql(u8, &item.document, &id)) return item;
        return null;
    }
    fn list(ctx: *anyopaque, a: Allocator, _: []const u8, limit: u8, cursor: ?[]const u8) !backend.catalog.Page {
        const items = get(ctx).items;
        const start = if (cursor) |s| std.fmt.parseInt(usize, s, 10) catch return error.BadRequest else 0;
        if (start > items.len) return error.BadRequest;
        const end = @min(items.len, start + limit);
        return .{ .items = items[start..end], .next = if (end == items.len) null else try std.fmt.allocPrint(a, "{d}", .{end}) };
    }
    fn commit(_: *anyopaque, _: []const u8, _: ?backend.catalog.Expectation, _: Publication) !void {
        return error.ReadOnly;
    }
    fn read(ctx: *anyopaque, artifact: Artifact, offset: u64, dst: []u8) !backend.artifacts.Store.Receipt {
        for (get(ctx).objects.items) |obj| {
            if (!std.mem.eql(u8, &obj.desc.digest, &artifact.digest)) continue;
            if (obj.file) |file| {
                try obj.check(file);
                if (try file.preadAll(dst, offset) != dst.len) return error.SourceChanged;
                try obj.check(file);
            } else @memcpy(dst, sample[offset..][0..dst.len]);
            return .{ .generation = obj.desc.generation, .offset = offset, .total = obj.desc.bytes, .count = dst.len };
        }
        return error.NotFound;
    }

    fn load(self: *Local, a: Allocator, entry: ?Entry, scratch: []u8) !Publication {
        const object = if (entry) |e| try Object.open(self.dir, e.file) else Object{
            .desc = .{ .bucket = "local", .object = "example", .bytes = sample.len, .digest = q.hash(sample), .generation = 1 },
            .file = null,
            .modified = 0,
        };
        try self.objects.append(a, object);
        var mapping = if (object.file) |f| try q.reader.Mapping.init(f, 256 << 20) else null;
        defer if (mapping) |*m| m.deinit();
        const data: []const u8 = if (mapping) |m| m.data else sample;
        try q.validate.structure(data, scratch, .{});
        var reader = try q.reader.Reader.open(std.heap.page_allocator, q.reader.Source.bytes(data), .{}, &.{});
        defer reader.deinit();
        const manifest = try reader.read(1, .manifest, scratch[0 .. 16 << 20], scratch[16 << 20 ..]);
        const fields = try q.schema.Manifest.parse(manifest, reader.header, std.mem.bytesAsSlice(u32, @as([]align(4) u8, @alignCast(scratch[16 << 20 ..]))));
        var original: ?Artifact = null;
        if (entry) |e| {
            if (e.original_display) {
                const source = try Object.open(self.dir, e.original orelse return error.OriginalRequired);
                try self.objects.append(a, source);
                var registered = false;
                var sources = fields.sources.children();
                while (sources.rest.len != 0) {
                    const record = try q.schema.Source.parse(try sources.next());
                    if (std.mem.eql(u8, &record.digest, &source.desc.digest)) registered = true;
                }
                if (!registered) return error.OriginalMismatch;
                original = source.desc;
            }
        }
        const item = Publication{
            .document = reader.header.document,
            .revision = reader.header.revision,
            .title = try a.dupe(u8, fields.title),
            .edition = try a.dupe(u8, fields.edition),
            .artifact = object.desc,
            .search = object.desc,
            .original = original,
            .hunter_distribution = true,
            .original_display = original != null,
            .state = if (entry) |e| if (e.verified) .verified else .unreviewed else .authored,
        };
        try item.readable();
        return item;
    }
};

fn write(dir: std.fs.Dir, path: []const u8, bytes: []const u8) !void {
    var buf: [4096]u8 = undefined;
    var file = try dir.atomicFile(path, .{ .mode = 0o600, .write_buffer = &buf });
    defer file.deinit();
    try file.file_writer.interface.writeAll(bytes);
    try file.finish();
}

pub fn main() !void {
    const port = try std.fmt.parseInt(u16, std.posix.getenv("PORT") orelse "8080", 10);
    if (port == 0) return error.InvalidPort;
    const cwd = std.fs.cwd();
    const root = std.posix.getenv("QUILL_LOCAL_DIR") orelse ".quill-local";
    try cwd.makePath(root);
    var dir = try cwd.openDir(root, .{});
    defer dir.close();
    const lock = try dir.createFile(".lock", .{ .lock = .exclusive, .lock_nonblocking = true, .truncate = false, .mode = 0o600 });
    defer lock.close();
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const raw = dir.readFileAlloc(a, "catalog.json", 1 << 20) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    const entries = if (raw) |json| try std.json.parseFromSliceLeaky([]const Entry, a, json, .{}) else null;
    const count = if (entries) |items| items.len else 1;
    if (count > 128) return error.CatalogLimit;
    var secret: [32]u8 = undefined;
    std.crypto.random.bytes(&secret);
    const definitions = dir.readFileAlloc(a, "jobs.json", 1 << 20) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    const jobs = if (definitions) |json| try std.json.parseFromSliceLeaky([]const Local.Definition, a, json, .{}) else &.{};
    if (jobs.len > 256) return error.JobLimit;
    if (jobs.len != 0) try dir.makePath("jobs");
    for (jobs) |definition| {
        if (definition.max_attempts == 0) return error.InvalidJob;
        std.debug.print("Local {s} job {s}\n", .{ @tagName(definition.input.stage), std.fmt.bytesToHex(try definition.input.key(), .lower) });
    }
    var local = Local{ .definitions = jobs, .dir = dir, .token = std.fmt.bytesToHex(secret, .lower), .items = try a.alloc(Publication, count) };
    defer for (local.objects.items) |obj| if (obj.file) |f| f.close();
    {
        const posix = std.posix;
        const scratch = try posix.mmap(null, 128 << 20, posix.PROT.READ | posix.PROT.WRITE, .{ .TYPE = .PRIVATE, .ANONYMOUS = true }, -1, 0);
        defer posix.munmap(scratch);
        for (local.items, 0..) |*item, i| {
            item.* = try local.load(a, if (entries) |items| items[i] else null, scratch);
            for (local.items[0..i]) |earlier| if (std.mem.eql(u8, &item.document, &earlier.document)) return error.DuplicateDocument;
        }
    }
    try write(dir, ".token", &local.token);
    var app = backend.App{
        .solutions = .{ .context = &local, .perform = Local.solutions },
        .annotations = .{ .context = &local, .perform = Local.annotations },
        .jobs = .{ .context = &local, .perform = Local.job },
        .authority = .{ .local_only = true, .context = &local, .verify = Local.verify, .membership = Local.member },
        .publications = .{ .context = &local, .list = Local.list, .current = Local.current, .commit = Local.commit },
        .objects = .{ .context = &local, .read = Local.read },
        .max_range = 16 << 20,
    };
    std.debug.print("Quill local on http://127.0.0.1:{d} with {d} documents. Bearer credential in {s}/.token\n", .{ port, count, root });
    try app.listen(std.heap.smp_allocator, .localhost(port));
}

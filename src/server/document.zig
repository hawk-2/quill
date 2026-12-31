const std = @import("std");
const q = @import("quilldoc");
const catalog = @import("../catalog/publication.zig");
const storage = @import("../storage/artifacts.zig");

const Source = struct {
    store: storage.Store,
    artifact: catalog.Artifact,
    budget: usize = 128,
    bytes: usize = 32 << 20,

    fn read(ptr: *const anyopaque, offset: u64, dst: []u8) q.reader.Source.Error!usize {
        const self: *Source = @ptrCast(@alignCast(@constCast(ptr)));
        if (self.budget == 0 or dst.len > self.bytes) return error.Io;
        self.budget -= 1;
        self.bytes -= dst.len;
        self.store.range(self.artifact, offset, dst) catch |err| switch (err) {
            error.SourceChanged => return error.RevisionChanged,
            else => return error.Io,
        };
        return dst.len;
    }
};

/// The source, reader, query buffers and all results live in the request
/// arena. Do not move the source after the reader captures its address.
pub fn open(a: std.mem.Allocator, store: storage.Store, publication: catalog.Publication) !q.query.Query {
    const source = try a.create(Source);
    source.* = .{ .store = store, .artifact = publication.artifact };
    const reader = try a.create(q.reader.Reader);
    reader.* = try q.reader.Reader.open(a, .{ .size = source.artifact.bytes, .context = source, .readFn = Source.read }, .{}, &.{});
    errdefer reader.deinit();
    if (!std.mem.eql(u8, &reader.header.document, &publication.document) or !std.mem.eql(u8, &reader.header.revision, &publication.revision)) return error.SourceChanged;
    return q.query.Query.init(reader, try a.alloc(u8, 16 << 20), try a.alloc(u8, (4 << 20) + (64 << 10)), .{ .references = 8192, .nodes = 2048 });
}

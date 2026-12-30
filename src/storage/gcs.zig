const std = @import("std");
const q = @import("quilldoc");
const google = @import("google.zig");
const Artifact = @import("../catalog/publication.zig").Artifact;
const Store = @import("artifacts.zig").Store;

pub const Gcs = struct {
    allocator: std.mem.Allocator,
    transport: google.Transport,
    bucket: []const u8,

    pub fn store(self: *Gcs) Store {
        return .{ .context = self, .read = read };
    }

    fn read(ctx: *anyopaque, artifact: Artifact, offset: u64, dst: []u8) !Store.Receipt {
        const self: *Gcs = @ptrCast(@alignCast(ctx));
        if (!std.mem.eql(u8, self.bucket, artifact.bucket)) return error.InvalidArtifact;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "/storage/v1/b/{s}/o/{s}?alt=media&generation={d}&ifGenerationMatch={d}", .{ try google.segment(a, self.bucket), try google.segment(a, artifact.object), artifact.generation, artifact.generation });
        const end = offset + dst.len - 1;
        const range = try std.fmt.allocPrint(a, "bytes={d}-{d}", .{ offset, end });
        const response = try self.transport.call(a, .{ .service = .storage, .method = .GET, .path = path, .range = range, .limit = @max(dst.len, 4096) });
        if (response.status == 412 or response.status == 404) return error.SourceChanged;
        if (response.status != 206 or response.body.len != dst.len) return error.InvalidResponse;
        const expected = try std.fmt.allocPrint(a, "bytes {d}-{d}/{d}", .{ offset, end, artifact.bytes });
        if (!std.mem.eql(u8, response.range orelse return error.InvalidResponse, expected)) return error.SourceChanged;
        const version = std.fmt.parseInt(u64, response.generation orelse return error.InvalidResponse, 10) catch return error.InvalidResponse;
        if (version != artifact.generation) return error.SourceChanged;
        @memcpy(dst, response.body);
        return .{ .generation = version, .offset = offset, .count = dst.len, .total = artifact.bytes };
    }

    /// Caller retains the object name and configured bucket. Only create a
    /// new immutable generation. A conflict requires independent reconciliation.
    pub fn create(self: *Gcs, name: []const u8, bytes: []const u8) !Artifact {
        if (bytes.len == 0 or bytes.len > 256 << 20) return error.ArtifactLimit;
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "/upload/storage/v1/b/{s}/o?uploadType=media&ifGenerationMatch=0&name={s}", .{ try google.segment(a, self.bucket), try google.segment(a, name) });
        const reply = try self.transport.call(a, .{ .service = .storage, .method = .POST, .path = path, .content_type = "application/octet-stream", .body = bytes, .limit = 65536 });
        if (reply.status == 412) return error.AlreadyExists;
        if (reply.status != 200) return error.UploadFailed;
        const Object = struct { bucket: []const u8, name: []const u8, generation: []const u8, size: []const u8 };
        const obj = try std.json.parseFromSliceLeaky(Object, a, reply.body, .{ .ignore_unknown_fields = true });
        const generation = try std.fmt.parseInt(u64, obj.generation, 10);
        if (generation == 0 or try std.fmt.parseInt(u64, obj.size, 10) != bytes.len or !std.mem.eql(u8, self.bucket, obj.bucket) or !std.mem.eql(u8, name, obj.name)) return error.InvalidResponse;
        return .{ .bucket = self.bucket, .object = name, .generation = generation, .digest = q.hash(bytes), .bytes = bytes.len };
    }
};

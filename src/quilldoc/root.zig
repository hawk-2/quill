const std = @import("std");

pub const Hash = [32]u8;
pub const Id = [16]u8;

pub fn hash(bytes: []const u8) Hash {
    var digest: Hash = undefined;
    std.crypto.hash.Blake3.hash(bytes, &digest, .{});
    return digest;
}

pub const cbor = @import("cbor.zig");
pub const schema = @import("schema.zig");
pub const index = @import("index.zig");
pub const writer = @import("writer.zig");
pub const validate = @import("validate.zig");
pub const wire = @import("wire.zig");
pub const frame = @import("frame.zig");

pub fn validId(id: Id) bool {
    return id[6] >> 4 == 7 and id[8] >> 6 == 2;
}

test {
    _ = cbor;
    _ = schema;
    _ = index;
    _ = wire;
    _ = frame;
}

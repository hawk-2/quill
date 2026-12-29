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
pub const reader = @import("reader.zig");
pub const query = @import("query.zig");
pub const frame = @import("frame.zig");

pub fn validId(id: Id) bool {
    return id[6] >> 4 == 7 and id[8] >> 6 == 2;
}

test {
    _ = cbor;
    _ = @import("language.zig");
    _ = schema;
    _ = index;
    _ = wire;
    _ = frame;
}

/// Generate once when creating a logical object. The caller persists the ID and
/// supplies it on later writes. Pass the platform CSPRNG in production.
pub fn newId(unix_ms: u48, random: std.Random) Id {
    var id: Id = undefined;
    std.mem.writeInt(u48, id[0..6], unix_ms, .big);
    random.bytes(id[6..]);
    id[6] = 0x70 | (id[6] & 0xf);
    id[8] = 0x80 | (id[8] & 0x3f);
    return id;
}

test "UUIDv7 preserves millisecond byte order and independent random tails" {
    var prng = std.Random.DefaultPrng.init(1234);
    const a = newId(0x0123456789ab, prng.random());
    const b = newId(0x0123456789ab, prng.random());
    try std.testing.expect(validId(a) and validId(b));
    try std.testing.expectEqualSlices(u8, &.{ 1, 0x23, 0x45, 0x67, 0x89, 0xab }, a[0..6]);
    try std.testing.expect(!std.mem.eql(u8, &a, &b));
}

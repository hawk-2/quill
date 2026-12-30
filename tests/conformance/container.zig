const std = @import("std");
const q = @import("quilldoc");

test "BLAKE3 empty input reference vector" {
    try std.testing.expectEqualStrings("af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262", &std.fmt.bytesToHex(q.hash(""), .lower));
}

const w = q.wire;
const golden = @embedFile("minimal.quilldoc");
const t = std.testing;

test "independent root-only layout and exact field encoding" {
    try t.expectEqualStrings("67878fc3e11b12ac306a011875b40f42a73f2d48403cfaf3b9c73cf10e86231c", &std.fmt.bytesToHex(q.hash(golden), .lower));
    const h = try w.verifyLayout(t.allocator, golden, .{});
    var hdr: [128]u8 = undefined;
    try h.write(&hdr);
    try t.expectEqualSlices(u8, golden[0..128], &hdr);
    var buf: [128]u8 = undefined;
    for (0..12) |i| {
        const bytes = golden[@as(usize, @intCast(h.directory_offset)) + i * 64 ..][0..64];
        const e = try w.Entry.parse(bytes);
        var encoded: [64]u8 = undefined;
        try e.write(&encoded);
        try t.expectEqualSlices(u8, bytes, &encoded);
        const start: usize = @intCast(e.offset);
        const end = start + @as(usize, @intCast(e.stored));
        try e.decode(t.allocator, golden[start..end], buf[0..@intCast(e.decoded)]);
    }
}

test "truncations and low-bit mutations obey version and integrity rules" {
    var file = golden[0..golden.len].*;
    for (0..file.len) |i| {
        try t.expectError(error.InvalidFormat, w.verifyLayout(t.allocator, file[0..i], .{}));
        // UUIDs are checked against the manifest in the schema layer.
        if (i >= 56 and i < 88) continue;
        file[i] ^= 1;
        if (i == 10 or i == 11) {
            const header = try w.verifyLayout(t.allocator, &file, .{});
            try t.expectEqual(@as(u16, if (i == 10) 1 else 256), header.minor);
            file[i] ^= 1;
            continue;
        }
        if (w.verifyLayout(t.allocator, &file, .{})) |_| return error.AcceptedMutation else |err| switch (err) {
            error.InvalidFormat, error.Integrity, error.Unsupported => {},
            else => return err,
        }
        file[i] ^= 1;
    }
}

test "rehashed directory cannot authorize overlap, duplicate IDs or wrapping offsets" {
    for ([_]u8{ 0, 1, 2 }) |mutation| {
        var file = golden[0..golden.len].*;
        const dir = file[file.len - 768 ..];
        switch (mutation) {
            0 => w.put(u32, dir[64..], 1),
            1 => w.put(u64, dir[72..], 128),
            else => w.put(u64, dir[72..], std.math.maxInt(u64) - 7),
        }
        @memcpy(file[88..120], &q.hash(dir));
        try t.expectError(error.InvalidFormat, w.verifyLayout(t.allocator, &file, .{}));
    }
    for ([_]w.Limits{ .{ .entries = 11 }, .{ .file_bytes = 100 }, .{ .decoded_bytes = 20 }, .{ .scratch_bytes = 1 } }) |limits|
        try t.expectError(error.ResourceLimit, w.verifyLayout(t.allocator, golden, limits));
}

fn chunk(id: u32, kind: u16) ![]const u8 {
    return rawFixtureChunk(golden, id, kind);
}

fn rawFixtureChunk(file: []const u8, id: u32, kind: u16) ![]const u8 {
    const h = try w.verifyLayout(t.allocator, file, .{});
    const dir = file[@intCast(h.directory_offset)..];
    if (id == 0 or id > dir.len / 64) return error.UnresolvedReference;
    const e = try w.Entry.parse(dir[(id - 1) * 64 ..][0..64]);
    if (e.kind != kind or e.id != id or e.codec != 0) return error.InvalidFormat;
    return file[@intCast(e.offset)..][0..@intCast(e.stored)];
}

test "manifest roots resolve ordinal zero and exact node envelope" {
    const h = try w.verifyLayout(t.allocator, golden, .{});
    const manifest = try q.schema.Manifest.parse(try chunk(1, 1), h, &.{});
    try t.expectEqualStrings("Q", manifest.title);
    for (manifest.indexes, 1..) |id, k| {
        const kind: q.index.Kind = @enumFromInt(k);
        var storage: [1]q.index.Descriptor = undefined;
        const root = try q.index.Root.parse(kind, try chunk(id, 2), &storage);
        const key = q.index.Key{ .first = if (k == 1) &manifest.root else "" };
        const d = try root.select(key) orelse {
            try t.expect(k != 1 and k != 8);
            continue;
        };
        const page = try q.index.Page.parse(kind, try chunk(d.chunk, 3), d.fence);
        const value = try page.find(key) orelse return error.UnresolvedReference;
        if (kind == .reading) {
            try t.expectEqualSlices(u8, &manifest.root, value);
        } else {
            try t.expectEqual(q.index.Kind.node, kind);
            const bytes = try chunk(w.read(u32, value), 4);
            try t.expectEqual(0, w.read(u32, value[4..]));
            try t.expectEqual(bytes.len, w.read(u32, value[8..]));
            const record = try q.schema.Record.parse(bytes, &.{});
            try t.expectEqual(q.schema.NodeType.document, record.kind);
            try t.expectEqual(manifest.root, record.id);
        }
    }
}

test "malformed page packing and mismatched fences" {
    const raw = try chunk(10, 3);
    var b: [52]u8 = undefined;
    @memcpy(&b, raw);
    try t.expectError(error.InvalidFormat, q.index.Page.parse(.node, &b, ""));
    for ([_]usize{ 8, 12, 16, 20 }) |off| {
        b[off] ^= 1;
        try t.expectError(error.InvalidFormat, q.index.Page.parse(.node, &b, b[24..40]));
        b[off] ^= 1;
    }
}

test "reconstruct all minimal chunks and compare every byte" {
    const h = try w.verifyLayout(t.allocator, golden, .{});
    const m = try q.schema.Manifest.parse(try chunk(1, 1), h, &.{});
    var out: [golden.len]u8 = undefined;
    @memset(&out, 0xaa);
    var dir: [768]u8 = undefined;
    var writer = q.writer.Writer{ .allocator = t.allocator, .output = &out, .directory = &dir, .document = h.document, .revision = h.revision };
    var buf: [256]u8 = undefined;
    try q.writer.manifest(&writer, .{ .root = m.root, .title = "Q", .authors = &.{}, .edition = "", .language = "und", .rights = "", .indexes = .{ 2, 3, 4, 5, 6, 7, 8, 9 }, .sources = &.{} });
    const zero = [_]u8{0} ** 8;
    for (1..9) |k| {
        const descriptors: []const q.index.Descriptor = switch (k) {
            1 => &.{.{ .chunk = 10, .fence = &m.root }},
            8 => &.{.{ .chunk = 11, .fence = &zero }},
            else => &.{},
        };
        try writer.append(@intCast(k + 1), .index_root, .raw, try q.index.writeRoot(&buf, @enumFromInt(k), descriptors));
    }
    var loc = [_]u8{0} ** 12;
    w.put(u32, &loc, 12);
    w.put(u32, loc[8..], 29);
    try writer.append(10, .index_page, .raw, try q.index.writePage(&buf, .node, &.{.{ .key = &m.root, .value = &loc }}));
    try writer.append(11, .index_page, .raw, try q.index.writePage(&buf, .reading, &.{.{ .key = &zero, .value = &m.root }}));
    try writer.append(12, .semantic, .raw, try q.schema.writeRecord(&buf, m.root, .document, "\xa2\x01\x80\x02\x60", &.{}));
    var scratch: [32768]u8 = undefined;
    try t.expectEqualSlices(u8, golden, try writer.finish(&scratch, .{}));
}

test "compressed bytes are checked before decompression" {
    var out: [2048]u8 = undefined;
    var dir: [128]u8 = undefined;
    const h = try w.Header.parse(golden, golden.len, .{});
    var writer = q.writer.Writer{ .allocator = t.allocator, .output = &out, .directory = &dir, .document = h.document, .revision = h.revision };
    try writer.append(1, .manifest, .raw, try chunk(1, 1));
    try writer.append(12, .semantic, .zstd, try chunk(12, 4));
    _ = try w.verifyLayout(t.allocator, try writer.finishLayout(), .{});
    const e = try w.Entry.parse(dir[64..128]);
    var buf: [29]u8 = undefined;
    const stored = out[@intCast(e.offset)..][0..@intCast(e.stored)];
    try e.decode(t.allocator, stored, &buf);
    try t.expectEqualSlices(u8, try chunk(12, 4), &buf);
    stored[0] ^= 1;
    try t.expectError(error.Integrity, e.decode(t.allocator, stored, &buf));
}

test "validate entire minimal structure under bounded scratch" {
    var buf: [32768]u8 = undefined;
    try q.validate.structure(golden, &buf, .{});
    try t.expectError(error.ResourceLimit, q.validate.structure(golden, buf[0..10], .{}));
    try t.expectError(error.ResourceLimit, q.validate.structure(golden, &buf, .{ .references = 0 }));
    var file = golden[0..golden.len].*;
    file[56] ^= 1;
    try t.expectError(error.InvalidFormat, q.validate.structure(&file, &buf, .{}));
}

fn replaceChunk(file: []u8, id: usize) void {
    const dir = file[file.len - 768 ..];
    const entry = dir[(id - 1) * 64 ..][0..64];
    const start: usize = @intCast(w.read(u64, entry[8..]));
    const len: usize = @intCast(w.read(u64, entry[16..]));
    @memcpy(entry[32..64], &q.hash(file[start..][0..len]));
    @memcpy(file[88..120], &q.hash(dir));
}

test "rehashed node location, reading identity and record envelope mutations" {
    var scratch: [32768]u8 = undefined;
    for ([_]usize{ 10, 11, 12 }, [_]usize{ 44, 47, 0 }) |id, offset| {
        var file = golden[0..golden.len].*;
        const entry = file[file.len - 768 + (id - 1) * 64 ..];
        const start: usize = @intCast(w.read(u64, entry[8..]));
        file[start + offset] ^= 1;
        replaceChunk(&file, id);
        _ = try w.verifyLayout(t.allocator, &file, .{});
        try t.expectError(error.InvalidFormat, q.validate.structure(&file, &scratch, .{}));
    }
}

fn fuzzOne(_: void, bytes: []const u8) !void {
    if (bytes.len > 65536) return;
    var scratch: [32768]u8 = undefined;
    q.validate.structure(bytes, &scratch, .{}) catch |err| switch (err) {
        error.InvalidFormat, error.ResourceLimit, error.Unsupported, error.Integrity, error.UnresolvedReference => {},
        else => return err,
    };
    _ = q.cbor.parse(bytes) catch |err| switch (err) {
        error.InvalidFormat, error.ResourceLimit => null,
    };
    var out: [29]u8 = undefined;
    q.frame.decode(t.allocator, bytes, &out) catch |err| switch (err) {
        error.InvalidFormat, error.ResourceLimit => {},
    };
}

test "fuzz bounded container, CBOR and frame decoders" {
    try t.fuzz({}, fuzzOne, .{ .corpus = &.{ golden, "\xa2\x01\x80\x02\x60", "\x28\xb5\x2f\xfd" } });
}

test "chapter with Unicode verse, cross-page segments and structural failures" {
    var scratch: [32768]u8 = undefined;
    try q.validate.structure(@embedFile("literary.quilldoc"), &scratch, .{});
    inline for (.{ "cycle", "duplicate", "utf8", "segment" }) |name| {
        const file = @embedFile(name ++ ".quilldoc");
        _ = try w.verifyLayout(t.allocator, file, .{});
        try t.expectError(error.InvalidFormat, q.validate.structure(file, &scratch, .{}));
    }
    try t.expectError(error.UnresolvedReference, q.validate.structure(@embedFile("missing.quilldoc"), &scratch, .{}));
}

test "repeated page labels, split assets, shared instructions, tables and corrections" {
    var scratch: [131072]u8 = undefined;
    try q.validate.structure(@embedFile("previous.quilldoc"), &scratch, .{});
    try q.validate.structure(@embedFile("textbook.quilldoc"), &scratch, .{});
    try t.expectError(error.Integrity, q.validate.structure(@embedFile("asset.quilldoc"), &scratch, .{}));
    try t.expectError(error.UnresolvedReference, q.validate.structure(@embedFile("source.quilldoc"), &scratch, .{}));
    try t.expectError(error.InvalidFormat, q.validate.structure(@embedFile("grid.quilldoc"), &scratch, .{}));
    try t.expectError(error.InvalidFormat, q.validate.structure(@embedFile("row.quilldoc"), &scratch, .{}));
    try t.expectError(error.InvalidFormat, q.validate.structure(@embedFile("scope.quilldoc"), &scratch, .{}));
}

test "revision mappings require exact predecessor and existing old nodes" {
    var scratch: [262144]u8 = undefined;
    const prev = @embedFile("previous.quilldoc");
    const next = @embedFile("textbook.quilldoc");
    try q.validate.correction(prev, next, &scratch, .{});
    try t.expectError(error.InvalidFormat, q.validate.correction(golden, next, &scratch, .{}));
    var file = next[0..next.len].*;
    const dir = file[@intCast(w.read(u64, file[40..]))..];
    const map = dir[dir.len - 64 ..];
    const off: usize = @intCast(w.read(u64, map[8..]));
    // First map key 1, final byte of the old UUID.
    file[off + 19] = 99;
    const len: usize = @intCast(w.read(u64, map[16..]));
    @memcpy(map[32..64], &q.hash(file[off..][0..len]));
    @memcpy(file[88..120], &q.hash(dir));
    try q.validate.structure(&file, &scratch, .{});
    try t.expectError(error.UnresolvedReference, q.validate.correction(prev, &file, &scratch, .{}));
}

test "later minor header extension is skipped only with supported requirements" {
    var file: [golden.len + 8]u8 = undefined;
    @memcpy(file[0..128], golden[0..128]);
    @memset(file[128..136], 0xe1);
    @memcpy(file[136..], golden[128..]);
    w.put(u16, file[10..], 1);
    w.put(u32, file[12..], 136);
    w.put(u64, file[24..], 1);
    w.put(u64, file[32..], file.len);
    w.put(u64, file[40..], file.len - 768);
    const dir = file[file.len - 768 ..];
    for (0..12) |i| {
        const pos = dir[64 * i + 8 ..];
        w.put(u64, pos, w.read(u64, pos) + 8);
    }
    @memcpy(file[88..120], &q.hash(dir));
    var scratch: [32768]u8 = undefined;
    try q.validate.structure(&file, &scratch, .{});
    file[16] = 1;
    try t.expectError(error.Unsupported, q.validate.structure(&file, &scratch, .{}));
    file[16] = 0;
    w.put(u32, file[12..], 137);
    try t.expectError(error.InvalidFormat, q.validate.structure(&file, &scratch, .{}));
}

test "typed revision writer matches independent correction bytes" {
    const next = @embedFile("textbook.quilldoc");
    const entry = try w.Entry.parse(next[next.len - 64 ..][0..64]);
    var buf: [256]u8 = undefined;
    var ids: [5]q.Id = undefined;
    for (&ids, [_]u8{ 17, 7, 8, 18, 21 }) |*id, n| {
        id.* = next[56..72].*;
        id[15] = n;
    }
    var merged = ids[3];
    merged[15] = 19;
    var deleted = ids[3];
    deleted[15] = 20;
    const encoded = try q.writer.revisionMap(&buf, &.{
        .{ .old = ids[0], .replacements = ids[1..3], .kind = .split },
        .{ .old = ids[3], .replacements = ids[4..], .kind = .merged },
        .{ .old = merged, .replacements = ids[4..], .kind = .merged },
        .{ .old = deleted, .replacements = &.{}, .kind = .deleted },
    });
    try t.expectEqualSlices(u8, next[@intCast(entry.offset)..][0..@intCast(entry.decoded)], encoded);
    try t.expectError(error.InvalidFormat, q.writer.revisionMap(&buf, &.{.{ .old = ids[0], .replacements = ids[1..3], .kind = .deleted }}));
}

test "finalization checks graph and source identity before returning a document" {
    var out: [1024]u8 = undefined;
    var dir: [64]u8 = undefined;
    var scratch: [16384]u8 = undefined;
    const h = try w.Header.parse(golden, golden.len, .{});
    var writer = q.writer.Writer{ .allocator = t.allocator, .output = &out, .directory = &dir, .document = h.document, .revision = h.revision };
    const source = q.schema.Source{ .id = 1, .digest = q.hash("source"), .label = "sample", .media_type = "text/plain", .uri = "urn:example" };
    var m = q.writer.Metadata{ .title = "T", .language = "en", .edition = "1", .authors = &.{"A"}, .rights = "Synthetic", .root = h.document, .sources = &.{ source, source }, .indexes = .{ 2, 3, 4, 5, 6, 7, 8, 9 } };
    try t.expectError(error.InvalidFormat, q.writer.manifest(&writer, m));
    m.sources = &.{source};
    try q.writer.manifest(&writer, m);
    try t.expectError(error.UnresolvedReference, writer.finish(&scratch, .{}));
}

test "repeated split targets and a one-sided merge are invalid" {
    const next = @embedFile("textbook.quilldoc");
    var scratch: [131072]u8 = undefined;
    for ([_]usize{ 55, 97 }, [_]u8{ 7, 1 }) |pos, value| {
        var file = next[0..next.len].*;
        const dir = file[@intCast(w.read(u64, file[40..]))..];
        const entry = dir[dir.len - 64 ..];
        const offset: usize = @intCast(w.read(u64, entry[8..]));
        const map = file[offset..][0..@intCast(w.read(u64, entry[16..]))];
        try t.expectEqual(@as(u8, if (pos == 55) 8 else 3), map[pos]);
        map[pos] = value;
        @memcpy(entry[32..64], &q.hash(map));
        @memcpy(file[88..120], &q.hash(dir));
        try t.expectError(error.InvalidFormat, q.validate.structure(&file, &scratch, .{}));
    }
    try t.expectError(error.ResourceLimit, q.validate.structure(next, &scratch, .{ .semantic_scan_bytes = 1 }));
}

test "seeded mutation fuzzing reaches chunk parsers through valid hashes" {
    const input = @embedFile("textbook.quilldoc");
    const dir_off: usize = @intCast(w.read(u64, input[40..]));
    const count = (input.len - dir_off) / 64;
    var file: [input.len]u8 = undefined;
    var scratch: [131072]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(0x5155494c4c);
    const random = prng.random();
    var rejected: usize = 0;
    for (0..512) |i| {
        @memcpy(&file, input);
        const dir = file[dir_off..];
        const entry = dir[(i % count) * 64 ..][0..64];
        const start: usize = @intCast(w.read(u64, entry[8..]));
        const len: usize = @intCast(w.read(u64, entry[16..]));
        const payload = file[start..][0..len];
        for (0..random.intRangeAtMost(u8, 1, 4)) |_| {
            const pos = random.uintLessThan(usize, len);
            payload[pos] ^= @as(u8, 1) << random.int(u3);
        }
        @memcpy(entry[32..64], &q.hash(payload));
        @memcpy(file[88..120], &q.hash(dir));
        q.validate.structure(&file, &scratch, .{}) catch |err| switch (err) {
            error.InvalidFormat, error.Integrity, error.Unsupported, error.UnresolvedReference, error.ResourceLimit => rejected += 1,
            else => return err,
        };
    }
    try t.expect(rejected != 0);
}

test "mutated Zstandard frames respect output bounds" {
    var buf: [256]u8 = undefined;
    const frame = try q.frame.encode(t.allocator, try chunk(12, 4), &buf);
    var out: [31]u8 = @splat(0xaa);
    for (0..frame.len) |i| {
        for (0..8) |bit| {
            const mask = @as(u8, 1) << @intCast(bit);
            buf[i] ^= mask;
            q.frame.decode(t.allocator, frame, out[1..30]) catch |err| switch (err) {
                error.InvalidFormat => {},
                else => return err,
            };
            buf[i] ^= mask;
            try t.expectEqual(0xaa, out[0]);
            try t.expectEqual(0xaa, out[30]);
        }
    }
}

fn lookupFixture(file: []const u8, kind: q.index.Kind, key: q.index.Key) !?[]const u8 {
    var sources: [1]u32 = undefined;
    const h = try w.verifyLayout(t.allocator, file, .{});
    const manifest = try q.schema.Manifest.parse(try rawFixtureChunk(file, 1, 1), h, &sources);
    const root_id = manifest.indexes[@intFromEnum(kind) - 1];
    var storage: [16]q.index.Descriptor = undefined;
    const root = try q.index.Root.parse(kind, try rawFixtureChunk(file, root_id, 2), &storage);
    const d = try root.select(key) orelse return null;
    const page = try q.index.Page.parse(kind, try rawFixtureChunk(file, d.chunk, 3), d.fence);
    return page.find(key);
}

fn fixtureId(n: u8) q.Id {
    return .{ 1, 0x90, 0, 0, 0, 0, 0x70, 0, 0x80, 0, 0, 0, 0, 0, 0, n };
}

fn expectSpan(span: []const u8, n: u8, start: u32, end: u32) !void {
    try t.expectEqualSlices(u8, &fixtureId(n), span[0..16]);
    try t.expectEqual(start, w.read(u32, span[16..]));
    try t.expectEqual(end, w.read(u32, span[20..]));
}

test "segmented Unicode passage returns exact UTF-8 byte ranges" {
    const file = @embedFile("literary.quilldoc");
    try t.expectEqualStrings("e723fc5184af395a741143c85212692973a4d5bbe449d8ed7c5072998ffc1f68", &std.fmt.bytesToHex(q.hash(file), .lower));
    for (0..2) |segment| {
        const value = try lookupFixture(file, .passage, .{ .first = "chapter/line", .number = segment }) orelse return error.MissingSpan;
        try t.expectEqual(28, value.len);
        try t.expectEqual(1, w.read(u32, value));
        try expectSpan(value[4..], 5, if (segment == 0) 0 else "雪".len, if (segment == 0) "雪".len else "雪 falls".len);
    }
    try t.expect(try lookupFixture(file, .passage, .{ .first = "chapter/line", .number = 2 }) == null);
}

test "repeated printed pages preserve both boundaries and scoped problem identity" {
    const file = @embedFile("textbook.quilldoc");
    try t.expectEqualStrings("c245eb43764940f22a611f4ab784593b6f689b9366b68c53e6df4f10073f0b8a", &std.fmt.bytesToHex(q.hash(file), .lower));
    const page = try lookupFixture(file, .page, .{ .first = "body", .second = "7" }) orelse return error.MissingPage;
    try t.expectEqual(100, page.len);
    try t.expectEqual(4, w.read(u32, page));
    try expectSpan(page[4..], 4, 0, 0xffffffff);
    try expectSpan(page[28..], 6, 0, 4);
    try expectSpan(page[52..], 9, 0, 0xffffffff);
    try expectSpan(page[76..], 6, 4, 8);
    const problem = try lookupFixture(file, .problem, .{ .first = &fixtureId(4), .second = "1" }) orelse return error.MissingProblem;
    try t.expectEqual(1, w.read(u32, problem));
    try t.expectEqualSlices(u8, &fixtureId(6), problem[4..]);
    try t.expect(try lookupFixture(file, .problem, .{ .first = &fixtureId(9), .second = "1" }) == null);
}

test "directory enforces every decoded ceiling and compressed allowance" {
    const maxima = [_]u64{ 16 << 20, 16 << 20, 64 << 10, 1 << 20, 4 << 20, 1 << 20 };
    for (maxima, 1..) |max, kind| {
        var entry = w.Entry{ .id = 1, .kind = @intCast(kind), .codec = 0, .offset = 128, .stored = max, .decoded = max, .digest = @splat(0) };
        try entry.check();
        entry.decoded += 1;
        entry.stored += 1;
        try t.expectError(error.InvalidFormat, entry.check());
        entry.codec = 1;
        entry.decoded = max;
        entry.stored = max + (64 << 10);
        if (kind <= 3) {
            try t.expectError(error.InvalidFormat, entry.check());
        } else {
            try entry.check();
            entry.stored += 1;
            try t.expectError(error.InvalidFormat, entry.check());
        }
    }
}

test "opaque optional chunks still require integrity and cannot satisfy required references" {
    var scratch: [32768]u8 = undefined;
    const off = golden.len - 768;
    var file: [golden.len + 72]u8 = undefined;
    @memcpy(file[0..off], golden[0..off]);
    @memcpy(file[off..][0..8], "optional");
    const dir = file[off + 8 ..];
    @memcpy(dir[0..768], golden[off..]);
    const extra = w.Entry{ .id = 13, .kind = 99, .codec = 42, .optional = true, .offset = off, .stored = 8, .decoded = 8, .digest = q.hash("optional") };
    try extra.write(dir[768..832]);
    w.put(u64, file[32..], file.len);
    w.put(u64, file[40..], off + 8);
    w.put(u64, file[48..], dir.len);
    @memcpy(file[88..120], &q.hash(dir));
    try q.validate.structure(&file, &scratch, .{});
    file[off] ^= 1;
    try t.expectError(error.Integrity, q.validate.structure(&file, &scratch, .{}));
    file[off] ^= 1;
    dir[768 + 7] = 0;
    @memcpy(file[88..120], &q.hash(dir));
    try t.expectError(error.Unsupported, q.validate.structure(&file, &scratch, .{}));
    dir[768 + 7] = 1;
    dir[11 * 64 + 6] = 42;
    dir[11 * 64 + 7] = 1;
    @memcpy(file[88..120], &q.hash(dir));
    try t.expectError(error.UnresolvedReference, q.validate.structure(&file, &scratch, .{}));
}

test "v1 semantic registry uses the assigned type numbers and required fields" {
    const s = q.schema;
    const types = [_]s.NodeType{
        .document,   .part,       .chapter,             .section,         .act,              .scene,   .heading, .paragraph,
        .quotation,  .verse,      .dialogue,            .inline_equation, .display_equation, .theorem, .proof,   .exercise_set,
        .problem,    .subproblem, .shared_instructions, .figure,          .diagram,          .image,   .table,   .table_row,
        .table_cell, .footnote,   .citation,            .cross_reference, .page_boundary,
    };
    const id = comptime fixtureId(5);
    const common = "\x01\x80\x02\x60";
    const minimal = "\xa2" ++ common;
    var record: [128]u8 = undefined;
    for (types, 1..) |kind, number| {
        const payload: []const u8 = switch (number) {
            11, 12, 13 => "\xa3" ++ common ++ "\x10\x61x",
            17 => "\xa4" ++ common ++ "\x03\x611\x10\x80",
            18 => "\xa3" ++ common ++ "\x03\x61a",
            20, 21, 22 => "\xa5" ++ common ++ "\x10\x58\x20" ++ ("\x42" ** 32) ++ "\x11\x69image/png\x12\x60",
            23 => "\xa3" ++ common ++ "\x10\x01",
            25 => "\xa4" ++ common ++ "\x10\x01\x11\x01",
            28 => "\xa3" ++ common ++ "\x10\x50" ++ id,
            29 => "\xa5" ++ common ++ "\x10\x64body\x11\x611\x12\x00",
            else => minimal,
        };
        const bytes = try s.writeRecord(&record, id, kind, payload, &.{});
        try t.expectEqual(number, w.read(u16, bytes[4..]));
        try t.expectEqual(kind, (try s.Record.parse(bytes, &.{})).kind);
        if (payload.len > minimal.len) {
            try t.expectError(error.InvalidFormat, s.writeRecord(&record, id, kind, minimal, &.{}));
        } else {
            try t.expectError(error.InvalidFormat, s.writeRecord(&record, id, kind, "\xa3" ++ common ++ "\x10\x00", &.{}));
        }
    }
    const bytes = try s.writeRecord(&record, id, .document, minimal, &.{});
    w.put(u16, record[4..], 30);
    try t.expectError(error.Unsupported, s.Record.parse(bytes, &.{}));
    w.put(u16, record[4..], 1);
    w.put(u16, record[6..], 2);
    try t.expectError(error.Unsupported, s.Record.parse(bytes, &.{}));
}

test "full validation charges chunk and node lookups to one finite budget" {
    var scratch: [32768]u8 = undefined;
    // Manifest, eight roots, two pages, manifest root ID, node index and tree.
    try q.validate.structure(golden, &scratch, .{ .references = 14 });
    try t.expectError(error.ResourceLimit, q.validate.structure(golden, &scratch, .{ .references = 13 }));
    try t.expectError(error.ResourceLimit, q.validate.structure(golden, &scratch, .{ .nodes = 0 }));
    try t.expectError(error.ResourceLimit, q.validate.structure(golden, &scratch, .{ .tree_depth = 0 }));
}

test "independent Zstandard textbook frames reconstruct the exact canonical raw document" {
    const file = @embedFile("compressed.quilldoc");
    const plain = @embedFile("textbook.quilldoc");
    const prior = @embedFile("previous.quilldoc");
    const scratch = try t.allocator.alloc(u8, 512 * 1024);
    defer t.allocator.free(scratch);
    try t.expectEqualStrings("9d8e8bae2bb41e58aa4fc35545cb1e43b76999121f587890634936183ce6fe27", &std.fmt.bytesToHex(q.hash(file), .lower));
    try q.validate.correction(prior, file, scratch, .{});
    const h = try w.verifyLayout(t.allocator, file, .{});
    const dir = file[@intCast(h.directory_offset)..];
    var raw_out: [plain.len]u8 = undefined;
    var encoded_out: [plain.len + 1024]u8 = undefined;
    var raw_dir: [plain.len]u8 = undefined;
    var encoded_dir: [plain.len]u8 = undefined;
    var raw = q.writer.Writer{ .allocator = t.allocator, .output = &raw_out, .directory = &raw_dir, .document = h.document, .revision = h.revision };
    var encoded = q.writer.Writer{ .allocator = t.allocator, .output = &encoded_out, .directory = &encoded_dir, .document = h.document, .revision = h.revision };
    var compressed: usize = 0;
    for (0..dir.len / 64) |i| {
        const e = try w.Entry.parse(dir[i * 64 ..][0..64]);
        const bytes = try t.allocator.alloc(u8, @intCast(e.decoded));
        defer t.allocator.free(bytes);
        try e.decode(t.allocator, file[@intCast(e.offset)..][0..@intCast(e.stored)], bytes);
        if (e.codec == 1) compressed += 1;
        try raw.append(e.id, @enumFromInt(e.kind), .raw, bytes);
        try encoded.append(e.id, @enumFromInt(e.kind), @enumFromInt(e.codec), bytes);
    }
    try t.expectEqual(4, compressed);
    try t.expectEqualSlices(u8, plain, try raw.finish(scratch, .{}));
    const rewritten = try encoded.finish(scratch, .{});
    try q.validate.correction(prior, rewritten, scratch, .{});
}

const Trace = @import("trace.zig").Trace;

test "lazy opening and bounded cache avoid unrelated reads and reject source changes" {
    var trace = Trace{ .data = golden };
    var cache: [16]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, trace.source(), .{}, &cache);
    defer reader.deinit();
    try t.expectEqual(2, trace.requests);
    try t.expectEqual(128 + 768, trace.transferred);
    var out: [256]u8 = undefined;
    var scratch: [256]u8 = undefined;
    try t.expectError(error.ResourceLimit, reader.read(3, .index_root, out[0..7], &scratch));
    try t.expectError(error.ResourceLimit, reader.read(3, .index_root, &out, scratch[0..7]));
    try t.expectError(error.UnresolvedReference, reader.read(1, .asset, &out, &scratch));
    try t.expectError(error.UnresolvedReference, reader.entry(13));
    try t.expectEqual(2, trace.requests);
    for ([_]u32{ 3, 4, 3, 5, 4 }) |id| {
        const bytes = try reader.read(id, .index_root, &out, &scratch);
        try t.expectEqualSlices(u8, try chunk(id, 2), bytes);
        @memset(&out, 0);
    }
    try t.expectEqual(5, trace.requests);
    try t.expectEqual(128 + 768 + 24, trace.transferred);
    trace.fault = .changed;
    try t.expectError(error.RevisionChanged, reader.read(3, .index_root, &out, &scratch));
    trace.fault = .short;
    try t.expectError(error.Io, reader.read(3, .index_root, &out, &scratch));
    try t.expectError(error.Io, q.reader.Reader.open(t.allocator, trace.source(), .{}, &.{}));
}

test "unfetched damage is detected on demand and never enters cache" {
    var data = golden[0..golden.len].*;
    var cache: [128]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(&data), .{}, &cache);
    defer reader.deinit();
    const e = try reader.entry(12);
    const start: usize = @intCast(e.offset);
    data[start] ^= 1;
    var out: [64]u8 = undefined;
    var scratch: [64]u8 = undefined;
    _ = try reader.read(3, .index_root, &out, &scratch);
    try t.expectError(error.Integrity, reader.read(12, .semantic, &out, &scratch));
    data[start] ^= 1;
    data[start + 29] = 1;
    try t.expectError(error.InvalidFormat, reader.read(12, .semantic, &out, &scratch));
    data[start + 29] = 0;
    try t.expectEqualSlices(u8, try chunk(12, 4), try reader.read(12, .semantic, &out, &scratch));
}

test "positional and mapped reads decode the same independent compressed frames" {
    var temp = t.tmpDir(.{});
    defer temp.cleanup();
    const file = @embedFile("compressed.quilldoc");
    try temp.dir.writeFile(.{ .sub_path = "book", .data = file });
    const handle = try temp.dir.openFile("book", .{});
    defer handle.close();
    try handle.seekTo(7);
    try t.expectError(error.ResourceLimit, q.reader.Mapping.init(handle, file.len - 1));
    var mapping = try q.reader.Mapping.init(handle, file.len);
    defer mapping.deinit();
    const scratch = try t.allocator.alloc(u8, 256 * 1024);
    defer t.allocator.free(scratch);
    var out: [2048]u8 = undefined;
    for ([_]q.reader.Source{ try q.reader.Source.file(&handle), q.reader.Source.bytes(mapping.data) }) |source| {
        var reader = try q.reader.Reader.open(t.allocator, source, .{}, &.{});
        defer reader.deinit();
        const last: u32 = @intCast(reader.directory.len / 64);
        for (0..4) |i| {
            const id = last - @as(u32, @intCast(i));
            const e = try reader.entry(id);
            const bytes = try reader.read(id, @enumFromInt(e.kind), &out, scratch);
            try t.expectEqualSlices(u8, try rawFixtureChunk(@embedFile("textbook.quilldoc"), id, e.kind), bytes);
        }
    }
    try t.expectEqual(7, try handle.getPos());
}

test "lazy structural queries return verified spans, scoped problems and split assets" {
    const scratch = try t.allocator.alloc(u8, 256 << 10);
    defer t.allocator.free(scratch);
    var arena: [65536]u8 = undefined;
    var trace = Trace{ .data = @embedFile("compressed.quilldoc") };
    var reader = try q.reader.Reader.open(t.allocator, trace.source(), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, &arena, scratch, .{});
    const spans = try query.page("body", "7");
    try t.expectEqual(4, spans.len);
    try t.expectEqual(fixtureId(4), spans[0].record.id);
    try t.expectEqualStrings("Show", spans[1].text());
    try t.expectEqual(fixtureId(9), spans[2].record.id);
    try t.expectEqualStrings(" why", spans[3].text());
    try t.expect(trace.transferred < trace.data.len);
    const requests = trace.requests;
    const problems = try query.problems(spans[0].record.id, "1");
    try t.expectEqual(1, problems.len);
    try t.expectEqualStrings("Show why", problems[0].text);
    try t.expectEqual(requests + 2, trace.requests);
    try t.expectEqual(0, (try query.problems(spans[2].record.id, "1")).len);
    try t.expectEqualStrings("A", (try query.node(fixtureId(7))).text);
    const asset = "synthetic inert asset";
    var out: [asset.len]u8 = undefined;
    try t.expectError(error.ResourceLimit, query.asset(q.hash(asset), out[0..8]));
    try t.expectEqualStrings(asset, try query.asset(q.hash(asset), &out));
    try t.expectError(error.UnresolvedReference, query.asset(q.hash("absent"), &out));
    try t.expectEqualStrings("Show", spans[1].text());
}

test "lazy passage lookup crosses pages and checks UTF-8 endpoints" {
    var scratch: [4096]u8 = undefined;
    var arena: [32768]u8 = undefined;
    for ([_][]const u8{ @embedFile("literary.quilldoc"), @embedFile("utf8.quilldoc"), @embedFile("segment.quilldoc") }, 0..) |file, i| {
        var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(file), .{}, &.{});
        defer reader.deinit();
        var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
        if (i != 0) {
            try t.expectError(error.InvalidFormat, query.passage("chapter/line"));
            continue;
        }
        const spans = try query.passage("chapter/line");
        try t.expectEqual(2, spans.len);
        try t.expectEqualStrings("雪", spans[0].text());
        try t.expectEqualStrings(" falls", spans[1].text());
        try t.expectEqual(0, (try query.passage("chapter/missing")).len);
        try t.expectError(error.InvalidFormat, query.passage("chapter//line"));
    }
}

test "lazy queries stop at explicit work and memory limits" {
    var scratch: [4096]u8 = undefined;
    var arena: [16384]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(golden), .{}, &.{});
    defer reader.deinit();
    try t.expectError(error.ResourceLimit, q.query.Query.init(&reader, arena[0..16], &scratch, .{}));
    for ([_]q.validate.Limits{ .{ .references = 1 }, .{ .semantic_scan_bytes = 1 } }) |limits| {
        var query = try q.query.Query.init(&reader, &arena, &scratch, limits);
        try t.expectError(error.ResourceLimit, query.node(query.manifest.root));
    }
}

test "exercise lookup follows instructions, ordered subparts and media under depth limits" {
    const file = @embedFile("exercise.quilldoc");
    var scratch: [131072]u8 = undefined;
    try q.validate.structure(file, &scratch, .{});
    var arena: [65536]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(file), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
    const result = try query.exercise(fixtureId(6));
    try t.expectEqualStrings("Show why", result.statement.text);
    try t.expectEqual(1, result.instructions.len);
    try t.expectEqualStrings("Explain.", result.instructions[0].text);
    try t.expectEqual(3, result.descendants.len);
    try t.expectEqualStrings("A", result.descendants[0].text);
    try t.expectEqualStrings("B", result.descendants[1].text);
    try t.expectEqual(.figure, result.descendants[2].kind);
    try t.expectEqual(1, result.assets.len);
    var out: [64]u8 = undefined;
    try t.expectEqualStrings("synthetic inert asset", try query.asset(result.assets[0], &out));
    try t.expectError(error.InvalidFormat, query.exercise(fixtureId(5)));
    var shallow = try q.query.Query.init(&reader, &arena, &scratch, .{ .tree_depth = 1 });
    try t.expectError(error.ResourceLimit, shallow.exercise(fixtureId(6)));
}

test "repeat exercise lookup reuses decoded ranges after releasing the query arena" {
    var trace = Trace{ .data = @embedFile("exercise.quilldoc") };
    var cache: [16384]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, trace.source(), .{}, &cache);
    defer reader.deinit();
    var arena: [65536]u8 = undefined;
    var scratch: [16384]u8 = undefined;
    for (0..2) |pass| {
        trace.requests = 0;
        trace.transferred = 0;
        var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
        const spans = try query.page("body", "7");
        const problems = try query.problems(spans[0].record.id, "1");
        const result = try query.exercise(problems[0].id);
        try t.expectEqualStrings("Explain.", result.instructions[0].text);
        try t.expectEqual(3, result.descendants.len);
        if (pass == 0) {
            try t.expect(trace.requests > 0);
        } else {
            try t.expectEqual(0, trace.requests);
            try t.expectEqual(0, trace.transferred);
        }
        @memset(&arena, 0);
    }
}

const assignment = @import("assignment");

test "assignment labels remain exact with bounded numeric ranges" {
    const parsed = try assignment.parse("Page 941 problems 31–35, 40, A-2");
    try t.expectEqualStrings("941", parsed.problems.page.?);
    var labels = assignment.Labels{ .remaining = parsed.problems.labels };
    for ([_][]const u8{ "31", "32", "33", "34", "35", "40", "A-2" }) |s| try t.expectEqualStrings(s, (try labels.next()).?);
    try t.expect(try labels.next() == null);
    try t.expectError(error.QueryLimit, assignment.parse("page iv #1-4294967295"));
    try t.expectError(error.InvalidQuery, assignment.parse("problems 10-2"));
    try t.expectError(error.InvalidQuery, assignment.parse("page 1 problems 4,"));
    try t.expectEqualStrings("vector spaces", (try assignment.parse("vector spaces")).text);
}

test "assignment lookup covers repeated boundaries and rejects stale revisions" {
    const scratch = try t.allocator.alloc(u8, 256 << 10);
    defer t.allocator.free(scratch);
    var arena: [65536]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(@embedFile("compressed.quilldoc")), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, &arena, scratch, .{});
    var out: [8]assignment.Hit = undefined;
    var edition = assignment.Edition{ .document = reader.header.document, .revision = reader.header.revision, .namespace = "body" };
    const hits = try assignment.resolve(&query, edition, try assignment.parse("p. 7 #1-2"), &out);
    try t.expectEqual(1, hits.len);
    try t.expectEqual(fixtureId(6), hits[0].node);
    try t.expectEqual(fixtureId(4), hits[0].scope.?);
    try t.expectEqual(4, (try assignment.resolve(&query, edition, try assignment.parse("page 7"), &out)).len);
    try t.expectEqual(0, (try assignment.resolve(&query, edition, try assignment.parse("page 8"), &out)).len);
    edition.revision[15] ^= 1;
    try t.expectError(error.RevisionMismatch, assignment.resolve(&query, edition, try assignment.parse("page 7"), &out));
}

test "literary queries use edition-specific passage paths" {
    var scratch: [262144]u8 = undefined;
    var arena: [65536]u8 = undefined;
    var reader = try q.reader.Reader.open(t.allocator, q.reader.Source.bytes(@embedFile("literary.quilldoc")), .{}, &.{});
    defer reader.deinit();
    var query = try q.query.Query.init(&reader, &arena, &scratch, .{});
    var out: [8]assignment.Hit = undefined;
    const edition = assignment.Edition{ .document = reader.header.document, .revision = reader.header.revision, .namespace = "", .scenes = &.{.{ .act = "III", .scene = "II", .path = "chapter/line" }} };
    const hits = try assignment.resolve(&query, edition, try assignment.parse("act III scene ii"), &out);
    try t.expectEqual(2, hits.len);
    try t.expectEqual(0, (try assignment.resolve(&query, edition, try assignment.parse("act I scene ii"), &out)).len);
}

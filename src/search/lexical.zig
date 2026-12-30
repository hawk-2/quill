//! Single-owner staging databases and read-only snapshots. Paths are local,
//! unique to a build and supplied by the trusted generation manager.
const std = @import("std");
const Writable = opaque {};
const Database = opaque {};
extern fn quill_lex_create([*:0]const u8, *?*Writable) c_int;
extern fn quill_lex_discard(*Writable) void;
extern fn quill_lex_add(*Writable, u32, [*]const u8, usize) c_int;
extern fn quill_lex_finish(*Writable, [*:0]const u8) c_int;
extern fn quill_lex_open([*:0]const u8, *?*Database, *u32, *u32) c_int;
extern fn quill_lex_close(*Database) void;
extern fn quill_lex_query(*Database, [*]const u8, usize, [*]u32, u32, *u32) c_int;

fn check(status: c_int) !void {
    switch (status) {
        0 => {},
        1 => return error.MissingIndex,
        2 => return error.CreateFailed,
        3 => return error.CorruptIndex,
        4 => return error.Storage,
        5 => return error.InvalidArgument,
        6 => return error.OutOfMemory,
        else => return error.LexicalEngine,
    }
}

fn validPath(path: [:0]const u8) !void {
    if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidArgument;
}
pub const Builder = struct {
    handle: *Writable,
    count: u32 = 0,
    sealed: bool = false,

    pub fn init(path: [:0]const u8) !Builder {
        try validPath(path);
        var handle: ?*Writable = null;
        try check(quill_lex_create(path.ptr, &handle));
        return .{ .handle = handle orelse return error.LexicalEngine };
    }
    pub fn deinit(self: *Builder) void {
        quill_lex_discard(self.handle);
        self.* = undefined;
    }
    pub fn add(self: *Builder, text: []const u8) !u32 {
        if (self.sealed) return error.ImmutableIndex;
        if (text.len > 1 << 20 or self.count == std.math.maxInt(u32)) return error.IndexLimit;
        if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidArgument;
        try check(quill_lex_add(self.handle, self.count + 1, text.ptr, text.len));
        self.count += 1;
        return self.count;
    }
    pub fn finish(self: *Builder, path: [:0]const u8) !void {
        if (self.sealed) return error.ImmutableIndex;
        if (self.count == 0) return error.EmptyIndex;
        try validPath(path);
        // Reserve the staging name exclusively before compacting it.
        const file = try std.fs.cwd().createFile(path, .{ .exclusive = true });
        file.close();
        check(quill_lex_finish(self.handle, path.ptr)) catch |err| {
            try std.fs.cwd().deleteFile(path);
            return err;
        };
        self.sealed = true;
    }
};

pub const Index = struct {
    handle: *Database,
    count: u32,
    pub fn open(path: [:0]const u8, expected: u32) !Index {
        try validPath(path);
        var handle: ?*Database = null;
        var count: u32 = 0;
        var last: u32 = 0;
        try check(quill_lex_open(path.ptr, &handle, &count, &last));
        const db = handle orelse return error.LexicalEngine;
        errdefer quill_lex_close(db);
        if (count == 0 or count != expected or last != count) return error.InvalidSnapshot;
        return .{ .handle = db, .count = count };
    }
    pub fn deinit(self: *Index) void {
        quill_lex_close(self.handle);
        self.* = undefined;
    }
    pub fn search(self: Index, text: []const u8, out: []u32) ![]const u32 {
        if (text.len == 0 or text.len > 4096 or !std.unicode.utf8ValidateSlice(text)) return error.InvalidQuery;
        const limit = @min(self.count, out.len);
        if (limit == 0) return out[0..0];
        var n: u32 = 0;
        try check(quill_lex_query(self.handle, text.ptr, text.len, out.ptr, @intCast(limit), &n));
        if (n > limit) return error.LexicalEngine;
        for (out[0..n]) |key| if (key == 0 or key > self.count) return error.InvalidSnapshot;
        return out[0..n];
    }
};

//! Firestore Standard REST client. Arguments and results live in the caller's
//! request arena. Domain adapters own the record schemas and retry decisions.
const std = @import("std");
const google = @import("google.zig");
const Allocator = std.mem.Allocator;

pub const Text = struct { stringValue: []const u8 };
pub const Flag = struct { booleanValue: bool };
pub const Integer = struct {
    integerValue: []const u8,
    pub fn from(a: Allocator, n: anytype) !Integer {
        return .{ .integerValue = try std.fmt.allocPrint(a, "{d}", .{n}) };
    }
    pub fn as(self: Integer, comptime T: type) !T {
        return std.fmt.parseInt(T, self.integerValue, 10);
    }
};
pub fn text(s: []const u8) Text {
    return .{ .stringValue = s };
}
pub fn flag(b: bool) Flag {
    return .{ .booleanValue = b };
}

pub fn Document(comptime Fields: type) type {
    return struct { name: []const u8, fields: Fields, updateTime: []const u8 };
}
pub const Firestore = struct {
    project: []const u8,
    transport: google.Transport,

    pub fn name(self: Firestore, a: Allocator, collection: []const u8, key: []const u8) ![]const u8 {
        for ([_][]const u8{ self.project, collection, key }) |part| {
            if (part.len == 0 or part.len > 1500) return error.InvalidPath;
            for (part) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return error.InvalidPath;
        }
        return std.fmt.allocPrint(a, "projects/{s}/databases/(default)/documents/{s}/{s}", .{ self.project, collection, key });
    }
    pub fn get(self: Firestore, a: Allocator, comptime Fields: type, collection: []const u8, key: []const u8, txn: ?[]const u8) !?Document(Fields) {
        const resource = try self.name(a, collection, key);
        const path = if (txn) |id| try std.fmt.allocPrint(a, "/v1/{s}?transaction={s}", .{ resource, try google.segment(a, id) }) else try std.mem.concat(a, u8, &.{ "/v1/", resource });
        const r = try self.transport.call(a, .{ .service = .firestore, .method = .GET, .path = path, .limit = 2 << 20 });
        if (r.status == 404) return null;
        try success(r.status);
        const doc = try std.json.parseFromSliceLeaky(Document(Fields), a, r.body, .{ .ignore_unknown_fields = true });
        if (!std.mem.eql(u8, doc.name, resource) or doc.updateTime.len == 0) return error.InvalidResponse;
        return doc;
    }

    fn rpc(self: Firestore, a: Allocator, method: []const u8, body: anytype) ![]const u8 {
        const path = try std.fmt.allocPrint(a, "/v1/projects/{s}/databases/(default)/documents:{s}", .{ try google.segment(a, self.project), method });
        const payload = try std.json.Stringify.valueAlloc(a, body, .{ .emit_null_optional_fields = false });
        if (payload.len > 8 << 20) return error.RequestLimit;
        const r = try self.transport.call(a, .{ .service = .firestore, .method = .POST, .path = path, .body = payload, .limit = 2 << 20 });
        try success(r.status);
        return r.body;
    }

    pub fn runQuery(self: Firestore, a: Allocator, query: anytype) ![]const u8 {
        return self.rpc(a, "runQuery", .{ .structuredQuery = query });
    }

    pub fn begin(self: Firestore, a: Allocator) !Transaction {
        const reply = try self.rpc(a, "beginTransaction", .{ .options = .{ .readWrite = struct {}{} } });
        const body = try std.json.parseFromSliceLeaky(struct { transaction: []const u8 }, a, reply, .{});
        if (body.transaction.len == 0) return error.InvalidResponse;
        return .{ .db = self, .arena = a, .id = body.transaction };
    }
};

fn success(status: u16) !void {
    switch (status) {
        200 => {},
        409, 412 => return error.Conflict,
        429 => return error.Throttled,
        else => return error.FirestoreUnavailable,
    }
}

pub const Transaction = struct {
    db: Firestore,
    arena: Allocator,
    id: []const u8,
    finished: bool = false,

    pub fn get(self: Transaction, comptime Fields: type, collection: []const u8, key: []const u8) !?Document(Fields) {
        if (self.finished) return error.TransactionClosed;
        return self.db.get(self.arena, Fields, collection, key, self.id);
    }
    pub fn runQuery(self: Transaction, query: anytype) ![]const u8 {
        if (self.finished) return error.TransactionClosed;
        return self.db.rpc(self.arena, "runQuery", .{ .structuredQuery = query, .transaction = self.id });
    }
    pub fn abort(self: *Transaction) void {
        if (self.finished) return;
        self.finished = true;
        _ = self.db.rpc(self.arena, "rollback", .{ .transaction = self.id }) catch |err| {
            std.log.warn("Firestore rollback failed ({s})", .{@errorName(err)});
            return;
        };
    }
    pub fn commit(self: *Transaction, writes: anytype) !void {
        if (self.finished) return error.TransactionClosed;
        // A timeout may already have committed. Never repeat side effects here.
        self.finished = true;
        const response = try self.db.rpc(self.arena, "commit", .{ .transaction = self.id, .writes = writes });
        const result = try std.json.parseFromSliceLeaky(struct { commitTime: []const u8 }, self.arena, response, .{ .ignore_unknown_fields = true });
        if (result.commitTime.len == 0) return error.InvalidResponse;
    }
};

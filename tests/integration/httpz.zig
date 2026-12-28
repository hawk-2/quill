const std = @import("std");
const httpz = @import("httpz");

test "create and release an httpz server without listening" {
    var server = try httpz.Server(void).init(std.testing.allocator, .{ .address = .localhost(0) }, {});
    defer server.deinit();
    _ = try server.router(.{});
}

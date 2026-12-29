const std = @import("std");
const httpz = @import("httpz");

test "create and release an httpz server without listening" {
    var server = try httpz.Server(void).init(std.testing.allocator, .{ .address = .localhost(0) }, {});
    defer server.deinit();
    _ = try server.router(.{});
}

fn echo(req: *httpz.Request, res: *httpz.Response) !void {
    const query = try req.query();
    res.body = query.get("value") orelse return error.MissingValue;
}

test "concurrent loopback connections preserve request-local query data" {
    // Zig 0.15.2 can panic unwinding allocator traces through the libc thread entry.
    var debug: std.heap.DebugAllocator(.{ .stack_trace_frames = 0, .thread_safe = true }) = .init;
    defer std.testing.expect(debug.deinit() == .ok) catch @panic("httpz leaked memory");
    var server = try httpz.Server(void).init(debug.allocator(), .{
        .address = .localhost(0),
        .workers = .{ .count = 2, .min_conn = 2, .max_conn = 16 },
        .thread_pool = .{ .count = 2, .backlog = 16 },
    }, {});
    defer server.deinit();
    var router = try server.router(.{});
    router.get("/echo", echo, .{});
    const listener = try server.listenInNewThread();
    defer {
        server.stop();
        listener.join();
    }
    // The pinned httpz release does not expose a bound-port getter.
    var address: std.net.Address = undefined;
    var len: std.posix.socklen_t = @sizeOf(std.net.Address);
    try std.posix.getsockname(server._listener orelse return error.ListenFailed, &address.any, &len);
    const values = [_][]const u8{ "chapter", "verse", "page", "problem", "asset", "node", "section", "passage" };
    var clients: [values.len]std.net.Stream = undefined;
    var opened: usize = 0;
    defer for (clients[0..opened]) |client| client.close();
    for (&clients, values) |*client, value| {
        client.* = try std.net.tcpConnectToAddress(address);
        opened += 1;
        const timeout = std.posix.timeval{ .sec = 5, .usec = 0 };
        try std.posix.setsockopt(client.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVTIMEO, std.mem.asBytes(&timeout));
        var request: [160]u8 = undefined;
        try client.writeAll(try std.fmt.bufPrint(&request, "GET /echo?value={s} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n", .{value}));
    }
    for (clients, values) |client, value| {
        var response: [1024]u8 = undefined;
        var used: usize = 0;
        while (used < response.len) {
            const n = try client.read(response[used..]);
            if (n == 0) break;
            used += n;
            const start = std.mem.indexOf(u8, response[0..used], "\r\n\r\n") orelse continue;
            if (used >= start + 4 + value.len) break;
        }
        try std.testing.expect(std.mem.startsWith(u8, response[0..used], "HTTP/1.1 200 "));
        const start = std.mem.indexOf(u8, response[0..used], "\r\n\r\n") orelse return error.MissingHeaders;
        try std.testing.expectEqualStrings(value, response[start + 4 .. used]);
    }
}

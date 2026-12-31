//! One bounded reconciliation pass. The caller can resume from the last
//! completed page. No stage data or worker credentials enter task payloads.
const std = @import("std");
const backend = @import("backend");
const required = backend.credentials.required;

pub fn main() !void {
    const project = try required("GOOGLE_CLOUD_PROJECT");
    const max_pages = try std.fmt.parseInt(u8, try required("QUILL_DISPATCH_PAGES"), 10);
    if (max_pages == 0 or max_pages > 32) return error.InvalidPageLimit;
    var after: ?[32]u8 = null;
    if (std.posix.getenv("QUILL_DISPATCH_AFTER")) |raw| {
        if (raw.len != 64) return error.InvalidCursor;
        var key: [32]u8 = undefined;
        _ = try std.fmt.hexToBytes(&key, raw);
        after = key;
    }
    const allocator = std.heap.smp_allocator;
    var http = std.http.Client{ .allocator = allocator };
    defer http.deinit();
    var credentials = backend.credentials.ServiceAccount{ .http = &http };
    defer std.crypto.secureZero(u8, &credentials.bytes);
    var client = backend.google.Client{ .http = &http, .credentials = &credentials, .accessToken = backend.credentials.ServiceAccount.token };
    const transport = client.transport();
    const store = backend.JobStore{ .db = .{ .project = project, .transport = transport } };
    const queue = backend.tasks.Queue{ .transport = transport, .project = project, .location = try required("QUILL_TASK_LOCATION"), .queue = try required("QUILL_TASK_QUEUE"), .worker_origin = try required("QUILL_WORKER_ORIGIN"), .service_account = try required("QUILL_TASK_INVOKER") };
    try reconcile(allocator, store, queue, after, max_pages);
}

fn reconcile(allocator: std.mem.Allocator, store: backend.JobStore, queue: backend.tasks.Queue, start: ?[32]u8, max_pages: u8) !void {
    var after = start;
    var created: usize = 0;
    var duplicate: usize = 0;
    var skipped: usize = 0;
    var failed: usize = 0;
    var recovered: usize = 0;
    {
        var scan = std.heap.ArenaAllocator.init(allocator);
        defer scan.deinit();
        const expired = try store.expired(scan.allocator(), std.time.timestamp());
        for (expired) |key| {
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            const changed = store.recover(arena.allocator(), key) catch |err| {
                if (err == error.Throttled) return err;
                failed += 1;
                std.debug.print("{{\"event\":\"recovery_error\",\"category\":\"{s}\"}}\n", .{@errorName(err)});
                continue;
            };
            if (changed) recovered += 1;
        }
    }
    const page_size = 32;
    for (0..max_pages) |_| {
        var page = std.heap.ArenaAllocator.init(allocator);
        defer page.deinit();
        const keys = try store.pending(page.allocator(), after, page_size);
        for (keys) |key| {
            var arena = std.heap.ArenaAllocator.init(allocator);
            defer arena.deinit();
            const result = store.dispatch(arena.allocator(), key, queue) catch |err| {
                switch (err) {
                    error.NotPending, error.NotFound, error.Forbidden => skipped += 1,
                    error.Throttled => return err,
                    else => {
                        failed += 1;
                        std.debug.print("{{\"event\":\"dispatch_error\",\"category\":\"{s}\"}}\n", .{@errorName(err)});
                    },
                }
                continue;
            };
            switch (result) {
                .created => created += 1,
                .duplicate => duplicate += 1,
            }
        }
        if (keys.len < page_size) {
            after = null;
            break;
        }
        after = keys[keys.len - 1];
    }
    var buf: [256]u8 = undefined;
    var stream = std.fs.File.stdout().writer(&buf);
    try std.json.Stringify.value(.{ .recovered = recovered, .created = created, .duplicate = duplicate, .skipped = skipped, .failed = failed, .after = if (after) |key| @as(?[]const u8, &std.fmt.bytesToHex(key, .lower)) else null }, .{}, &stream.interface);
    try stream.interface.writeByte('\n');
    try stream.interface.flush();
    if (failed != 0) return error.DispatchIncomplete;
}

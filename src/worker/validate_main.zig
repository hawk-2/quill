//! Private Cloud Run worker. Grant run.invoker only to the queue service account.
const std = @import("std");
const backend = @import("backend");
const httpz = @import("httpz");
const required = backend.credentials.required;
const Worker = backend.validation.Worker;

pub fn main() !void {
    _ = try required("K_SERVICE");
    const project = try required("GOOGLE_CLOUD_PROJECT");
    const bucket = try required("QUILL_ARTIFACT_BUCKET");
    const port = try std.fmt.parseInt(u16, try required("PORT"), 10);
    if (port == 0) return error.InvalidPort;
    const a = std.heap.smp_allocator;
    var http = std.http.Client{ .allocator = a };
    defer http.deinit();
    var credentials = backend.credentials.ServiceAccount{ .http = &http };
    defer std.crypto.secureZero(u8, &credentials.bytes);
    var client = backend.google.Client{ .http = &http, .credentials = &credentials, .accessToken = backend.credentials.ServiceAccount.token };
    const transport = client.transport();
    var gcs = backend.Gcs{ .allocator = a, .transport = transport, .bucket = bucket };
    var id: [16]u8 = undefined;
    std.crypto.random.bytes(&id);
    std.mem.writeInt(u48, id[0..6], @intCast(std.time.milliTimestamp()), .big);
    id[6] = (id[6] & 15) | 0x70;
    id[8] = (id[8] & 63) | 0x80;
    var worker = Worker{ .store = .{ .db = .{ .project = project, .transport = transport }, .objects = gcs.store() }, .worker = id };
    var server = try httpz.Server(*Worker).init(a, .{
        .address = .all(port),
        .workers = .{ .count = 1, .min_conn = 1, .max_conn = 4, .retain_allocated_bytes = 65536 },
        .thread_pool = .{ .count = 1, .backlog = 2 },
        .request = .{ .buffer_size = 16384, .max_body_size = 64, .max_header_count = 48, .max_query_count = 1 },
        .timeout = .{ .request = 30, .keepalive = 10, .request_count = 32 },
    }, &worker);
    defer server.deinit();
    try Worker.routes(&server);
    try server.listen();
}

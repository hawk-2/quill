const std = @import("std");
const httpz = @import("httpz");
const backend = @import("backend");

/// Use the attached Cloud Run service account. Never forward the requesting
/// student's ID token to Firestore or GCS. Callers own a short-lived copy.
const ServiceAccount = struct {
    http: *std.http.Client,
    guard: std.Thread.Mutex = .{},
    bytes: [16384]u8 = undefined,
    len: usize = 0,
    refresh_at: i64 = 0,

    fn token(ctx: *anyopaque, a: std.mem.Allocator) ![]const u8 {
        const self: *ServiceAccount = @ptrCast(@alignCast(ctx));
        self.guard.lock();
        defer self.guard.unlock();
        const now = std.time.timestamp();
        if (self.refresh_at <= now) {
            var buf: [32768]u8 = undefined;
            defer std.crypto.secureZero(u8, &buf);
            var writer = std.Io.Writer.fixed(&buf);
            const result = try self.http.fetch(.{
                .location = .{ .url = "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token" },
                .redirect_behavior = .unhandled,
                .extra_headers = &.{.{ .name = "Metadata-Flavor", .value = "Google" }},
                .response_writer = &writer,
            });
            if (result.status != .ok) return error.CredentialUnavailable;
            const Credential = struct { access_token: []const u8, expires_in: u32, token_type: []const u8 };
            const response = try std.json.parseFromSliceLeaky(Credential, a, writer.buffered(), .{ .ignore_unknown_fields = true });
            if (response.expires_in == 0 or response.access_token.len == 0 or response.access_token.len > self.bytes.len or !std.ascii.eqlIgnoreCase(response.token_type, "Bearer")) return error.InvalidCredential;
            std.crypto.secureZero(u8, &self.bytes);
            self.len = response.access_token.len;
            @memcpy(self.bytes[0..self.len], response.access_token);
            self.refresh_at = now + (response.expires_in -| 60);
        }
        return a.dupe(u8, self.bytes[0..self.len]);
    }
};

fn required(name: []const u8) ![]const u8 {
    const value = std.posix.getenv(name) orelse return error.MissingConfiguration;
    if (value.len == 0) return error.MissingConfiguration;
    return value;
}

pub fn main() !void {
    const project = try required("GOOGLE_CLOUD_PROJECT");
    const api_key = try required("QUILL_IDENTITY_API_KEY");
    const bucket = try required("QUILL_ARTIFACT_BUCKET");
    const port = try std.fmt.parseInt(u16, std.posix.getenv("PORT") orelse "8080", 10);
    if (port == 0) return error.InvalidPort;
    const a = std.heap.smp_allocator;
    var http = std.http.Client{ .allocator = a };
    defer http.deinit();
    var credentials = ServiceAccount{ .http = &http };
    defer std.crypto.secureZero(u8, &credentials.bytes);
    var client = backend.google.Client{ .http = &http, .credentials = &credentials, .accessToken = ServiceAccount.token };
    const transport = client.transport();
    const db = backend.firestore.Firestore{ .project = project, .transport = transport };
    var access = backend.cloud_catalog.Access{ .identity = .{ .project = project, .api_key = api_key, .transport = transport }, .db = db };
    var catalog = backend.cloud_catalog.Publications{ .allocator = a, .db = db };
    var gcs = backend.Gcs{ .allocator = a, .transport = transport, .bucket = bucket };
    var jobs = backend.JobStore{ .db = db };
    var app = backend.App{ .jobs = jobs.api(), .authority = access.authority(), .publications = catalog.catalogApi(), .objects = gcs.store(), .max_range = 16 << 20 };
    var server = try httpz.Server(*backend.App).init(a, .{
        .address = if (std.posix.getenv("K_SERVICE") != null) .all(port) else .localhost(port),
        .workers = .{ .count = 2, .min_conn = 2, .max_conn = 32, .retain_allocated_bytes = 65536 },
        .thread_pool = .{ .count = 4, .backlog = 32 },
        .request = .{ .buffer_size = 16384, .max_body_size = 128 << 10, .max_header_count = 48, .max_query_count = 16 },
        .timeout = .{ .request = 30, .keepalive = 10, .request_count = 128 },
    }, &app);
    defer server.deinit();
    try backend.App.routes(&server);
    try server.listen();
}

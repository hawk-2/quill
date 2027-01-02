const std = @import("std");
const backend = @import("backend");

const ServiceAccount = backend.credentials.ServiceAccount;
const required = backend.credentials.required;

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
    var jobs = backend.JobStore{ .db = db, .objects = gcs.store() };
    var notes = backend.Annotations{ .db = db };
    const window = try std.fmt.parseInt(u32, std.posix.getenv("QUILL_RECIPROCAL_WINDOW_SECONDS") orelse "86400", 10);
    if (window == 0) return error.InvalidWindow;
    var solutions = backend.Solutions{ .db = db, .reciprocal_seconds = window };
    const weights = if (std.posix.getenv("QUILL_REPUTATION_WEIGHTS")) |raw| try std.json.parseFromSliceLeaky(backend.reputation.Weights, a, raw, .{}) else null;
    var app = backend.App{ .reputation = .{ .db = db, .weights = weights }, .solutions = solutions.api(), .corrections = .{ .db = db }, .annotations = notes.api(), .accounts = access.accountsApi(), .jobs = jobs.api(), .authority = access.authority(), .publications = catalog.catalogApi(), .objects = gcs.store(), .max_range = 16 << 20 };
    try app.listen(a, if (std.posix.getenv("K_SERVICE") != null) .all(port) else .localhost(port));
}

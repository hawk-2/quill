const std = @import("std");
/// Use the attached Cloud Run service account. Never forward the requesting
/// student's ID token to Firestore or GCS. Callers own a short-lived copy.
pub const ServiceAccount = struct {
    http: *std.http.Client,
    guard: std.Thread.Mutex = .{},
    bytes: [16384]u8 = undefined,
    len: usize = 0,
    refresh_at: i64 = 0,

    pub fn token(ctx: *anyopaque, a: std.mem.Allocator) ![]const u8 {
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

pub fn required(name: []const u8) ![]const u8 {
    const value = std.posix.getenv(name) orelse return error.MissingConfiguration;
    if (value.len == 0) return error.MissingConfiguration;
    return value;
}

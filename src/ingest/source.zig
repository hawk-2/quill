//! Trusted registration data comes from the catalog. No authority is inferred
//! from source bytes, filenames, caller-supplied metadata or school membership.
const std = @import("std");
const q = @import("quilldoc");

pub const Format = enum {
    pdf,
    epub,
    pub fn detect(bytes: []const u8) !Format {
        if (std.mem.startsWith(u8, bytes, "%PDF-")) return .pdf;
        if (bytes.len >= 58 and std.mem.startsWith(u8, bytes, "PK\x03\x04") and std.mem.eql(u8, bytes[30..58], "mimetypeapplication/epub+zip")) return .epub;
        return error.UnsupportedSource;
    }
    pub fn mediaType(self: Format) []const u8 {
        return switch (self) {
            .pdf => "application/pdf",
            .epub => "application/epub+zip",
        };
    }
};

pub const Rights = struct {
    evidence: []const u8,
    ingest: bool = false,
    inference: bool = false,
    hunter_distribution: bool = false,
    download: bool = false,
    revoked: bool = false,

    pub fn require(self: Rights, action: enum { ingest, inference, distribute, download }) !void {
        if (self.revoked or !present(self.evidence)) return error.PermissionDenied;
        const allowed = switch (action) {
            .ingest => self.ingest,
            .inference => self.ingest and self.inference,
            .distribute => self.hunter_distribution,
            .download => self.hunter_distribution and self.download,
        };
        if (!allowed) return error.PermissionDenied;
    }
};

fn present(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\n\r").len != 0 and std.unicode.utf8ValidateSlice(s) and std.mem.indexOfScalar(u8, s, 0) == null;
}

pub const Registration = struct {
    work: []const u8,
    edition: []const u8,
    translation: ?[]const u8,
    abridgment: ?[]const u8,
    filename: []const u8,
    uploader: []const u8,
    registered_ms: i64,
    object: []const u8,
    generation: u64,
    format: Format,
    digest: q.Hash,
    rights: Rights,

    pub fn register(info: Info, operator: Operator, object: Snapshot, limit: usize) !Registration {
        if (!operator.can_ingest or !present(operator.subject)) return error.PermissionDenied;
        try info.rights.require(.ingest);
        if (!present(info.work) or !present(info.edition) or !present(info.filename) or info.registered_ms <= 0 or object.generation == 0 or !present(object.name)) return error.InvalidRegistration;
        for ([_]?[]const u8{ info.translation, info.abridgment }) |field| if (field) |s| if (!present(s)) return error.InvalidRegistration;
        if (object.bytes.len > limit) return error.SourceTooLarge;
        return .{ .work = info.work, .edition = info.edition, .translation = info.translation, .abridgment = info.abridgment, .filename = info.filename, .registered_ms = info.registered_ms, .rights = info.rights, .uploader = operator.subject, .object = object.name, .generation = object.generation, .format = try Format.detect(object.bytes), .digest = q.hash(object.bytes) };
    }

    pub fn verify(self: Registration, object: Snapshot, limit: usize) !void {
        try self.rights.require(.ingest);
        if (object.bytes.len > limit) return error.SourceTooLarge;
        if (self.generation != object.generation or !std.mem.eql(u8, self.object, object.name) or !std.mem.eql(u8, &self.digest, &q.hash(object.bytes))) return error.SourceChanged;
        if (try Format.detect(object.bytes) != self.format) return error.SourceChanged;
    }
};
pub const Snapshot = struct { name: []const u8, generation: u64, bytes: []const u8 };
pub const Operator = struct { subject: []const u8, can_ingest: bool };
pub const Info = struct {
    work: []const u8,
    edition: []const u8,
    translation: ?[]const u8 = null,
    abridgment: ?[]const u8 = null,
    filename: []const u8,
    registered_ms: i64,
    rights: Rights,
};

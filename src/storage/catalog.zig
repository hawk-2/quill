const accounts = @import("../auth/accounts.zig");
const std = @import("std");
const q = @import("quilldoc");
const fs = @import("firestore.zig");
const auth = @import("../auth/policy.zig");
const IdentityPlatform = @import("../auth/identity.zig").IdentityPlatform;
const catalog = @import("../catalog/publication.zig");
const Allocator = std.mem.Allocator;

pub const Member = struct {
    state: fs.Text,
    expires_at: ?fs.Integer = null,
    administrator: fs.Flag = fs.flag(false),
    operator: fs.Flag = fs.flag(false),
    moderator: fs.Flag = fs.flag(false),

    pub fn decode(self: Member) !auth.Membership {
        return .{ .state = std.meta.stringToEnum(@FieldType(auth.Membership, "state"), self.state.stringValue) orelse return error.InvalidMembership, .expires_at = if (self.expires_at) |expiry| try expiry.as(i64) else null, .administrator = self.administrator.booleanValue, .operator = self.operator.booleanValue, .moderator = self.moderator.booleanValue };
    }
};

pub fn memberKey(uid: []const u8) [64]u8 {
    return std.fmt.bytesToHex(q.hash(uid), .lower);
}

pub const Access = struct {
    identity: IdentityPlatform,
    db: fs.Firestore,

    const Link = struct {
        user_id: fs.Text,
        fn internal(self: Link) ![]const u8 {
            return accounts.canonical(self.user_id.stringValue) catch return error.InvalidMembership;
        }
    };

    fn linkKey(self: Access, a: Allocator, subject: []const u8) ![]const u8 {
        if (subject.len == 0 or subject.len > 128 or !std.unicode.utf8ValidateSlice(subject) or std.mem.indexOfScalar(u8, subject, 0) != null) return error.BadRequest;
        const digest = q.hash(try std.mem.concat(a, u8, &.{ "identity-platform\x00", self.identity.project, "\x00", subject }));
        return a.dupe(u8, &std.fmt.bytesToHex(digest, .lower));
    }

    pub fn accountsApi(self: *Access) accounts.Api {
        return .{ .context = self, .approve = approve, .revoke = revoke, .reviewer = setReviewer };
    }

    fn requireAdministrator(tx: fs.Transaction, actor: []const u8) !i64 {
        const admin = (try tx.get(Member, "memberships", &memberKey(actor))) orelse return error.Forbidden;
        const member = try admin.fields.decode();
        const now = std.time.timestamp();
        if (member.state != .approved or !member.administrator or (member.expires_at != null and member.expires_at.? <= now)) return error.Forbidden;
        return now;
    }

    fn setReviewer(ctx: *anyopaque, a: Allocator, actor: []const u8, request: accounts.Reviewer) !void {
        const self: *Access = @ptrCast(@alignCast(ctx));
        const target = try accounts.canonical(request.user_id);
        const subject = try accounts.canonical(request.subject);
        const event = try accounts.canonical(request.event);
        if (request.previous) |old| {
            _ = try accounts.canonical(old);
            if (std.mem.eql(u8, old, event)) return error.BadRequest;
        }
        if (request.reason.len > 512 or std.mem.trim(u8, request.reason, " \r\n\t").len == 0 or !std.unicode.utf8ValidateSlice(request.reason)) return error.BadRequest;
        if (std.mem.eql(u8, target, actor)) return error.Forbidden;
        const key = try std.fmt.allocPrint(a, "{s}_{s}", .{ subject, memberKey(target) });
        var tx = try self.db.begin(a);
        defer tx.abort();
        const now = try requireAdministrator(tx, actor);
        const actor_id = memberKey(actor);
        const fingerprint = q.hash(try std.json.Stringify.valueAlloc(a, .{ .actor = @as([]const u8, &actor_id), .request = request }, .{}));
        const action = std.fmt.bytesToHex(fingerprint, .lower);
        const events = "reviewer_events";
        const roles = "reviewer_appointments";
        if (try tx.get(struct { fingerprint: fs.Text }, events, event)) |prior| {
            if (!std.mem.eql(u8, prior.fields.fingerprint.stringValue, &action)) return error.Conflict;
            // A replay of an old grant must never undo a later revocation.
            return;
        }
        const current = try tx.get(struct { event: ?fs.Text = null, revoked: fs.Flag }, roles, key);
        if (current) |doc| {
            if (doc.fields.event) |version| {
                if (!std.mem.eql(u8, version.stringValue, request.previous orelse return error.Conflict)) return error.Conflict;
            } else if (request.previous != null or request.expires_ms != null) return error.Conflict;
            if (doc.fields.revoked.booleanValue and request.expires_ms == null) return error.Conflict;
        } else if (request.previous != null or request.expires_ms == null) return error.Conflict;
        if (request.expires_ms) |expiry| {
            if (expiry <= std.time.milliTimestamp()) return error.BadRequest;
            const member = (try tx.get(Member, "memberships", &memberKey(target))) orelse return error.Forbidden;
            const m = try member.fields.decode();
            if (m.state != .approved or (m.expires_at != null and m.expires_at.? <= now)) return error.Forbidden;
        }
        const role = .{ .name = try self.db.name(a, roles, key), .fields = .{ .event = fs.text(event), .revoked = fs.flag(request.expires_ms == null), .expires_ms = try fs.Integer.from(a, request.expires_ms orelse 0) } };
        const audit = .{ .name = try self.db.name(a, events, event), .fields = .{ .fingerprint = fs.text(&action), .actor = fs.text(&actor_id), .target = fs.text(&memberKey(target)), .subject = fs.text(subject), .previous = fs.text(request.previous orelse ""), .reason = fs.text(request.reason), .time = try fs.Integer.from(a, now), .expires_ms = role.fields.expires_ms, .revoked = role.fields.revoked } };
        const guard = struct { exists: ?bool = null, updateTime: ?[]const u8 = null };
        const precondition: guard = if (current) |doc| .{ .updateTime = doc.updateTime } else .{ .exists = false };
        try tx.commit(.{ .{ .update = role, .currentDocument = precondition }, .{ .update = audit, .currentDocument = .{ .exists = false } } });
    }
    fn revoke(ctx: *anyopaque, a: Allocator, actor: []const u8, request: accounts.Revocation) !void {
        const self: *Access = @ptrCast(@alignCast(ctx));
        const link = Link{ .user_id = fs.text(request.user_id) };
        const uid = link.internal() catch return error.BadRequest;
        var tx = try self.db.begin(a);
        defer tx.abort();
        const now = try requireAdministrator(tx, actor);
        const key = memberKey(uid);
        const target = (try tx.get(Member, "memberships", &key)) orelse return error.NotFound;
        const member = try target.fields.decode();
        if (member.state == .revoked) return;
        const event = q.hash(try std.mem.concat(a, u8, &.{ "revoke-v1", &key, target.updateTime }));
        const audit = .{ .name = try self.db.name(a, "membership_events", &std.fmt.bytesToHex(event, .lower)), .fields = .{ .action = fs.text("revoked"), .actor = fs.text(&memberKey(actor)), .target = fs.text(&key), .time = try fs.Integer.from(a, now), .reason = fs.text(@tagName(request.reason)) } };
        const update = .{ .name = target.name, .fields = .{ .state = fs.text("revoked"), .administrator = fs.flag(false), .operator = fs.flag(false), .moderator = fs.flag(false) } };
        try tx.commit(.{
            .{ .update = update, .updateMask = .{ .fieldPaths = .{ "state", "administrator", "operator", "moderator" } }, .currentDocument = .{ .updateTime = target.updateTime } },
            .{ .update = audit, .currentDocument = .{ .exists = false } },
        });
    }

    fn approve(ctx: *anyopaque, a: Allocator, actor: []const u8, request: accounts.Approval) ![]const u8 {
        const self: *Access = @ptrCast(@alignCast(ctx));
        if (!request.confirmed) return error.BadRequest;
        const key = try self.linkKey(a, request.subject);
        var tx = try self.db.begin(a);
        defer tx.abort();
        const now = try requireAdministrator(tx, actor);
        if (try tx.get(Link, "identity_links", key)) |existing| {
            const uid = try existing.fields.internal();
            const record = (try tx.get(Member, "memberships", &memberKey(uid))) orelse return error.Conflict;
            const prior = try record.fields.decode();
            if (prior.state != .approved or (prior.expires_at != null and prior.expires_at.? <= now)) return error.Conflict;
            return uid;
        }
        const uid = try a.dupe(u8, &std.fmt.bytesToHex(try accounts.id(std.time.milliTimestamp()), .lower));
        const member_key = memberKey(uid);
        const create = .{ .exists = false };
        const link = .{ .name = try self.db.name(a, "identity_links", key), .fields = Link{ .user_id = fs.text(uid) } };
        const membership_record = .{ .name = try self.db.name(a, "memberships", &member_key), .fields = Member{ .state = fs.text("approved") } };
        const audit = .{ .name = try self.db.name(a, "membership_events", &member_key), .fields = .{ .action = fs.text("approved"), .actor = fs.text(&memberKey(actor)), .time = try fs.Integer.from(a, now) } };
        try tx.commit(.{ .{ .update = link, .currentDocument = create }, .{ .update = membership_record, .currentDocument = create }, .{ .update = audit, .currentDocument = create } });
        return uid;
    }

    pub fn authority(self: *Access) auth.Authority {
        return .{ .context = self, .verify = verify, .membership = membership };
    }
    fn verify(ctx: *anyopaque, a: Allocator, token: []const u8) !auth.Identity {
        const self: *Access = @ptrCast(@alignCast(ctx));
        var identity = try self.identity.verify(a, token, std.time.timestamp());
        const key = try self.linkKey(a, identity.uid);
        const link = (try self.db.get(a, Link, "identity_links", key, null)) orelse return error.Forbidden;
        identity.uid = try link.fields.internal();
        return identity;
    }
    fn membership(ctx: *anyopaque, a: Allocator, uid: []const u8) !?auth.Membership {
        const self: *Access = @ptrCast(@alignCast(ctx));
        const doc = (try self.db.get(a, Member, "memberships", &memberKey(uid), null)) orelse return null;
        return try doc.fields.decode();
    }
};

const Pointer = struct { revision: fs.Text, search: fs.Text };
const Generation = struct {
    // Private publisher-only record. Large content and indexes remain in GCS.
    validated: fs.Flag,
    withdrawn: fs.Flag,
    publication: fs.Text,
    correction_batch: ?fs.Text = null,
    fn decode(self: Generation, a: Allocator, document: q.Id, target: Pointer) !catalog.Publication {
        if (!self.validated.booleanValue or self.withdrawn.booleanValue) return error.NotFound;
        const pubrec = try std.json.parseFromSliceLeaky(catalog.Publication, a, self.publication.stringValue, .{});
        if (pubrec.state == .authored) return error.InvalidArtifact;
        if (!std.mem.eql(u8, &document, &pubrec.document) or !matches(target, .{ .revision = pubrec.revision, .search = pubrec.search.digest })) return error.InvalidArtifact;
        try pubrec.readable();
        return pubrec;
    }
};

fn matches(p: Pointer, expected: catalog.Expectation) bool {
    return std.mem.eql(u8, p.revision.stringValue, &std.fmt.bytesToHex(expected.revision, .lower)) and std.mem.eql(u8, p.search.stringValue, &std.fmt.bytesToHex(expected.search, .lower));
}
fn generationKey(a: Allocator, document: q.Id, target: Pointer) ![]const u8 {
    if (target.revision.stringValue.len != 32 or target.search.stringValue.len != 64) return error.InvalidArtifact;
    return std.fmt.allocPrint(a, "{s}_{s}_{s}", .{ std.fmt.bytesToHex(document, .lower), target.revision.stringValue, target.search.stringValue });
}

pub fn active(tx: fs.Transaction, document: q.Id, revision: q.Id) !catalog.Publication {
    const pointer = (try tx.get(Pointer, "documents", &std.fmt.bytesToHex(document, .lower))) orelse return error.NotFound;
    if (!std.mem.eql(u8, pointer.fields.revision.stringValue, &std.fmt.bytesToHex(revision, .lower))) return error.SourceChanged;
    const key = try generationKey(tx.arena, document, pointer.fields);
    const generation = (try tx.get(Generation, "publication_generations", key)) orelse return error.InvalidArtifact;
    return generation.fields.decode(tx.arena, document, pointer.fields);
}

pub const Publications = struct {
    allocator: Allocator,
    db: fs.Firestore,
    pub fn catalogApi(self: *Publications) catalog.Catalog {
        return .{ .context = self, .list = list, .current = current, .commit = commit };
    }

    fn list(ctx: *anyopaque, a: Allocator, _: []const u8, limit: u8, cursor: ?[]const u8) !catalog.Page {
        const self: *Publications = @ptrCast(@alignCast(ctx));
        if (limit == 0 or limit > 25) return error.BadRequest;
        const prefix = try std.fmt.allocPrint(a, "/v1/projects/{s}/databases/(default)/documents/documents", .{try @import("google.zig").segment(a, self.db.project)});
        const page = if (cursor) |value| try std.mem.concat(a, u8, &.{ "&pageToken=", try @import("google.zig").segment(a, value) }) else "";
        const path = try std.fmt.allocPrint(a, "{s}?pageSize={d}{s}", .{ prefix, limit, page });
        const r = try self.db.transport.call(a, .{ .service = .firestore, .method = .GET, .path = path, .limit = 131072 });
        if (r.status == 400) return error.BadRequest;
        if (r.status != 200) return error.FirestoreUnavailable;
        const List = struct { documents: []const fs.Document(Pointer) = &.{}, nextPageToken: ?[]const u8 = null };
        const data = try std.json.parseFromSliceLeaky(List, a, r.body, .{ .ignore_unknown_fields = true });
        if (data.documents.len > limit) return error.InvalidResponse;
        const out = try a.alloc(catalog.Publication, data.documents.len);
        var n: usize = 0;
        for (data.documents) |doc| {
            const base = prefix[4..];
            if (doc.name.len != base.len + 33 or !std.mem.startsWith(u8, doc.name, base) or doc.name[base.len] != '/') return error.InvalidResponse;
            var id: q.Id = undefined;
            _ = try std.fmt.hexToBytes(&id, doc.name[base.len + 1 ..]);
            const key = try generationKey(a, id, doc.fields);
            const g = (try self.db.get(a, Generation, "publication_generations", key, null)) orelse return error.InvalidArtifact;
            out[n] = g.fields.decode(a, id, doc.fields) catch |err| switch (err) {
                error.NotFound => continue,
                else => return err,
            };
            n += 1;
        }
        return .{ .items = out[0..n], .next = data.nextPageToken };
    }
    fn current(ctx: *anyopaque, a: Allocator, _: []const u8, document: q.Id) !?catalog.Publication {
        const self: *Publications = @ptrCast(@alignCast(ctx));
        const p = (try self.db.get(a, Pointer, "documents", &std.fmt.bytesToHex(document, .lower), null)) orelse return null;
        const key = try generationKey(a, document, p.fields);
        const g = (try self.db.get(a, Generation, "publication_generations", key, null)) orelse return error.InvalidArtifact;
        return try g.fields.decode(a, document, p.fields);
    }

    fn commit(ctx: *anyopaque, uid: []const u8, expected: ?catalog.Expectation, candidate: catalog.Publication) !void {
        const self: *Publications = @ptrCast(@alignCast(ctx));
        try candidate.readable();
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var tx = try self.db.begin(a);
        defer tx.abort();
        const membership = (try tx.get(Member, "memberships", &memberKey(uid))) orelse return error.Forbidden;
        const member = try membership.fields.decode();
        if (member.state != .approved or (!member.operator and !member.administrator) or (member.expires_at != null and member.expires_at.? <= std.time.timestamp())) return error.Forbidden;
        const doc = std.fmt.bytesToHex(candidate.document, .lower);
        const revision = std.fmt.bytesToHex(candidate.revision, .lower);
        const search = std.fmt.bytesToHex(candidate.search.digest, .lower);
        const target = Pointer{ .revision = fs.text(&revision), .search = fs.text(&search) };
        const prior = try tx.get(Pointer, "documents", &doc);
        const key = try generationKey(a, candidate.document, target);
        const generation = (try tx.get(Generation, "publication_generations", key)) orelse return error.NotStaged;
        const staged = try generation.fields.decode(a, candidate.document, target);
        if (!std.mem.eql(u8, &candidate.artifact.digest, &staged.artifact.digest) or candidate.artifact.generation != staged.artifact.generation) return error.InvalidArtifact;
        if (prior) |p| {
            if (matches(p.fields, .{ .revision = candidate.revision, .search = candidate.search.digest })) return;
            if (!matches(p.fields, expected orelse return error.Conflict)) return error.Conflict;
            const base = expected.?.revision;
            if (!std.mem.eql(u8, &base, &candidate.revision)) try @import("corrections.zig").checkPublication(tx, candidate.document, base, generation.fields.correction_batch);
        } else if (expected != null) return error.Conflict;
        const audit_key = q.hash(try std.mem.concat(a, u8, &.{ key, if (prior) |p| p.updateTime else "initial" }));
        const actor = memberKey(uid);
        const pointer = .{ .name = try self.db.name(a, "documents", &doc), .fields = target };
        const audit = .{ .name = try self.db.name(a, "publication_events", &std.fmt.bytesToHex(audit_key, .lower)), .fields = .{
            .actor = fs.text(&actor),
            .generation = fs.text(key),
            .previous = fs.text(if (prior) |p| p.fields.revision.stringValue else ""),
            .previous_search = fs.text(if (prior) |p| p.fields.search.stringValue else ""),
            .timestamp = try fs.Integer.from(a, std.time.timestamp()),
        } };
        try tx.commit(.{ .{ .update = pointer }, .{ .update = audit, .currentDocument = .{ .exists = false } } });
    }
};

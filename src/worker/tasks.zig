//! Cloud Tasks is an at-least-once delivery channel. Keep dispatch_pending
//! true until the worker claims the job, even after a successful submission.
const std = @import("std");
const q = @import("quilldoc");
const Message = @import("quill_proto").StageDelivery;
const google = @import("../storage/google.zig");
const jobs = @import("jobs.zig");
const Allocator = std.mem.Allocator;

pub const Delivery = struct {
    key: q.Hash,
    next_fence: u64,

    pub fn decode(a: Allocator, bytes: []const u8) !Delivery {
        if (bytes.len == 0 or bytes.len > 64) return error.InvalidDelivery;
        var reader = std.Io.Reader.fixed(bytes);
        var message = try Message.decode(&reader, a);
        defer message.deinit(a);
        if (message.stage_key.len != 32 or message.next_fence == 0 or std.mem.allEqual(u8, message.stage_key, 0)) return error.InvalidDelivery;
        return .{ .key = message.stage_key[0..32].*, .next_fence = message.next_fence };
    }
};

fn timestamp(a: Allocator, seconds: i64) !?[]const u8 {
    if (seconds == 0) return null;
    if (seconds < 0 or seconds > 253402300799) return error.InvalidDeadline;
    const epoch = std.time.epoch.EpochSeconds{ .secs = @intCast(seconds) };
    const year = epoch.getEpochDay().calculateYearDay();
    const date = year.calculateMonthDay();
    const clock = epoch.getDaySeconds();
    return try std.fmt.allocPrint(a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ year.year, date.month.numeric(), date.day_index + 1, clock.getHoursIntoDay(), clock.getMinutesIntoHour(), clock.getSecondsIntoMinute() });
}

pub const Queue = struct {
    transport: google.Transport,
    project: []const u8,
    location: []const u8,
    queue: []const u8,
    worker_origin: []const u8,
    service_account: []const u8,

    stage: jobs.Stage = .validate,

    pub const Submission = enum { created, duplicate };

    pub fn submit(self: Queue, a: Allocator, job: jobs.Job) !Submission {
        if (job.input.stage != self.stage) return error.NotPending;
        if (!job.dispatch_pending or (job.state != .queued and job.state != .retryable_failure) or job.attempts >= job.max_attempts) return error.NotPending;
        if (!std.mem.startsWith(u8, self.worker_origin, "https://") or self.worker_origin.len <= 8 or self.worker_origin.len > 263) return error.InvalidWorker;
        for (self.worker_origin[8..]) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '.') return error.InvalidWorker;
        if (!std.mem.endsWith(u8, self.service_account, ".iam.gserviceaccount.com") or std.mem.indexOfScalar(u8, self.service_account, '@') == null) return error.InvalidAccount;
        for ([_][]const u8{ self.project, self.location, self.queue }) |part| {
            if (part.len == 0 or part.len > 100) return error.InvalidQueue;
            for (part) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.InvalidQueue;
        }
        const key = try job.input.key();
        const fence = try std.math.add(u64, job.fence, 1);
        const message = Message{ .stage_key = &key, .next_fence = fence };
        var raw: [64]u8 = undefined;
        var writer = std.Io.Writer.fixed(&raw);
        try message.encode(&writer, a);
        var encoded: [88]u8 = undefined;
        const body = std.base64.standard.Encoder.encode(&encoded, writer.buffered());
        const parent = try std.fmt.allocPrint(a, "projects/{s}/locations/{s}/queues/{s}/tasks", .{ self.project, self.location, self.queue });
        const name = try std.fmt.allocPrint(a, "{s}/{s}-{d}", .{ parent, std.fmt.bytesToHex(key, .lower), fence });
        const request = .{ .httpMethod = "POST", .url = try std.mem.concat(a, u8, &.{ self.worker_origin, "/internal/stages" }), .headers = .{ .@"Content-Type" = "application/x-protobuf" }, .body = body, .oidcToken = .{ .serviceAccountEmail = self.service_account, .audience = self.worker_origin } };
        const json = try std.json.Stringify.valueAlloc(a, .{ .task = .{ .name = name, .scheduleTime = try timestamp(a, job.retry_at), .httpRequest = request } }, .{ .emit_null_optional_fields = false });
        const reply = try self.transport.call(a, .{ .service = .tasks, .method = .POST, .path = try std.mem.concat(a, u8, &.{ "/v2/", parent }), .body = json, .limit = 65536 });
        // A recently deleted task can also return ALREADY_EXISTS. Do not
        // acknowledge a worker claim or clear the durable intent here.
        if (reply.status == 409) return .duplicate;
        if (reply.status == 429) return error.Throttled;
        if (reply.status != 200) return error.SubmissionFailed;
        const result = try std.json.parseFromSliceLeaky(struct { name: []const u8 }, a, reply.body, .{ .ignore_unknown_fields = true });
        if (!std.mem.eql(u8, result.name, name)) return error.InvalidResponse;
        return .created;
    }
};

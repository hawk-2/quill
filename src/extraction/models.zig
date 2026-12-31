//! An operator supplies the allowlist after evaluation. No default endpoint,
//! price or escalation is authorized by this module.
const std = @import("std");

pub const Family = enum { flash, flash_lite, helium };
pub const Task = enum { metadata, prose, math, solution };
pub const Usage = struct {
    input: u32,
    output: u32,
    images: u32 = 0,
    reasoning: u32 = 0,
};

/// Integer USD nanodollars per unit. Image units exclude tokens already
/// counted as input. Use a conservative upper rate for tiered pricing.
pub const Rates = struct {
    input: u64,
    output: u64,
    images: ?u64 = null,
    reasoning: ?u64 = null,

    pub fn cost(self: Rates, units: Usage) !u64 {
        var total: u64 = 0;
        inline for (std.meta.fields(Usage)) |field| {
            const count = @field(units, field.name);
            if (count != 0) {
                const configured: ?u64 = @field(self, field.name);
                const rate = configured orelse return error.MissingPrice;
                if (rate == 0) return error.MissingPrice;
                const line = try std.math.mul(u64, count, rate);
                total = try std.math.add(u64, total, line);
            }
        }
        return total;
    }
};

pub const Model = struct {
    id: []const u8,
    region: []const u8,
    family: Family,
    lifecycle: enum { candidate, active, retired },
    evaluated: std.enums.EnumSet(Task),
    vision: bool,
    batch: bool,
    max_output: u32,
    max_input: u32,
    rates: Rates,
};

pub const Request = struct {
    id: []const u8,
    region: []const u8,
    task: Task,
    ceiling: Usage,
    batch: bool = false,
    exceptional_failure: bool = false,
    payload_hash: ?[32]u8 = null,
};
pub const Escalation = struct {
    enabled: bool = false,
    global_limit: u64 = 0,
    job_limit: u64 = 0,
};
pub const Quote = struct { model: Model, maximum: u64 };

fn identifier(value: []const u8) bool {
    if (value.len == 0 or value.len > 128 or !std.ascii.isAlphanumeric(value[0])) return false;
    for (value) |c| if (!std.ascii.isDigit(c) and !std.ascii.isLower(c) and c != '-' and c != '.') return false;
    return true;
}

fn validFamily(model: Model) bool {
    if (!identifier(model.id) or !identifier(model.region)) return false;
    var parts = std.mem.tokenizeScalar(u8, model.id, '-');
    const prefix = parts.next() orelse return false;
    var flash = false;
    var lite = false;
    while (parts.next()) |part| {
        if (std.mem.startsWith(u8, part, "pro") or std.mem.eql(u8, part, "latest")) return false;
        if (std.mem.eql(u8, part, "flash")) flash = true;
        if (std.mem.eql(u8, part, "lite")) lite = true;
    }
    return switch (model.family) {
        .flash, .flash_lite => std.mem.eql(u8, prefix, "gemini") and flash and lite == (model.family == .flash_lite),
        .helium => std.mem.eql(u8, prefix, "helium") and !flash and !lite,
    };
}

/// A quote is not permission to dispatch. The caller must reserve all
/// applicable counters atomically using the chosen model and ceiling.
pub fn quote(registry: []const Model, req: Request, escalation: Escalation) !Quote {
    var selected: ?Model = null;
    for (registry) |model| {
        if (!std.mem.eql(u8, model.id, req.id) or !std.mem.eql(u8, model.region, req.region)) continue;
        if (selected != null) return error.AmbiguousModel;
        selected = model;
    }
    const model = selected orelse return error.UnknownModel;
    if (!validFamily(model) or model.lifecycle != .active or !model.evaluated.contains(req.task)) return error.ModelDenied;
    const units = req.ceiling;
    if (units.input == 0 or units.output == 0 or units.input > model.max_input or
        @as(u64, units.output) + units.reasoning > model.max_output or
        (units.images != 0 and !model.vision) or (req.batch and !model.batch)) return error.UnsupportedRequest;
    if (model.family == .flash_lite and (req.task == .math or req.task == .solution)) return error.ModelDenied;
    const maximum = try model.rates.cost(units);
    if (model.family == .helium and (!escalation.enabled or !req.exceptional_failure or maximum > escalation.global_limit or maximum > escalation.job_limit)) return error.EscalationDenied;
    return .{ .model = model, .maximum = maximum };
}

test "exact registry, approved task, price coverage and ceilings" {
    const t = std.testing;
    var model = Model{
        .id = "gemini-test-flash-001",
        .region = "test",
        .family = .flash,
        .lifecycle = .active,
        .evaluated = .initMany(&.{ .math, .prose, .solution }),
        .vision = true,
        .batch = false,
        .max_input = 100,
        .max_output = 20,
        .rates = .{ .input = 1, .output = 2, .images = 3, .reasoning = 4 },
    };
    var req = Request{ .id = model.id, .region = model.region, .task = .math, .ceiling = .{ .input = 20, .output = 10, .images = 2, .reasoning = 5 } };
    try t.expectEqual(66, (try quote(&.{model}, req, .{})).maximum);
    try t.expectError(error.AmbiguousModel, quote(&.{ model, model }, req, .{}));
    try t.expectError(error.UnknownModel, quote(&.{}, req, .{}));
    model.lifecycle = .retired;
    try t.expectError(error.ModelDenied, quote(&.{model}, req, .{}));
    model.lifecycle = .active;
    req.ceiling.reasoning = 11;
    try t.expectError(error.UnsupportedRequest, quote(&.{model}, req, .{}));
    req.ceiling.reasoning = 5;
    model.rates.reasoning = null;
    try t.expectError(error.MissingPrice, quote(&.{model}, req, .{}));
    model.rates.reasoning = std.math.maxInt(u64);
    try t.expectError(error.Overflow, quote(&.{model}, req, .{}));
    model.rates.reasoning = 4;
    model.id = "gemini-test-pro-flash";
    req.id = model.id;
    try t.expectError(error.ModelDenied, quote(&.{model}, req, .{}));
    model.id = "gemini-test-flash-lite-001";
    req.id = model.id;
    try t.expectError(error.ModelDenied, quote(&.{model}, req, .{}));
    model.family = .flash_lite;
    try t.expectError(error.ModelDenied, quote(&.{model}, req, .{}));
    req.task = .solution;
    try t.expectError(error.ModelDenied, quote(&.{model}, req, .{}));
    req.task = .prose;
    _ = try quote(&.{model}, req, .{});
    model.family = .helium;
    model.id = "helium-test";
    req.id = model.id;
    try t.expectError(error.EscalationDenied, quote(&.{model}, req, .{}));
    var policy = Escalation{ .enabled = true, .global_limit = 80, .job_limit = 66 };
    try t.expectError(error.EscalationDenied, quote(&.{model}, req, policy));
    req.exceptional_failure = true;
    _ = try quote(&.{model}, req, policy);
    policy.job_limit = 65;
    try t.expectError(error.EscalationDenied, quote(&.{model}, req, policy));
}

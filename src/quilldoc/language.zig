const std = @import("std");
const ascii = std.ascii;

fn all(bytes: []const u8, comptime accepts: fn (u8) bool) bool {
    for (bytes) |b| if (!accepts(b)) return false;
    return bytes.len != 0;
}

fn variant(bytes: []const u8) bool {
    return bytes.len >= 5 or (bytes.len == 4 and ascii.isDigit(bytes[0]));
}

/// RFC 5646 syntax, without consulting the mutable IANA subtag registry.
pub fn check(tag: []const u8) !void {
    const bad = error.InvalidFormat;
    const grandfathered = [_][]const u8{
        "en-GB-oed", "i-ami",     "i-bnn",     "i-default",  "i-enochian",  "i-hak",  "i-klingon",
        "i-lux",     "i-mingo",   "i-navajo",  "i-pwn",      "i-tao",       "i-tay",  "i-tsu",
        "sgn-BE-FR", "sgn-BE-NL", "sgn-CH-DE", "art-lojban", "cel-gaulish", "no-bok", "no-nyn",
        "zh-guoyu",  "zh-hakka",  "zh-min",    "zh-min-nan", "zh-xiang",
    };
    for (grandfathered) |legacy| if (ascii.eqlIgnoreCase(tag, legacy)) return;
    var parts = std.mem.splitScalar(u8, tag, '-');
    while (parts.next()) |p| if (p.len > 8 or !all(p, ascii.isAlphanumeric)) return bad;
    parts.reset();
    const lang = parts.next().?;
    if (ascii.eqlIgnoreCase(lang, "x")) return if (parts.next() != null) {} else bad;
    if (lang.len < 2 or !all(lang, ascii.isAlphabetic)) return bad;
    var p = parts.next() orelse return;
    if (lang.len <= 3) {
        for (0..3) |_| {
            if (p.len != 3 or !all(p, ascii.isAlphabetic)) break;
            p = parts.next() orelse return;
        }
    }
    if (p.len == 4 and all(p, ascii.isAlphabetic)) p = parts.next() orelse return;
    if ((p.len == 2 and all(p, ascii.isAlphabetic)) or (p.len == 3 and all(p, ascii.isDigit))) p = parts.next() orelse return;
    var seen: [64][]const u8 = undefined;
    var n: usize = 0;
    while (variant(p)) {
        for (seen[0..n]) |prev| if (ascii.eqlIgnoreCase(p, prev)) return bad;
        if (n == seen.len) return error.ResourceLimit;
        seen[n] = p;
        n += 1;
        p = parts.next() orelse return;
    }
    var singles = std.StaticBitSet(128).initEmpty();
    while (true) {
        if (p.len != 1) return bad;
        const key = ascii.toLower(p[0]);
        if (singles.isSet(key)) return bad;
        singles.set(key);
        p = parts.next() orelse return bad;
        if (key == 'x') return;
        if (p.len == 1) return bad;
        while (p.len > 1) p = parts.next() orelse return;
    }
}

test "language tags include private uses and reject duplicate variants and extensions" {
    for ([_][]const u8{ "und", "zh-Hant-HK", "es-419", "x-example", "i-klingon", "de-CH-1901-u-ca-gregory-x-test" }) |tag| try check(tag);
    for ([_][]const u8{ "", "x", "en-", "us_ascii", "en--US", "1A", "en-x", "de-1901-1901", "en-u-ca-U-co", "en-a-b", "en-123456789" }) |tag| try std.testing.expectError(error.InvalidFormat, check(tag));
}

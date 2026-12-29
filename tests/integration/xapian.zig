const std = @import("std");

extern fn probe_xapian() c_int;

test "in-memory posting and missing document exception" {
    try std.testing.expectEqual(0, probe_xapian());
}

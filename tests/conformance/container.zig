const std = @import("std");
const q = @import("quilldoc");

test "BLAKE3 empty input reference vector" {
    try std.testing.expectEqualStrings("af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262", &std.fmt.bytesToHex(q.hash(""), .lower));
}

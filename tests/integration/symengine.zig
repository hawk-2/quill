const std = @import("std");
const c = @cImport({
    @cInclude("symengine/cwrapper.h");
});

test "SymEngine C API allocates and adds integer expressions" {
    const n = c.basic_new_heap() orelse return error.OutOfMemory;
    defer c.basic_free_heap(n);
    const sum = c.basic_new_heap() orelse return error.OutOfMemory;
    defer c.basic_free_heap(sum);
    try std.testing.expectEqual(@as(c.symengine_exceptions_t, c.SYMENGINE_NO_EXCEPTION), c.integer_set_si(n, 21));
    try std.testing.expectEqual(@as(c.symengine_exceptions_t, c.SYMENGINE_NO_EXCEPTION), c.basic_add(sum, n, n));
    try std.testing.expectEqual(42, c.integer_get_si(sum));
}

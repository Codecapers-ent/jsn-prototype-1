const std = @import("std");
const exports = @import("exports.zig");
const jit_symbols = @import("jit-symbols.zig");

test "address_of finds a runtime function" {
    const address = jit_symbols.address_of("jsn_add").?;
    try std.testing.expectEqual(@intFromPtr(&exports.jsn_add), address);
}

test "address_of returns null for an unknown name" {
    try std.testing.expectEqual(@as(?u64, null), jit_symbols.address_of("jsn_no_such_function"));
}

test "symbols holds only jsn_ functions" {
    try std.testing.expect(jit_symbols.symbols.len > 10);
    for (jit_symbols.symbols) |symbol| {
        try std.testing.expect(std.mem.startsWith(u8, symbol.name, "jsn_"));
    }
}

//
// The runtime functions that code compiled at run time calls, by symbol name. The ahead-of-time
// linker resolves a runtime_symbol relocation through the runtime image's export table; the
// Function constructors' run-time compiler resolves the same names here, against the functions of
// this running image.
//

const std = @import("std");
const exports = @import("exports.zig");

const assert = std.debug.assert;

//
// One runtime function: its symbol name and its address.
//
pub const Symbol = struct {
    name: []const u8,
    address: *const anyopaque,
};

//
// Every `jsn_` function of exports.zig, in declaration order.
//
pub const symbols: []const Symbol = collect: {
    @setEvalBranchQuota(100_000);
    const declarations = @typeInfo(exports).@"struct".decls;
    var found: [declarations.len]Symbol = undefined;
    var count: usize = 0;
    for (declarations) |declaration| {
        if (!std.mem.startsWith(u8, declaration.name, "jsn_")) {
            continue;
        }
        const field = @field(exports, declaration.name);
        if (@typeInfo(@TypeOf(field)) != .@"fn") {
            continue;
        }
        found[count] = .{ .name = declaration.name, .address = @ptrCast(&field) };
        count += 1;
    }
    const final = found[0..count].*;
    break :collect &final;
};

//
// Returns the address of the runtime function `name`, or null when the runtime has none.
//
pub fn address_of(name: []const u8) ?u64 {
    assert(name.len > 0);
    for (symbols) |symbol| {
        if (std.mem.eql(u8, symbol.name, name)) {
            return @intFromPtr(symbol.address);
        }
    }
    return null;
}

test {
    _ = @import("jit-symbols.test.zig");
}

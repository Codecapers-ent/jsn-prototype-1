//
// A stand-in for an imports table in the platform tests: every entry is a function that
// counts its calls, keeps the arguments of its latest call and either runs the handler a test
// set for its index or returns the result the test set, zero by default. The platform code
// calls these through the table as it calls the real system functions, so a test reaches the
// wrapper code without the system it wraps.
//

const std = @import("std");

//
// The most arguments a stand-in reads. The calling conventions pass the first ones in
// registers and the rest on the stack, where the stand-in reads the caller's frame for any it
// was not given and ignores them.
//
pub const argument_count = 12;

//
// The arguments of one call, as integers.
//
pub const Arguments = [argument_count]u64;

//
// A handler a test sets for one index: it receives the arguments and returns the result.
//
pub const Handler = *const fn (arguments: *const Arguments) u64;

//
// The most entries a table holds.
//
pub const capacity = 512;

//
// Per index: the handler, the result returned when there is no handler, the calls made and
// the arguments of the latest call.
//
pub var handlers: [capacity]?Handler = @splat(null);
pub var results: [capacity]u64 = @splat(0);
pub var calls: [capacity]u32 = @splat(0);
pub var latest: [capacity]Arguments = @splat(@splat(0));

//
// Clears every handler, result, count and argument record, for the start of a test.
//
pub fn reset() void {
    handlers = @splat(null);
    results = @splat(0);
    calls = @splat(0);
    latest = @splat(@splat(0));
}

//
// Returns the stand-in function of one index under a calling convention.
//
fn Entry(comptime index: usize, comptime convention: std.builtin.CallingConvention) type {
    return struct {
        fn call(
            a0: u64,
            a1: u64,
            a2: u64,
            a3: u64,
            a4: u64,
            a5: u64,
            a6: u64,
            a7: u64,
            a8: u64,
            a9: u64,
            a10: u64,
            a11: u64,
        ) callconv(convention) u64 {
            const arguments: Arguments = .{ a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11 };
            calls[index] += 1;
            latest[index] = arguments;
            if (handlers[index]) |handler| {
                return handler(&arguments);
            }
            return results[index];
        }
    };
}

//
// Returns a table of `count` stand-ins under a calling convention.
//
pub fn table(
    comptime count: usize,
    comptime convention: std.builtin.CallingConvention,
) [count]u64 {
    comptime std.debug.assert(count <= capacity);
    var entries: [count]u64 = undefined;
    inline for (0..count) |index| {
        entries[index] = @intFromPtr(&Entry(index, convention).call);
    }
    return entries;
}

//
// Reads an argument as a pointer to a value of type T.
//
pub fn pointer(comptime T: type, argument: u64) *T {
    std.debug.assert(argument != 0);
    return @ptrFromInt(argument);
}

//
// Reads an argument as a many-item pointer to values of type T.
//
pub fn many(comptime T: type, argument: u64) [*]T {
    std.debug.assert(argument != 0);
    return @ptrFromInt(argument);
}

//
// Reads a zero-terminated UTF-16 argument into ASCII text in a buffer, for checks of the
// names the platform code passes. Code points past ASCII read as '?'.
//
pub fn wide_text(argument: u64, buffer: []u8) []u8 {
    const wide = many(u16, argument);
    var length: usize = 0;
    while (wide[length] != 0 and length < buffer.len) : (length += 1) {
        const unit = wide[length];
        buffer[length] = if (unit < 0x80) @intCast(unit) else '?';
    }
    return buffer[0..length];
}

//
// Writes ASCII text as UTF-16 with a zero after it into a buffer argument, returning the
// units written before the zero.
//
pub fn store_wide(argument: u64, text: []const u8) u32 {
    const wide = many(u16, argument);
    for (text, 0..) |byte, index| {
        wide[index] = byte;
    }
    wide[text.len] = 0;
    return @intCast(text.len);
}

//
// A handler that returns one, the success of most Windows calls.
//
pub fn succeed(_: *const Arguments) u64 {
    return 1;
}

//
// The native stack limit: before compiled code runs and before the runtime recurses through
// objects, check_stack throws a RangeError "Maximum call stack size exceeded" when the stack
// pointer is below the limit of the stack running now, so unbounded recursion is a catchable
// exception rather than a crash. The limit leaves a margin above the end of the stack for the
// work of throwing.
//

const std = @import("std");
const coroutine = @import("coroutine.zig");
const errors = @import("errors.zig");
const platform_module = @import("platform.zig");
const runtime_state = @import("runtime-state.zig");

const assert = std.debug.assert;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;

//
// The bytes of the main stack compiled code may use below rt.stack_base on Linux and macOS,
// whose main thread stack is 8 MiB by default: 7 MiB, leaving 1 MiB for the startup frames and
// the work of throwing.
//
pub const main_stack_budget_unix: u64 = 7 * 1024 * 1024;

//
// The same on Windows, whose executables reserve 8 MiB of main stack (pe-file.zig), as Linux and
// macOS give: 7 MiB.
//
pub const main_stack_budget_windows: u64 = 7 * 1024 * 1024;

//
// The bytes kept free above a coroutine stack's guard page for the work of throwing.
//
pub const coroutine_stack_margin: u64 = 64 * 1024;

//
// Returns the lowest stack address the code running now may reach before check_stack throws:
// on a coroutine, the end of its stack above the guard page plus a margin; on the main stack,
// rt.stack_base less the platform's budget.
//
pub fn stack_limit_of(rt: *const Runtime) u64 {
    if (rt.current_coroutine != 0) {
        const record: *const coroutine.Coroutine = @ptrFromInt(rt.current_coroutine);
        return record.mapping + coroutine.guard_length + coroutine_stack_margin;
    }
    const budget = main_budget_of(rt.platform.os);
    if (rt.stack_base <= budget) {
        return 0;
    }
    return rt.stack_base - budget;
}

//
// Returns the main stack budget of an operating system.
//
pub fn main_budget_of(os: platform_module.Os) u64 {
    return switch (os) {
        .windows => main_stack_budget_windows,
        .linux, .macos => main_stack_budget_unix,
    };
}

//
// Returns whether the stack address `address` is below the limit of the stack running now.
//
pub fn is_exhausted(rt: *const Runtime, address: u64) bool {
    return address < stack_limit_of(rt);
}

//
// Throws a RangeError "Maximum call stack size exceeded" when the caller's frame is below the
// limit of the stack running now.
//
pub inline fn check_stack(rt: *Runtime) Thrown!void {
    if (is_exhausted(rt, @frameAddress())) {
        return throw_stack_overflow(rt);
    }
}

//
// Throws the stack overflow RangeError.
//
pub fn throw_stack_overflow(rt: *Runtime) Thrown {
    return errors.throw_range_error(rt, "Maximum call stack size exceeded");
}

test {
    _ = @import("stack-limit.test.zig");
}

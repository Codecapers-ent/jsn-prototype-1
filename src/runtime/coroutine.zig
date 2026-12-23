//
// Runs code on stacks of its own, so a generator, an async function or an async module body can
// stop in the middle of its compiled code at a yield or an await and go on later from the same
// place. Each coroutine has a 256 KiB stack mapped from the platform with an inaccessible guard
// below it; switch_stack saves the callee-saved registers and the stack pointer of one stack and
// loads another's. The Coroutine record sits at the top of its own stack mapping. Finished stacks
// go to a pool for the next coroutine.
//

const std = @import("std");
const builtin = @import("builtin");
const gc = @import("gc.zig");
const platform_module = @import("platform.zig");
const runtime_state = @import("runtime-state.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;

//
// The usable stack of a coroutine.
//
pub const stack_length: u64 = 256 * 1024;

//
// The inaccessible bytes below each stack, so an overflow faults.
//
pub const guard_length: u64 = platform_module.mapping_granularity;

//
// The length of a coroutine's mapping: its guard and its stack, with its record at the top.
//
pub const mapping_length: u64 = guard_length + stack_length;

//
// How many finished stacks the pool keeps.
//
pub const pooled_stack_max: u64 = 16;

//
// The calling convention switch_stack and the coroutine entry use: System V on x86_64 and
// AAPCS64 on aarch64, whatever the host's C convention is, because their assembly saves exactly
// those conventions' callee-saved registers.
//
pub const switch_call: std.builtin.CallingConvention = switch (builtin.cpu.arch) {
    .x86_64 => .{ .x86_64_sysv = .{} },
    else => .c,
};

//
// The states of a coroutine.
//
pub const coroutine_state = struct {
    pub const fresh: u64 = 0;
    pub const running: u64 = 1;
    pub const suspended: u64 = 2;
    pub const finished: u64 = 3;
};

//
// The function a coroutine runs: it gets the coroutine's argument and must end with
// finish_coroutine.
//
pub const EntryFunction = *const fn (rt: *Runtime, argument: u64) callconv(switch_call) noreturn;

//
// A coroutine, at the top of its stack mapping.
//
pub const Coroutine = extern struct {
    //
    // The stack pointer saved when it suspended or before it first ran.
    //
    saved_stack_pointer: u64,

    //
    // The stack pointer of the code that resumed it, saved while it runs.
    //
    resumer_stack_pointer: u64,

    //
    // The coroutine that resumed it, or 0 for the native stack.
    //
    resumer: u64,

    //
    // The address of its mapping.
    //
    mapping: u64,

    //
    // coroutine_state.
    //
    state: u64,

    //
    // The next pooled stack, while in the pool.
    //
    next_free: u64,

    //
    // The coroutine object (a NaN-boxed generator or async function object) the coroutine runs,
    // which jsn_yield and jsn_await find through rt.current_coroutine.
    //
    owner: u64,
};

//
// Returns the address of the coroutine record of a mapping, which is also the top of its stack.
//
pub fn record_address_of(mapping: u64) u64 {
    const address = std.mem.alignBackward(u64, mapping + mapping_length - @sizeOf(Coroutine), 16);
    assert(address > mapping + guard_length);
    return address;
}

//
// Returns the top of a coroutine's stack: the highest address its frames use.
//
pub fn stack_top_of(coroutine_address: u64) u64 {
    assert(coroutine_address % 16 == 0);
    return coroutine_address;
}

//
// Makes a coroutine that will call `entry` with `argument` when first resumed, with a stack from
// the pool or a new mapping. Returns the coroutine's address.
//
pub fn create_coroutine(rt: *Runtime, entry: EntryFunction, argument: u64) u64 {
    var mapping: u64 = 0;
    if (rt.free_coroutine_stacks != 0) {
        const pooled: *Coroutine = @ptrFromInt(rt.free_coroutine_stacks);
        rt.free_coroutine_stacks = pooled.next_free;
        mapping = pooled.mapping;
    } else {
        const memory = platform_module.map_pages(&rt.platform, mapping_length) orelse {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        mapping = @intFromPtr(memory);
        _ = platform_module.protect_pages_none(&rt.platform, memory, guard_length);
    }
    const address = record_address_of(mapping);
    const coroutine: *Coroutine = @ptrFromInt(address);
    coroutine.* = .{
        .saved_stack_pointer = __create_coroutine_initial_frame(address, rt, entry, argument),
        .resumer_stack_pointer = 0,
        .resumer = 0,
        .mapping = mapping,
        .state = coroutine_state.fresh,
        .next_free = 0,
        .owner = 0,
    };
    return address;
}

//
// Writes the frame switch_stack pops when the coroutine first runs, below the stack top, and
// returns the stack pointer that points at it: zeroed callee-saved registers, except the two
// that carry the entry function and its argument to start_trampoline, and the trampoline as the
// return address.
//
pub fn __create_coroutine_initial_frame(
    top: u64,
    rt: *Runtime,
    entry: EntryFunction,
    argument: u64,
) u64 {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            // Popped in order: r15, r14 (runtime), r13 (argument), r12 (entry), rbx, rbp, then
            // the return address. The stack pointer is 16-byte aligned after the return.
            const frame_address = top - 64 + 8;
            const frame: [*]u64 = @ptrFromInt(frame_address);
            frame[0] = 0;
            frame[1] = @intFromPtr(rt);
            frame[2] = argument;
            frame[3] = @intFromPtr(entry);
            frame[4] = 0;
            frame[5] = 0;
            frame[6] = @intFromPtr(&start_trampoline);
            assert((frame_address + 7 * 8) % 16 == 0);
            return frame_address;
        },
        .aarch64 => {
            // Loaded in order: x19 (entry), x20 (argument), x21 (runtime) to x28, x29, x30, then
            // d8 to d15, 176 bytes in all.
            const frame_address = top - 176;
            const frame: [*]u64 = @ptrFromInt(frame_address);
            @memset(frame[0..22], 0);
            frame[0] = @intFromPtr(entry);
            frame[1] = argument;
            frame[2] = @intFromPtr(rt);
            frame[11] = @intFromPtr(&start_trampoline);
            assert(frame_address % 16 == 0);
            return frame_address;
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// The first code a coroutine runs: jumps to its entry function with the runtime and its
// argument, which the initial frame put in callee-saved registers, and with a return address of
// 0. The entry function never returns, and 0 marks the outermost frame, so a stack unwinder ends
// there rather than unwinding into this trampoline, which has no frame: Zig's unwinder on macOS
// on Apple silicon read the zero frame pointer below it and overflowed, which hung the unit
// tests in CI.
//
pub fn start_trampoline() callconv(.naked) noreturn {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            asm volatile (
                \\ movq %%r14, %%rdi
                \\ movq %%r13, %%rsi
                \\ pushq $0
                \\ jmpq *%%r12
            );
        },
        .aarch64 => {
            asm volatile (
                \\ mov x0, x21
                \\ mov x1, x20
                \\ mov x30, xzr
                \\ br x19
            );
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// Saves the callee-saved registers on the current stack, stores the stack pointer at
// `save_stack_pointer`, loads `load_stack_pointer` and restores the registers saved there, so it
// returns on the other stack where that stack last called switch_stack.
//
pub fn switch_stack() callconv(.naked) void {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            asm volatile (
                \\ pushq %%rbp
                \\ pushq %%rbx
                \\ pushq %%r12
                \\ pushq %%r13
                \\ pushq %%r14
                \\ pushq %%r15
                \\ movq %%rsp, (%%rdi)
                \\ movq %%rsi, %%rsp
                \\ popq %%r15
                \\ popq %%r14
                \\ popq %%r13
                \\ popq %%r12
                \\ popq %%rbx
                \\ popq %%rbp
                \\ retq
            );
        },
        .aarch64 => {
            asm volatile (
                \\ sub sp, sp, #176
                \\ stp x19, x20, [sp, #0]
                \\ stp x21, x22, [sp, #16]
                \\ stp x23, x24, [sp, #32]
                \\ stp x25, x26, [sp, #48]
                \\ stp x27, x28, [sp, #64]
                \\ stp x29, x30, [sp, #80]
                \\ stp d8, d9, [sp, #96]
                \\ stp d10, d11, [sp, #112]
                \\ stp d12, d13, [sp, #128]
                \\ stp d14, d15, [sp, #144]
                \\ mov x9, sp
                \\ str x9, [x0]
                \\ mov sp, x1
                \\ ldp x19, x20, [sp, #0]
                \\ ldp x21, x22, [sp, #16]
                \\ ldp x23, x24, [sp, #32]
                \\ ldp x25, x26, [sp, #48]
                \\ ldp x27, x28, [sp, #64]
                \\ ldp x29, x30, [sp, #80]
                \\ ldp d8, d9, [sp, #96]
                \\ ldp d10, d11, [sp, #112]
                \\ ldp d12, d13, [sp, #128]
                \\ ldp d14, d15, [sp, #144]
                \\ add sp, sp, #176
                \\ ret
            );
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// The signature switch_stack is called with.
//
pub const SwitchFunction = *const fn (
    save_stack_pointer: *u64,
    load_stack_pointer: u64,
) callconv(switch_call) void;

//
// Calls switch_stack.
//
pub fn __switch(save_stack_pointer: *u64, load_stack_pointer: u64) void {
    assert(load_stack_pointer != 0);
    const function: SwitchFunction = @ptrCast(&switch_stack);
    function(save_stack_pointer, load_stack_pointer);
}

//
// Runs a fresh or suspended coroutine until it suspends or finishes, then returns to the caller
// on the caller's stack.
//
pub fn resume_coroutine(rt: *Runtime, coroutine_address: u64) void {
    const coroutine: *Coroutine = @ptrFromInt(coroutine_address);
    assert(coroutine.state == coroutine_state.fresh or coroutine.state == coroutine_state.suspended);
    const previous = rt.current_coroutine;
    coroutine.resumer = previous;
    coroutine.state = coroutine_state.running;
    rt.current_coroutine = coroutine_address;
    __switch(&coroutine.resumer_stack_pointer, coroutine.saved_stack_pointer);
    rt.current_coroutine = previous;
    assert(coroutine.state != coroutine_state.running);
}

//
// Suspends the running coroutine and returns to its resumer. Returns when the coroutine is
// resumed again.
//
pub fn suspend_coroutine(rt: *Runtime) void {
    const coroutine_address = rt.current_coroutine;
    assert(coroutine_address != 0);
    const coroutine: *Coroutine = @ptrFromInt(coroutine_address);
    assert(coroutine.state == coroutine_state.running);
    coroutine.state = coroutine_state.suspended;
    __switch(&coroutine.saved_stack_pointer, coroutine.resumer_stack_pointer);
    assert(coroutine.state == coroutine_state.running);
    assert(rt.current_coroutine == coroutine_address);
}

//
// Ends the running coroutine and returns to its resumer for good. Its entry function calls it
// last; the resumer may then release the coroutine.
//
pub fn finish_coroutine(rt: *Runtime) noreturn {
    const coroutine_address = rt.current_coroutine;
    assert(coroutine_address != 0);
    const coroutine: *Coroutine = @ptrFromInt(coroutine_address);
    coroutine.state = coroutine_state.finished;
    __switch(&coroutine.saved_stack_pointer, coroutine.resumer_stack_pointer);
    unreachable;
}

//
// Returns whether a coroutine has finished.
//
pub fn is_finished(coroutine_address: u64) bool {
    const coroutine: *const Coroutine = @ptrFromInt(coroutine_address);
    return coroutine.state == coroutine_state.finished;
}

//
// Gives a coroutine's stack back to the pool, or unmaps it when the pool is full. The coroutine
// must not be running.
//
pub fn release_coroutine(rt: *Runtime, coroutine_address: u64) void {
    const coroutine: *Coroutine = @ptrFromInt(coroutine_address);
    assert(coroutine.state != coroutine_state.running);
    var pooled_count: u64 = 0;
    var pooled = rt.free_coroutine_stacks;
    while (pooled != 0) {
        pooled_count += 1;
        const record: *const Coroutine = @ptrFromInt(pooled);
        pooled = record.next_free;
    }
    if (pooled_count >= pooled_stack_max) {
        platform_module.unmap_pages(&rt.platform, @ptrFromInt(coroutine.mapping), mapping_length);
        return;
    }
    coroutine.state = coroutine_state.finished;
    coroutine.next_free = rt.free_coroutine_stacks;
    rt.free_coroutine_stacks = coroutine_address;
}

//
// Unmaps every pooled stack, when a test's runtime ends.
//
pub fn release_pooled_stacks(rt: *Runtime) void {
    while (rt.free_coroutine_stacks != 0) {
        const coroutine: *const Coroutine = @ptrFromInt(rt.free_coroutine_stacks);
        rt.free_coroutine_stacks = coroutine.next_free;
        platform_module.unmap_pages(&rt.platform, @ptrFromInt(coroutine.mapping), mapping_length);
    }
    assert(rt.free_coroutine_stacks == 0);
}

//
// Scans the suspended stacks of the code that resumed the running coroutine, and of the code
// that resumed that, down to the native stack.
//
pub fn scan_resumer_stacks(rt: *Runtime, mark_stack: *gc.MarkStack) void {
    var coroutine_address = rt.current_coroutine;
    while (coroutine_address != 0) {
        const coroutine: *const Coroutine = @ptrFromInt(coroutine_address);
        var top = rt.stack_base;
        if (coroutine.resumer != 0) {
            top = stack_top_of(coroutine.resumer);
        }
        gc.scan_range(rt, mark_stack, coroutine.resumer_stack_pointer, top);
        coroutine_address = coroutine.resumer;
    }
}

//
// Scans the stack of a suspended coroutine, whose frames hold values its object keeps alive.
//
pub fn scan_suspended_stack(
    rt: *Runtime,
    mark_stack: *gc.MarkStack,
    coroutine_address: u64,
) void {
    const coroutine: *const Coroutine = @ptrFromInt(coroutine_address);
    if (coroutine.state != coroutine_state.suspended) {
        return;
    }
    gc.scan_range(rt, mark_stack, coroutine.saved_stack_pointer, stack_top_of(coroutine_address));
}

test {
    _ = @import("coroutine.test.zig");
}

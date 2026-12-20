//
// Calls native functions with a signature known only when the program runs, and gives native
// code callback pointers that run JavaScript, for node:ffi, without making any code at run
// time. It does the work libffi does for node: ffi_call and the static trampolines of
// ffi_closure_alloc.
//
// A call is laid out in a CallFrame: the argument registers and the stack arguments as the
// calling convention places them, which a few instructions of assembly written ahead of time
// (jsn_ffi_invoke_sysv, jsn_ffi_invoke_win64 and jsn_ffi_invoke_aarch64) load before they call
// the function and after which they store the return registers. A callback pointer is one of a
// fixed pool of thunks assembled into the runtime image: thunk N puts N in a scratch register
// and jumps to jsn_ffi_callback_entry, which saves the argument registers and calls
// jsn_ffi_callback_dispatch, which reads the arguments as the convention placed them and runs
// the handler the slot was given. No memory is ever written with instructions or made
// executable, as CLAUDE.md requires; the pool is part of the runtime's own code.
//
// The runtime image is one file per processor, used on every operating system, so the
// convention is chosen when the program runs: System V or Microsoft x64 on x86_64, and AAPCS64
// or Apple's variant of it on aarch64. docs/ffi.md explains the design.
//

const std = @import("std");
const builtin = @import("builtin");

const assert = std.debug.assert;

//
// The native types a signature names, as libffi's ffi_type values do: node:ffi maps every
// type name to one of these.
//
pub const Type = enum(u8) {
    void,
    sint8,
    uint8,
    sint16,
    uint16,
    sint32,
    uint32,
    sint64,
    uint64,
    float,
    double,
    pointer,
};

//
// Returns the size in bytes of a value of `kind`, libffi's ffi_type size: 0 for void.
//
pub fn type_size(kind: Type) u64 {
    return switch (kind) {
        .void => 0,
        .sint8, .uint8 => 1,
        .sint16, .uint16 => 2,
        .sint32, .uint32, .float => 4,
        .sint64, .uint64, .double, .pointer => 8,
    };
}

//
// Returns whether `kind` goes in a floating-point register.
//
pub fn is_floating(kind: Type) bool {
    return kind == .float or kind == .double;
}

//
// The calling conventions a function can have: libffi's FFI_DEFAULT_ABI on each platform.
//
pub const Abi = enum(u8) {
    //
    // x86_64 Linux and macOS: six integer and eight vector argument registers, eight-byte stack
    // slots.
    //
    sysv_x86_64,

    //
    // x86_64 Windows: four argument positions, each an integer or a vector register, and 32
    // bytes of shadow space below the stack arguments.
    //
    win64,

    //
    // aarch64 Linux: eight integer and eight vector argument registers, eight-byte stack slots.
    //
    aapcs64,

    //
    // aarch64 macOS: as AAPCS64, but stack arguments are packed at their natural alignment.
    //
    apple_arm64,
};

//
// The convention native functions have on `os`, given as 0 for Linux, 1 for macOS and 2 for
// Windows, for the processor the runtime was built for.
//
pub fn default_abi(os: u64) Abi {
    assert(os <= 2);
    switch (builtin.cpu.arch) {
        .x86_64 => {
            if (os == 2) {
                return .win64;
            }
            return .sysv_x86_64;
        },
        .aarch64 => {
            if (os == 1) {
                return .apple_arm64;
            }
            return .aapcs64;
        },
        else => @compileError("node:ffi supports x86_64 and aarch64"),
    }
}

//
// Returns whether C's plain `char` is signed with `abi`: it is on every target but aarch64
// Linux, where it is unsigned, which decides what node:ffi's `char` type maps to.
//
pub fn char_is_signed(abi: Abi) bool {
    return abi != .aapcs64;
}

//
// The convention the assembly here is called with and calls the dispatcher with: System V on
// x86_64 and AAPCS64 on aarch64, whatever the host's C convention is, as coroutine.zig's
// switch_call is.
//
pub const runtime_call: std.builtin.CallingConvention = switch (builtin.cpu.arch) {
    .x86_64 => .{ .x86_64_sysv = .{} },
    else => .c,
};

//
// What the call assembly reads and writes. The field offsets are fixed, because the assembly
// names them: target 0, gp 8, fp 72, stack 136, stack_words 144, return_gp 152, return_fp 168
// and fp_count 184.
//
pub const CallFrame = extern struct {
    //
    // The function to call.
    //
    target: u64,

    //
    // The integer argument registers: rdi, rsi, rdx, rcx, r8 and r9 for System V, rcx, rdx, r8
    // and r9 for Windows, x0 to x7 on aarch64.
    //
    gp: [8]u64,

    //
    // The vector argument registers as 64-bit patterns: xmm0 to xmm7, or d0 to d7.
    //
    fp: [8]u64,

    //
    // The address of the stack argument words, copied to the stack in order below the call.
    //
    stack: u64,

    //
    // How many words the stack arguments take.
    //
    stack_words: u64,

    //
    // The integer return registers after the call: rax and rdx, or x0 and x1.
    //
    return_gp: [2]u64,

    //
    // The vector return registers after the call: xmm0 and xmm1, or d0 and d1.
    //
    return_fp: [2]u64,

    //
    // How many vector registers the arguments use, which System V passes in al for a variadic
    // callee.
    //
    fp_count: u64,
};

comptime {
    assert(@offsetOf(CallFrame, "target") == 0);
    assert(@offsetOf(CallFrame, "gp") == 8);
    assert(@offsetOf(CallFrame, "fp") == 72);
    assert(@offsetOf(CallFrame, "stack") == 136);
    assert(@offsetOf(CallFrame, "stack_words") == 144);
    assert(@offsetOf(CallFrame, "return_gp") == 152);
    assert(@offsetOf(CallFrame, "return_fp") == 168);
    assert(@offsetOf(CallFrame, "fp_count") == 184);
}

//
// Places a call's arguments, one at a time in order, as the convention passes them. The
// stack words come from a buffer the caller gives, which needs one word for every argument
// at most.
//
pub const CallBuilder = struct {
    abi: Abi,
    frame: CallFrame,
    stack: []u64,
    gp_used: u32,
    fp_used: u32,
    position: u32,
    stack_bytes: u64,

    //
    // Starts a call to `target` with `abi`, whose stack arguments go in `stack`.
    //
    pub fn init(abi: Abi, target: u64, stack: []u64) CallBuilder {
        assert(target != 0);
        @memset(stack, 0);
        var frame = std.mem.zeroes(CallFrame);
        frame.target = target;
        frame.stack = @intFromPtr(stack.ptr);
        return .{
            .abi = abi,
            .frame = frame,
            .stack = stack,
            .gp_used = 0,
            .fp_used = 0,
            .position = 0,
            .stack_bytes = 0,
        };
    }

    //
    // Places the next argument, of type `kind`, whose value is `raw`: an integer extended to
    // 64 bits, a float's bits in the low 32, or a double's bits.
    //
    pub fn push(builder: *CallBuilder, kind: Type, raw: u64) void {
        assert(kind != .void);
        const value = extend(kind, raw);
        switch (builder.abi) {
            .win64 => {
                if (builder.position < 4) {
                    if (is_floating(kind)) {
                        builder.frame.fp[builder.position] = value;
                    } else {
                        builder.frame.gp[builder.position] = value;
                    }
                } else {
                    builder.push_stack_word(value);
                }
            },
            .sysv_x86_64, .aapcs64, .apple_arm64 => {
                const gp_limit: u32 = if (builder.abi == .sysv_x86_64) 6 else 8;
                if (is_floating(kind)) {
                    if (builder.fp_used < 8) {
                        builder.frame.fp[builder.fp_used] = value;
                        builder.fp_used += 1;
                    } else {
                        builder.push_stack(kind, value);
                    }
                } else if (builder.gp_used < gp_limit) {
                    builder.frame.gp[builder.gp_used] = value;
                    builder.gp_used += 1;
                } else {
                    builder.push_stack(kind, value);
                }
            },
        }
        builder.position += 1;
    }

    //
    // Places a stack argument: packed at its natural alignment for Apple's convention, in an
    // eight-byte slot for the others.
    //
    fn push_stack(builder: *CallBuilder, kind: Type, value: u64) void {
        if (builder.abi != .apple_arm64) {
            builder.push_stack_word(value);
            return;
        }
        const size = type_size(kind);
        const offset = std.mem.alignForward(u64, builder.stack_bytes, size);
        assert(offset + size <= builder.stack.len * 8);
        const bytes = std.mem.sliceAsBytes(builder.stack);
        std.mem.writeInt(u64, bytes[offset..][0..8], value, .little);
        builder.stack_bytes = offset + size;
    }

    fn push_stack_word(builder: *CallBuilder, value: u64) void {
        const index = builder.stack_bytes / 8;
        assert(index < builder.stack.len);
        builder.stack[index] = value;
        builder.stack_bytes += 8;
    }

    //
    // Calls the function and returns its result as `kind`, in the form push takes: integers
    // extended from their own width, so whatever the callee left in the upper bits is dropped.
    //
    pub fn invoke(builder: *CallBuilder, kind: Type) u64 {
        builder.frame.stack_words = (builder.stack_bytes + 7) / 8;
        builder.frame.fp_count = builder.fp_used;
        if (builder.abi == .win64) {
            builder.frame.fp_count = 0;
        }
        invoke_frame(builder.abi, &builder.frame);
        return read_return(kind, builder.frame.return_gp[0], builder.frame.return_fp[0]);
    }
};

//
// Returns `raw` as `kind` holds it, extended to 64 bits: signed integers by their sign,
// unsigned ones and floats with zeros.
//
pub fn extend(kind: Type, raw: u64) u64 {
    return switch (kind) {
        .void => 0,
        .sint8 => @bitCast(@as(i64, @as(i8, @truncate(@as(i64, @bitCast(raw)))))),
        .uint8 => raw & 0xFF,
        .sint16 => @bitCast(@as(i64, @as(i16, @truncate(@as(i64, @bitCast(raw)))))),
        .uint16 => raw & 0xFFFF,
        .sint32 => @bitCast(@as(i64, @as(i32, @truncate(@as(i64, @bitCast(raw)))))),
        .uint32, .float => raw & 0xFFFF_FFFF,
        .sint64, .uint64, .double, .pointer => raw,
    };
}

//
// Reads a function's result of type `kind` from its integer and vector return registers.
//
pub fn read_return(kind: Type, gp: u64, fp: u64) u64 {
    if (is_floating(kind)) {
        return extend(kind, fp);
    }
    return extend(kind, gp);
}

//
// Runs the call assembly for `abi` on `frame`.
//
pub fn invoke_frame(abi: Abi, frame: *CallFrame) void {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            if (abi == .win64) {
                jsn_ffi_invoke_win64(frame);
            } else {
                assert(abi == .sysv_x86_64);
                jsn_ffi_invoke_sysv(frame);
            }
        },
        .aarch64 => {
            assert(abi == .aapcs64 or abi == .apple_arm64);
            jsn_ffi_invoke_aarch64(frame);
        },
        else => unreachable,
    }
}

//
// How many callback pointers the pool holds: node:ffi's registerCallback fails once every
// thunk is in use, as libffi's ffi_closure_alloc does when it cannot allocate one.
//
pub const thunk_count: u32 = 1024;

//
// The bytes between two thunks.
//
pub const thunk_stride: u64 = switch (builtin.cpu.arch) {
    .x86_64 => 16,
    .aarch64 => 8,
    else => 16,
};

//
// Returns the address of thunk `slot`, the callback pointer native code calls.
//
pub fn thunk_address(slot: u32) u64 {
    assert(slot < thunk_count);
    return @intFromPtr(&jsn_ffi_thunks) + @as(u64, slot) * thunk_stride;
}

//
// Returns the slot of a callback pointer, or null when it is not one of the thunks.
//
pub fn thunk_slot(address: u64) ?u32 {
    const base = @intFromPtr(&jsn_ffi_thunks);
    if (address < base) {
        return null;
    }
    const distance = address - base;
    if (distance % thunk_stride != 0 or distance / thunk_stride >= thunk_count) {
        return null;
    }
    return @intCast(distance / thunk_stride);
}

//
// Whether the thunks were called with the Microsoft x64 convention: set on Windows before any
// callback pointer is handed out, and read by jsn_ffi_callback_entry on x86_64.
//
pub var callback_windows: u8 = 0;

//
// Sets the convention native code calls the thunks with.
//
pub fn set_callback_abi(abi: Abi) void {
    callback_windows = if (abi == .win64) 1 else 0;
    callback_abi = abi;
}

//
// The convention native code calls the thunks with, for reading their arguments.
//
pub var callback_abi: Abi = switch (builtin.cpu.arch) {
    .x86_64 => .sysv_x86_64,
    .aarch64 => .aapcs64,
    else => .sysv_x86_64,
};

//
// Reads a callback's arguments one at a time in order, as the convention placed them in the
// registers jsn_ffi_callback_entry saved and on the caller's stack.
//
pub const CallbackArguments = struct {
    abi: Abi,
    gp: [*]const u64,
    fp: [*]const u64,
    stack: [*]const u8,
    gp_used: u32,
    fp_used: u32,
    position: u32,
    stack_bytes: u64,

    //
    // Returns the next argument, of type `kind`, in the form CallBuilder.push takes.
    //
    pub fn next(arguments: *CallbackArguments, kind: Type) u64 {
        assert(kind != .void);
        var raw: u64 = 0;
        switch (arguments.abi) {
            .win64 => {
                if (arguments.position < 4) {
                    if (is_floating(kind)) {
                        raw = arguments.fp[arguments.position];
                    } else {
                        raw = arguments.gp[arguments.position];
                    }
                } else {
                    raw = arguments.stack_word();
                }
            },
            .sysv_x86_64, .aapcs64, .apple_arm64 => {
                const gp_limit: u32 = if (arguments.abi == .sysv_x86_64) 6 else 8;
                if (is_floating(kind)) {
                    if (arguments.fp_used < 8) {
                        raw = arguments.fp[arguments.fp_used];
                        arguments.fp_used += 1;
                    } else {
                        raw = arguments.stack_value(kind);
                    }
                } else if (arguments.gp_used < gp_limit) {
                    raw = arguments.gp[arguments.gp_used];
                    arguments.gp_used += 1;
                } else {
                    raw = arguments.stack_value(kind);
                }
            },
        }
        arguments.position += 1;
        return extend(kind, raw);
    }

    fn stack_value(arguments: *CallbackArguments, kind: Type) u64 {
        if (arguments.abi != .apple_arm64) {
            return arguments.stack_word();
        }
        const size = type_size(kind);
        const offset = std.mem.alignForward(u64, arguments.stack_bytes, size);
        arguments.stack_bytes = offset + size;
        var bytes = [_]u8{0} ** 8;
        @memcpy(bytes[0..size], arguments.stack[offset..][0..size]);
        return std.mem.readInt(u64, &bytes, .little);
    }

    fn stack_word(arguments: *CallbackArguments) u64 {
        const offset = arguments.stack_bytes;
        arguments.stack_bytes += 8;
        return std.mem.readInt(u64, arguments.stack[offset..][0..8], .little);
    }
};

//
// The return registers jsn_ffi_callback_entry loads when the dispatcher returns: the two
// integer ones, then the two vector ones.
//
pub const CallbackReturn = [4]u64;

//
// Puts a callback's result of type `kind`, in the form CallBuilder.push takes, in the return
// registers, extended to the whole register as libffi's ffi_arg is.
//
pub fn set_callback_return(result: *CallbackReturn, kind: Type, raw: u64) void {
    result.* = .{ 0, 0, 0, 0 };
    if (kind == .void) {
        return;
    }
    if (is_floating(kind)) {
        result[2] = extend(kind, raw);
    } else {
        result[0] = extend(kind, raw);
    }
}

//
// What a callback slot runs: the slot, its arguments to read and its return registers to
// fill. The default leaves the result zero.
//
pub const CallbackHandler = *const fn (
    slot: u32,
    arguments: *CallbackArguments,
    result: *CallbackReturn,
) void;

//
// The handler every slot's calls go to, set by node:ffi.
//
pub var callback_handler: ?CallbackHandler = null;

//
// Called by jsn_ffi_callback_entry with the slot of the thunk native code called, the saved
// integer and vector argument registers, the address of the caller's first stack argument and
// the return registers to fill.
//
fn callback_dispatch(
    slot: u32,
    gp: [*]const u64,
    fp: [*]const u64,
    stack: [*]const u8,
    result: *CallbackReturn,
) callconv(runtime_call) void {
    result.* = .{ 0, 0, 0, 0 };
    var arguments: CallbackArguments = .{
        .abi = callback_abi,
        .gp = gp,
        .fp = fp,
        .stack = stack,
        .gp_used = 0,
        .fp_used = 0,
        .position = 0,
        .stack_bytes = 0,
    };
    if (callback_handler) |handler| {
        handler(slot, &arguments, result);
    }
}

comptime {
    @export(&callback_dispatch, .{
        .name = "jsn_ffi_callback_dispatch",
        .visibility = .hidden,
    });
    @export(&callback_windows, .{
        .name = "jsn_ffi_windows",
        .visibility = .hidden,
    });
}

extern fn jsn_ffi_invoke_sysv(frame: *CallFrame) callconv(runtime_call) void;
extern fn jsn_ffi_invoke_win64(frame: *CallFrame) callconv(runtime_call) void;
extern fn jsn_ffi_invoke_aarch64(frame: *CallFrame) callconv(runtime_call) void;
extern fn jsn_ffi_thunks() callconv(runtime_call) void;

//
// The assembler directives differ by object format, so each routine's opening and closing
// lines come from these. ELF (Linux) marks a routine hidden, gives it a type and a size;
// Mach-O (macOS) puts an underscore before every C symbol and marks it private_extern, with no
// type or size; COFF (Windows) has no hidden visibility or size, and gives a routine its type
// with a .def block.
//
const object_format = builtin.object_format;

fn symbol(comptime name: []const u8) []const u8 {
    return switch (object_format) {
        .macho => "_" ++ name,
        else => name,
    };
}

fn begin(comptime name: []const u8) []const u8 {
    const label = symbol(name);
    return switch (object_format) {
        .macho => ".globl " ++ label ++ "\n.private_extern " ++ label ++ "\n" ++ label ++ ":\n",
        .coff => ".globl " ++ label ++ "\n.def " ++ label ++ "\n.scl 2\n.type 32\n.endef\n" ++ label ++ ":\n",
        else => ".globl " ++ label ++ "\n.hidden " ++ label ++ "\n.type " ++ label ++ ",@function\n" ++ label ++ ":\n",
    };
}

fn end(comptime name: []const u8) []const u8 {
    return switch (object_format) {
        .macho, .coff => "",
        else => ".size " ++ name ++ ", .-" ++ name ++ "\n",
    };
}

//
// The x86_64 assembly: the two call routines, the callback entry with its System V and
// Microsoft x64 halves, and the thunks, each a `mov` of its slot into r11 and a jump, padded
// to 16 bytes.
//
const x86_64_assembly =
    \\.text
    \\.p2align 4
    \\
++ begin("jsn_ffi_invoke_sysv") ++
    \\  pushq %rbp
    \\  movq %rsp, %rbp
    \\  pushq %rbx
    \\  pushq %r12
    \\  movq %rdi, %rbx
    \\  movq 144(%rbx), %rcx
    \\  leaq (,%rcx,8), %rax
    \\  subq %rax, %rsp
    \\  andq $-16, %rsp
    \\  movq 136(%rbx), %rsi
    \\  movq %rsp, %rdi
    \\  cld
    \\  rep movsq
    \\  movq 72(%rbx), %xmm0
    \\  movq 80(%rbx), %xmm1
    \\  movq 88(%rbx), %xmm2
    \\  movq 96(%rbx), %xmm3
    \\  movq 104(%rbx), %xmm4
    \\  movq 112(%rbx), %xmm5
    \\  movq 120(%rbx), %xmm6
    \\  movq 128(%rbx), %xmm7
    \\  movq 8(%rbx), %rdi
    \\  movq 16(%rbx), %rsi
    \\  movq 24(%rbx), %rdx
    \\  movq 32(%rbx), %rcx
    \\  movq 40(%rbx), %r8
    \\  movq 48(%rbx), %r9
    \\  movq 184(%rbx), %rax
    \\  movq 0(%rbx), %r11
    \\  callq *%r11
    \\  movq %rax, 152(%rbx)
    \\  movq %rdx, 160(%rbx)
    \\  movq %xmm0, 168(%rbx)
    \\  movq %xmm1, 176(%rbx)
    \\  leaq -16(%rbp), %rsp
    \\  popq %r12
    \\  popq %rbx
    \\  popq %rbp
    \\  retq
    \\
++ end("jsn_ffi_invoke_sysv") ++
    \\
    \\.p2align 4
    \\
++ begin("jsn_ffi_invoke_win64") ++
    \\  pushq %rbp
    \\  movq %rsp, %rbp
    \\  pushq %rbx
    \\  pushq %r12
    \\  movq %rdi, %rbx
    \\  movq 144(%rbx), %rcx
    \\  leaq 32(,%rcx,8), %rax
    \\  subq %rax, %rsp
    \\  andq $-16, %rsp
    \\  movq 136(%rbx), %rsi
    \\  leaq 32(%rsp), %rdi
    \\  cld
    \\  rep movsq
    \\  movq 72(%rbx), %xmm0
    \\  movq 80(%rbx), %xmm1
    \\  movq 88(%rbx), %xmm2
    \\  movq 96(%rbx), %xmm3
    \\  movq 8(%rbx), %rcx
    \\  movq 16(%rbx), %rdx
    \\  movq 24(%rbx), %r8
    \\  movq 32(%rbx), %r9
    \\  movq 0(%rbx), %r11
    \\  callq *%r11
    \\  movq %rax, 152(%rbx)
    \\  movq %rdx, 160(%rbx)
    \\  movq %xmm0, 168(%rbx)
    \\  movq %xmm1, 176(%rbx)
    \\  leaq -16(%rbp), %rsp
    \\  popq %r12
    \\  popq %rbx
    \\  popq %rbp
    \\  retq
    \\
++ end("jsn_ffi_invoke_win64") ++
    \\
    \\.p2align 4
    \\
++ begin("jsn_ffi_callback_entry") ++
    \\
++ "  cmpb $0, " ++ symbol("jsn_ffi_windows") ++ "(%rip)\n" ++
    \\  jne 1f
    \\  pushq %rbp
    \\  movq %rsp, %rbp
    \\  subq $144, %rsp
    \\  movq %rdi, 0(%rsp)
    \\  movq %rsi, 8(%rsp)
    \\  movq %rdx, 16(%rsp)
    \\  movq %rcx, 24(%rsp)
    \\  movq %r8, 32(%rsp)
    \\  movq %r9, 40(%rsp)
    \\  movq %xmm0, 48(%rsp)
    \\  movq %xmm1, 56(%rsp)
    \\  movq %xmm2, 64(%rsp)
    \\  movq %xmm3, 72(%rsp)
    \\  movq %xmm4, 80(%rsp)
    \\  movq %xmm5, 88(%rsp)
    \\  movq %xmm6, 96(%rsp)
    \\  movq %xmm7, 104(%rsp)
    \\  movl %r11d, %edi
    \\  movq %rsp, %rsi
    \\  leaq 48(%rsp), %rdx
    \\  leaq 16(%rbp), %rcx
    \\  leaq 112(%rsp), %r8
    \\
++ "  callq " ++ symbol("jsn_ffi_callback_dispatch") ++ "\n" ++
    \\  movq 112(%rsp), %rax
    \\  movq 120(%rsp), %rdx
    \\  movq 128(%rsp), %xmm0
    \\  movq 136(%rsp), %xmm1
    \\  movq %rbp, %rsp
    \\  popq %rbp
    \\  retq
    \\1:
    \\  pushq %rbp
    \\  movq %rsp, %rbp
    \\  pushq %rsi
    \\  pushq %rdi
    \\  subq $256, %rsp
    \\  movq %rcx, 0(%rsp)
    \\  movq %rdx, 8(%rsp)
    \\  movq %r8, 16(%rsp)
    \\  movq %r9, 24(%rsp)
    \\  movq %xmm0, 32(%rsp)
    \\  movq %xmm1, 40(%rsp)
    \\  movq %xmm2, 48(%rsp)
    \\  movq %xmm3, 56(%rsp)
    \\  movdqu %xmm6, 96(%rsp)
    \\  movdqu %xmm7, 112(%rsp)
    \\  movdqu %xmm8, 128(%rsp)
    \\  movdqu %xmm9, 144(%rsp)
    \\  movdqu %xmm10, 160(%rsp)
    \\  movdqu %xmm11, 176(%rsp)
    \\  movdqu %xmm12, 192(%rsp)
    \\  movdqu %xmm13, 208(%rsp)
    \\  movdqu %xmm14, 224(%rsp)
    \\  movdqu %xmm15, 240(%rsp)
    \\  movl %r11d, %edi
    \\  movq %rsp, %rsi
    \\  leaq 32(%rsp), %rdx
    \\  leaq 48(%rbp), %rcx
    \\  leaq 64(%rsp), %r8
    \\
++ "  callq " ++ symbol("jsn_ffi_callback_dispatch") ++ "\n" ++
    \\  movdqu 96(%rsp), %xmm6
    \\  movdqu 112(%rsp), %xmm7
    \\  movdqu 128(%rsp), %xmm8
    \\  movdqu 144(%rsp), %xmm9
    \\  movdqu 160(%rsp), %xmm10
    \\  movdqu 176(%rsp), %xmm11
    \\  movdqu 192(%rsp), %xmm12
    \\  movdqu 208(%rsp), %xmm13
    \\  movdqu 224(%rsp), %xmm14
    \\  movdqu 240(%rsp), %xmm15
    \\  movq 64(%rsp), %rax
    \\  movq 80(%rsp), %xmm0
    \\  leaq -16(%rbp), %rsp
    \\  popq %rdi
    \\  popq %rsi
    \\  popq %rbp
    \\  retq
    \\
++ end("jsn_ffi_callback_entry") ++
    \\
    \\.p2align 4
    \\
++ begin("jsn_ffi_thunks");

//
// The aarch64 assembly: the call routine, the callback entry and the thunks, each a `movz` of
// its slot into w16 and a branch, eight bytes.
//
const aarch64_assembly =
    \\.text
    \\.p2align 4
    \\
++ begin("jsn_ffi_invoke_aarch64") ++
    \\  stp x29, x30, [sp, #-32]!
    \\  mov x29, sp
    \\  str x19, [sp, #16]
    \\  mov x19, x0
    \\  ldr x9, [x19, #144]
    \\  lsl x10, x9, #3
    \\  add x10, x10, #15
    \\  and x10, x10, #-16
    \\  mov x11, sp
    \\  sub x11, x11, x10
    \\  mov sp, x11
    \\  ldr x11, [x19, #136]
    \\  mov x12, sp
    \\  cbz x9, 2f
    \\1:
    \\  ldr x13, [x11], #8
    \\  str x13, [x12], #8
    \\  subs x9, x9, #1
    \\  b.ne 1b
    \\2:
    \\  ldp d0, d1, [x19, #72]
    \\  ldp d2, d3, [x19, #88]
    \\  ldp d4, d5, [x19, #104]
    \\  ldp d6, d7, [x19, #120]
    \\  ldp x0, x1, [x19, #8]
    \\  ldp x2, x3, [x19, #24]
    \\  ldp x4, x5, [x19, #40]
    \\  ldp x6, x7, [x19, #56]
    \\  ldr x16, [x19, #0]
    \\  blr x16
    \\  stp x0, x1, [x19, #152]
    \\  stp d0, d1, [x19, #168]
    \\  mov sp, x29
    \\  ldr x19, [sp, #16]
    \\  ldp x29, x30, [sp], #32
    \\  ret
    \\
++ end("jsn_ffi_invoke_aarch64") ++
    \\
    \\.p2align 4
    \\
++ begin("jsn_ffi_callback_entry") ++
    \\  stp x29, x30, [sp, #-176]!
    \\  mov x29, sp
    \\  stp x0, x1, [sp, #16]
    \\  stp x2, x3, [sp, #32]
    \\  stp x4, x5, [sp, #48]
    \\  stp x6, x7, [sp, #64]
    \\  stp d0, d1, [sp, #80]
    \\  stp d2, d3, [sp, #96]
    \\  stp d4, d5, [sp, #112]
    \\  stp d6, d7, [sp, #128]
    \\  mov w0, w16
    \\  add x1, sp, #16
    \\  add x2, sp, #80
    \\  add x3, sp, #176
    \\  add x4, sp, #144
    \\
++ "  bl " ++ symbol("jsn_ffi_callback_dispatch") ++ "\n" ++
    \\  ldp x0, x1, [sp, #144]
    \\  ldp d0, d1, [sp, #160]
    \\  ldp x29, x30, [sp], #176
    \\  ret
    \\
++ end("jsn_ffi_callback_entry") ++
    \\
    \\.p2align 4
    \\
++ begin("jsn_ffi_thunks");

//
// The thunks, generated when the runtime is compiled: thunk N is assembled at the start of
// the pool plus N strides.
//
const thunk_assembly = blk: {
    @setEvalBranchQuota(thunk_count * 1000);
    var text: []const u8 = "";
    for (0..thunk_count) |slot| {
        const number = decimal(slot);
        switch (builtin.cpu.arch) {
            .x86_64 => {
                text = text ++ "  movl $" ++ number ++ ", %r11d\n  jmp " ++ symbol("jsn_ffi_callback_entry") ++ "\n  .p2align 4\n";
            },
            .aarch64 => {
                text = text ++ "  movz w16, #" ++ number ++ "\n  b " ++ symbol("jsn_ffi_callback_entry") ++ "\n";
            },
            else => {},
        }
    }
    break :blk text ++ end("jsn_ffi_thunks");
};

//
// Writes a slot number in decimal at compile time, more cheaply than std.fmt for the 1024
// thunks.
//
fn decimal(comptime value: usize) []const u8 {
    comptime {
        if (value < 10) {
            return &[_]u8{'0' + value};
        }
        return decimal(value / 10) ++ &[_]u8{'0' + value % 10};
    }
}

comptime {
    switch (builtin.cpu.arch) {
        .x86_64 => asm (x86_64_assembly ++ thunk_assembly),
        .aarch64 => asm (aarch64_assembly ++ thunk_assembly),
        else => {},
    }
}

test {
    _ = @import("ffi-abi.test.zig");
}

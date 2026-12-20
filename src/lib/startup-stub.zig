//
// Encodes the startup code at an executable's entry point: a few instructions that align the
// stack, put the operating system, the imports table, the runtime image's address, the
// ProgramInfo record and the program's arguments and environment in the argument registers and
// call jsn_runtime_start, which never returns. The addresses are left as fixups for the linker,
// which knows where everything goes.
//
// Linux starts the entry with the stack aligned and no return address, the argument count at
// the top of the stack, then the argument pointers, a zero pointer, the environment pointers
// and a zero pointer; the stub passes that first stack address as the fifth argument and zero
// as the sixth, and the runtime derives the two pointer tables from it. macOS's dyld calls the
// entry like a C main function, with the argument count, the argument table and the environment
// table in the first three registers; the stub moves the two tables to the fifth and sixth
// argument registers before it overwrites the first registers. Windows passes zero for both,
// and the runtime reads the command line and the environment through its imports there. The
// stub aligns the stack itself and calls the runtime with the C convention of the runtime image
// (System V on x86_64, AAPCS64 on aarch64). On Windows each DLL's import address table ends
// with a zero entry, so the stub first copies the tables one after another into the contiguous
// table the runtime reads.
//

const std = @import("std");
const aarch64_encoder = @import("aarch64-encoder.zig");
const machine_code = @import("machine-code.zig");
const os_imports = @import("os-imports.zig");
const target_module = @import("target.zig");
const x86_64_encoder = @import("x86-64-encoder.zig");

const assert = std.debug.assert;
const RelocationKind = machine_code.RelocationKind;
const Target = target_module.Target;

//
// The most bytes a stub takes: the Windows stub copies each library's
// import table, fifteen bytes a library, and eleven libraries with the
// rest of the stub come to 215 bytes, so the room is 256.
//
pub const stub_size_max: u32 = 256;

//
// The most fixups a stub has: the Windows stub has one a library for
// the eleven libraries and five more, so the room is twenty-four.
//
pub const fixup_max: u32 = 24;

//
// What a fixup in the stub points at.
//
pub const StubTarget = union(enum) {
    //
    // The runtime image's jsn_runtime_start.
    //
    runtime_start,

    //
    // The first byte of the runtime image.
    //
    runtime_base,

    //
    // The ProgramInfo record.
    //
    program_info,

    //
    // The imports table the runtime reads: the __got on macOS, the copied table on Windows, and
    // the table the dynamic loader filled in a dynamically linked Linux executable.
    //
    imports_table,

    //
    // The import address table of the Windows library at this index of
    // os_imports.windows_libraries.
    //
    import_library: u32,
};

//
// One place in the stub the linker patches.
//
pub const StubFixup = struct {
    //
    // The byte offset of the field or instruction in the stub.
    //
    offset: u32,

    //
    // How to patch it.
    //
    kind: RelocationKind,

    //
    // What it points at.
    //
    target: StubTarget,
};

//
// The stub's code and fixups.
//
pub const Stub = struct {
    //
    // The code, of which the first `length` bytes are the stub.
    //
    code: [stub_size_max]u8 = undefined,

    //
    // The stub's size.
    //
    length: u32 = 0,

    //
    // The fixups, of which the first `fixup_count` are the stub's.
    //
    fixups: [fixup_max]StubFixup = undefined,

    //
    // How many fixups the stub has.
    //
    fixup_count: u32 = 0,
};

//
// Returns the startup stub for `target`.
//
pub fn encode_stub(target: Target) Stub {
    return encode_stub_dynamic(target, false);
}

//
// Returns the startup stub for `target`, which on Linux passes the imports table the dynamic
// loader filled when `dynamic_imports` is set, for an executable that loads native libraries,
// and no table otherwise.
//
pub fn encode_stub_dynamic(target: Target, dynamic_imports: bool) Stub {
    var stub: Stub = .{};
    const operating_system = target_module.target_operating_system(target);
    const os_number: u32 = @intFromEnum(operating_system);
    assert(!dynamic_imports or operating_system == .linux);
    switch (target_module.target_processor(target)) {
        .x86_64 => {
            __encode_stub_x86_64(&stub, operating_system, os_number, dynamic_imports);
        },
        .aarch64 => {
            __encode_stub_aarch64(&stub, operating_system, os_number, dynamic_imports);
        },
    }
    assert(stub.length > 0);
    assert(stub.fixup_count >= 3);
    return stub;
}

//
// Encodes the x86_64 stub into `stub`.
//
pub fn __encode_stub_x86_64(
    stub: *Stub,
    operating_system: target_module.OperatingSystem,
    os_number: u32,
    dynamic_imports: bool,
) void {
    assert(stub.length == 0);

    const encoder = x86_64_encoder;
    if (operating_system == .linux) {
        //
        // `mov r8, rsp` keeps the initial stack address, where the argument count and the
        // argument and environment tables lie, as the fifth argument, before the alignment
        // below moves the stack pointer. `xor ebp, ebp` marks the outermost frame for
        // debuggers, as the ELF ABI asks.
        //
        __encode_stub_append(stub, &encoder.encode_mov_register64_register64(.r8, .rsp));
        __encode_stub_append(stub, &.{ 0x31, 0xED });
    }
    __encode_stub_append(stub, &encoder.encode_and_rsp_immediate8(-16));
    if (operating_system == .macos) {
        //
        // dyld calls the entry with the argument count in rdi, the argument table in rsi and
        // the environment table in rdx. `mov r8, rsi` and `mov r9, rdx` move the tables to
        // the fifth and sixth argument registers before the instructions below overwrite rdi,
        // rsi and rdx.
        //
        __encode_stub_append(stub, &encoder.encode_mov_register64_register64(.r8, .rsi));
        __encode_stub_append(stub, &encoder.encode_mov_register64_register64(.r9, .rdx));
    }
    if (operating_system == .windows) {
        __encode_stub_lea(stub, .rdi, .imports_table);
        for (os_imports.windows_libraries, 0..) |library, index| {
            __encode_stub_lea(stub, .rsi, .{ .import_library = @intCast(index) });
            __encode_stub_append(stub, &encoder.encode_mov_register32_immediate32(
                .rcx,
                library.count,
            ));
            //
            // `rep movsq` copies rcx quadwords from [rsi] to [rdi] and leaves rdi after them.
            //
            __encode_stub_append(stub, &.{ 0xF3, 0x48, 0xA5 });
        }
    }
    __encode_stub_append(stub, &encoder.encode_mov_register32_immediate32(.rdi, os_number));
    if (operating_system == .linux and !dynamic_imports) {
        __encode_stub_append(stub, &.{ 0x31, 0xF6 });
    } else {
        __encode_stub_lea(stub, .rsi, .imports_table);
    }
    __encode_stub_lea(stub, .rdx, .runtime_base);
    __encode_stub_lea(stub, .rcx, .program_info);
    if (operating_system == .linux) {
        //
        // `xor r9d, r9d` passes zero as the sixth argument: the environment table's address
        // follows from the initial stack address in r8.
        //
        __encode_stub_append(stub, &.{ 0x45, 0x31, 0xC9 });
    }
    if (operating_system == .windows) {
        //
        // `xor r8d, r8d` and `xor r9d, r9d` pass zero as the fifth and sixth arguments: the
        // runtime reads the command line and the environment through its imports on Windows.
        //
        __encode_stub_append(stub, &.{ 0x45, 0x31, 0xC0 });
        __encode_stub_append(stub, &.{ 0x45, 0x31, 0xC9 });
    }
    __encode_stub_fixup(stub, stub.length + 1, .x86_64_pc_relative_32, .runtime_start);
    __encode_stub_append(stub, &encoder.encode_call_relative32(0));
    //
    // `ud2` stops the program if jsn_runtime_start ever returns.
    //
    __encode_stub_append(stub, &.{ 0x0F, 0x0B });
    assert(stub.length <= stub_size_max);
}

//
// Appends `lea register, [rip + target]` to the x86_64 stub with its fixup.
//
pub fn __encode_stub_lea(stub: *Stub, register: x86_64_encoder.Register, target: StubTarget) void {
    assert(stub.length + 7 <= stub_size_max);

    __encode_stub_fixup(stub, stub.length + 3, .x86_64_pc_relative_32, target);
    __encode_stub_append(stub, &x86_64_encoder.encode_lea_register64_rip_relative32(register, 0));
}

//
// Encodes the aarch64 stub into `stub`.
//
pub fn __encode_stub_aarch64(
    stub: *Stub,
    operating_system: target_module.OperatingSystem,
    os_number: u32,
    dynamic_imports: bool,
) void {
    assert(stub.length == 0);
    assert(operating_system != .windows);

    const encoder = aarch64_encoder;
    if (operating_system == .linux) {
        //
        // A zero frame pointer and link register mark the outermost frame for debuggers.
        // `add x4, sp, #0` keeps the initial stack address, where the argument count and the
        // argument and environment tables lie, as the fifth argument, and `movz x5, #0`
        // passes zero as the sixth, because the environment table's address follows from the
        // stack address.
        //
        __encode_stub_append(stub, &encoder.encode_movz(.x29, 0, 0));
        __encode_stub_append(stub, &encoder.encode_movz(.x30, 0, 0));
        __encode_stub_append(stub, &encoder.encode_add_immediate(.x4, .sp, 0));
        __encode_stub_append(stub, &encoder.encode_movz(.x5, 0, 0));
    }
    if (operating_system == .macos) {
        //
        // dyld calls the entry with the argument count in x0, the argument table in x1 and
        // the environment table in x2. `mov x4, x1` and `mov x5, x2` move the tables to the
        // fifth and sixth argument registers before the instructions below overwrite x0, x1
        // and x2.
        //
        __encode_stub_append(stub, &encoder.encode_mov_register(.x4, .x1));
        __encode_stub_append(stub, &encoder.encode_mov_register(.x5, .x2));
    }
    __encode_stub_append(stub, &encoder.encode_movz(.x0, @intCast(os_number), 0));
    if (operating_system == .linux and !dynamic_imports) {
        __encode_stub_append(stub, &encoder.encode_movz(.x1, 0, 0));
    } else {
        __encode_stub_address(stub, .x1, .imports_table);
    }
    __encode_stub_address(stub, .x2, .runtime_base);
    __encode_stub_address(stub, .x3, .program_info);
    __encode_stub_fixup(stub, stub.length, .aarch64_branch_26, .runtime_start);
    __encode_stub_append(stub, &encoder.encode_branch_link(0));
    //
    // `brk #0` stops the program if jsn_runtime_start ever returns.
    //
    __encode_stub_append(stub, &.{ 0x00, 0x00, 0x20, 0xD4 });
    assert(stub.length % 4 == 0);
}

//
// Appends `adrp register, target; add register, register, :lo12:target` to the aarch64 stub with
// their fixups.
//
pub fn __encode_stub_address(
    stub: *Stub,
    register: aarch64_encoder.Register,
    target: StubTarget,
) void {
    assert(stub.length % 4 == 0);

    __encode_stub_fixup(stub, stub.length, .aarch64_page_21, target);
    __encode_stub_append(stub, &aarch64_encoder.encode_adrp(register, 0));
    __encode_stub_fixup(stub, stub.length, .aarch64_page_offset_12, target);
    __encode_stub_append(stub, &aarch64_encoder.encode_add_immediate(register, register, 0));
}

//
// Appends `bytes` to the stub's code.
//
pub fn __encode_stub_append(stub: *Stub, bytes: []const u8) void {
    assert(bytes.len > 0);
    assert(stub.length + bytes.len <= stub_size_max);

    @memcpy(stub.code[stub.length..][0..bytes.len], bytes);
    stub.length += @intCast(bytes.len);
}

//
// Adds a fixup to the stub.
//
pub fn __encode_stub_fixup(
    stub: *Stub,
    offset: u32,
    kind: RelocationKind,
    target: StubTarget,
) void {
    assert(stub.fixup_count < fixup_max);
    assert(offset < stub_size_max);

    stub.fixups[stub.fixup_count] = .{
        .offset = offset,
        .kind = kind,
        .target = target,
    };
    stub.fixup_count += 1;
}

test {
    _ = @import("startup-stub.test.zig");
}

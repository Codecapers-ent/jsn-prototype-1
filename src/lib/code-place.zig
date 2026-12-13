//
// Describes what the machine code writers for each processor need to know about the executable
// they write into: where the code is in memory, where the library functions it calls are, and the
// size of each piece of code they write. The code generator works these out for the target and
// passes them to x86-64-code.zig or aarch64-code.zig, which share these types.
//

const std = @import("std");
const target = @import("target.zig");

const assert = std.debug.assert;
const OperatingSystem = target.OperatingSystem;

//
// Where the code is in memory and where to find the library functions it calls, so a code writer
// can work out the distance from any instruction to a string, a function or an import.
//
pub const CodePlace = struct {
    //
    // The operating system the executable runs on, which decides how the code writes and exits.
    //
    operating_system: OperatingSystem,

    //
    // The address that file offset 0 maps to, so the byte at file offset n is at base_address + n.
    // Every format maps its code and strings at one fixed distance from the file.
    //
    base_address: u64,

    //
    // The address of the entry that holds the address of the library function that ends the
    // process: exit in the Mach-O __got, ExitProcess in the PE import address table. Zero on
    // Linux, where the code makes the system call itself.
    //
    exit_address: u64,

    //
    // The address of the entry that holds the address of the library function that writes: write
    // in the Mach-O __got, WriteFile in the PE import address table. Zero on Linux.
    //
    write_address: u64,

    //
    // The address of the import address table entry for GetStdHandle. Zero but on Windows, the one
    // system that needs a handle for standard output.
    //
    get_std_handle_address: u64,
};

//
// Where a write block writes from, how much and where it jumps when the write fails. All three are
// numbers, so they are named to keep them apart at the call site.
//
pub const WriteSequence = struct {
    //
    // The address of the first byte to write.
    //
    string_address: u64,

    //
    // How many bytes to write.
    //
    byte_count: u32,

    //
    // The address of the code to run when the write fails or writes fewer bytes.
    //
    failure_address: u64,
};

//
// The size in bytes of each piece of code a code writer writes for one operating system. Every
// piece has a fixed size, so the code generator can work out every address before it writes any
// code.
//
pub const CodeSizes = struct {
    //
    // The code that ends the process with an exit code.
    //
    exit: u32,

    //
    // The entry code before the success code: the call to the entry function, and on Windows the
    // GetStdHandle call before it.
    //
    entry: u32,

    //
    // A write block, for one console.log statement.
    //
    write: u32,

    //
    // A call, for one function call statement.
    //
    call: u32,

    //
    // The code at the start of every function block.
    //
    function_start: u32,

    //
    // The code at the end of every function block, which returns to the caller.
    //
    function_return: u32,
};

//
// Returns true when `place` names the imports its operating system needs and no others, so each
// code writer can assert it was given a place that fits.
//
pub fn code_place_is_valid(place: *const CodePlace) bool {
    assert(place.base_address > 0);
    assert(place.base_address % 4 == 0);

    switch (place.operating_system) {
        .linux => {
            return place.exit_address == 0 and place.write_address == 0 and
                place.get_std_handle_address == 0;
        },
        .macos => {
            return place.exit_address > 0 and place.write_address > 0 and
                place.get_std_handle_address == 0;
        },
        .windows => {
            return place.exit_address > 0 and place.write_address > 0 and
                place.get_std_handle_address > 0;
        },
    }
}

test {
    _ = @import("code-place.test.zig");
}

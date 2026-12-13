//
// Executable memory for code that eval and the Function constructors compile at run time. Code
// is written into readable and writable pages, then the pages are switched to readable and
// executable, so no page is ever writable and executable at once (W^X). Linux: mmap, then
// mprotect to PROT_READ | PROT_EXEC. macOS (MAP_JIT, pthread_jit_write_protect_np,
// sys_icache_invalidate) and Windows (VirtualAlloc, VirtualProtect, FlushInstructionCache) need
// imports the startup stub does not pass yet; there finish_code reports failure.
//

const std = @import("std");
const builtin = @import("builtin");
const platform_module = @import("platform.zig");
const platform_linux = @import("platform-linux.zig");

const assert = std.debug.assert;
const Platform = platform_module.Platform;

//
// The mprotect protection bits PROT_READ | PROT_EXEC.
//
pub const protection_read_execute: u64 = 5;

//
// A mapping that holds compiled code: writable until finish_code, executable after it.
//
pub const CodeMapping = struct {
    //
    // The first byte of the mapping.
    //
    memory: [*]u8,

    //
    // The mapping's length, a multiple of platform.mapping_granularity.
    //
    length: u64,

    //
    // Whether finish_code made the mapping executable (and read-only).
    //
    executable: bool,
};

//
// Rounds `length` up to whole mappings.
//
pub fn mapping_length_of(length: u64) u64 {
    assert(length > 0);
    const granularity = platform_module.mapping_granularity;
    return (length + granularity - 1) / granularity * granularity;
}

//
// Maps writable memory for at least `length` bytes of code. Returns null when the system has
// no memory left.
//
pub fn map_code(platform: *const Platform, length: u64) ?CodeMapping {
    const mapping_length = mapping_length_of(length);
    const memory = platform_module.map_pages(platform, mapping_length) orelse return null;
    return .{ .memory = memory, .length = mapping_length, .executable = false };
}

//
// Makes the written code executable and the mapping read-only. Returns whether the system did
// it; code in a mapping that was not finished must not run.
//
pub fn finish_code(platform: *const Platform, mapping: *CodeMapping) bool {
    assert(!mapping.executable);
    switch (platform.os) {
        .linux => {
            const result = platform_linux.system_call(
                platform_linux.numbers.mprotect,
                @intFromPtr(mapping.memory),
                mapping.length,
                protection_read_execute,
                0,
                0,
                0,
            );
            if (platform_linux.is_error(result)) {
                return false;
            }
            // x86_64 keeps instruction fetch coherent with stores; aarch64 needs the
            // instruction cache cleaned for the range, which a later change adds.
            if (builtin.cpu.arch != .x86_64) {
                return false;
            }
            mapping.executable = true;
            return true;
        },
        .macos, .windows => {
            return false;
        },
    }
}

//
// Gives back a mapping from map_code.
//
pub fn unmap_code(platform: *const Platform, mapping: *CodeMapping) void {
    platform_module.unmap_pages(platform, mapping.memory, mapping.length);
    mapping.* = undefined;
}

test {
    _ = @import("jit-memory.test.zig");
}

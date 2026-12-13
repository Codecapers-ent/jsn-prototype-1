//
// The root of the runtime image: exports every function compiled code calls, by its runtime ABI
// name, with the C calling convention. jsn_runtime_start is the entry the executable's startup
// code calls.
//

const std = @import("std");
const platform_module = @import("platform.zig");

const assert = std.debug.assert;

//
// Starts the program: the executable's startup code calls it with the operating system, the
// imports table, the address the runtime image was loaded at and the ProgramInfo record. Never
// returns.
//
pub export fn jsn_runtime_start(os: u64, imports: u64, image_base: u64, program: u64) callconv(.c) noreturn {
    assert(os <= @intFromEnum(platform_module.Os.windows));
    assert(image_base != 0);
    assert(program != 0);
    var platform: platform_module.Platform = undefined;
    var table: [*]const u64 = @ptrFromInt(@alignOf(u64));
    if (imports != 0) {
        table = @ptrFromInt(imports);
    }
    platform_module.init_platform(&platform, @enumFromInt(os), table);
    platform_module.exit_process(&platform, 0);
}

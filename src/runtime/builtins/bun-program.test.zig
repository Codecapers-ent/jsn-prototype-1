//
// Tests bun-program.zig: the parts that need no runtime, a UUID's namespace and an executable's
// extension. compat/bun checks the functions against Bun itself.
//

const std = @import("std");
const bun_program = @import("bun-program.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "a namespace is a UUID or one of the four names" {
    const url = bun_program.namespace_of("url").?;
    const written = bun_program.namespace_of("6ba7b811-9dad-11d1-80b4-00c04fd430c8").?;
    try expectEqual(written, url);
    try expectEqual(@as(u8, 0x14), bun_program.namespace_of("X500").?[3]);
    try expect(bun_program.namespace_of("") == null);
    try expect(bun_program.namespace_of("other") == null);
    try expect(bun_program.namespace_of("6ba7b811-9dad-11d1-80b4+00c04fd430c8") == null);
}

test "an executable's extension counts in any case" {
    try expect(bun_program.ends_with_executable_extension("git.EXE"));
    try expect(bun_program.ends_with_executable_extension("run.cmd"));
    try expect(!bun_program.ends_with_executable_extension("run.sh"));
    try expect(!bun_program.ends_with_executable_extension("exe"));
}

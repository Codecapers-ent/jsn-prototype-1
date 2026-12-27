//
// Tests for registry.zig.
//

const std = @import("std");
const registry = @import("registry.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;

//
// Checks runtime_state.area_of names, for each intrinsic, the area whose install function makes
// it, so the empty relocation runtime_state.intrinsic leaves keeps the right area.
//
test "each intrinsic comes from the area area_of names" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var wrong: usize = 0;
    inline for (@typeInfo(runtime_state.Intrinsic).@"enum".fields) |field| {
        const which: runtime_state.Intrinsic = @enumFromInt(field.value);
        const made = registry.made_by[field.value] orelse runtime_state.Area.fundamental;
        if (made != runtime_state.area_of(which)) {
            std.debug.print("        .{s} => .{s},\n", .{ field.name, @tagName(made) });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

//
// Checks that each area's `requires` in registry.installers names every area that puts a
// property on an object it makes, so keeping the area keeps all of the object's properties.
//
test "each area requires the areas that put properties on its objects" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var wrong: usize = 0;
    for (registry.installers) |entry| {
        for (registry.installers) |other| {
            const crossed = registry.crossings[@intFromEnum(entry.area)][@intFromEnum(other.area)];
            const listed = std.mem.indexOfScalar(runtime_state.Area, entry.requires, other.area) != null;
            if (crossed != listed) {
                std.debug.print("requires: {s} {s} {s}\n", .{ @tagName(entry.area), if (crossed) "needs" else "need not have", @tagName(other.area) });
                wrong += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

//
// Checks that each area's `globals` in registry.installers lists exactly the global names whose
// values it makes, so a program that names one keeps the area.
//
test "each area lists the global names it makes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var wrong: usize = 0;
    for (registry.defined_globals[0..registry.defined_global_count]) |*defined| {
        const name = defined.bytes[0..defined.length];
        const listed = registry.area_of_global(name);
        if (listed != defined.area) {
            std.debug.print("global: {s} {s}\n", .{ @tagName(defined.area), name });
            wrong += 1;
        }
    }
    for (registry.installers) |entry| {
        for (entry.globals) |name| {
            var found = false;
            for (registry.defined_globals[0..registry.defined_global_count]) |*defined| {
                if (std.mem.eql(u8, defined.bytes[0..defined.length], name)) found = true;
            }
            if (!found) {
                std.debug.print("unmade global: {s} {s}\n", .{ @tagName(entry.area), name });
                wrong += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

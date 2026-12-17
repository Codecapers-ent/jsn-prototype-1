//
// A shared harness for runtime tests: makes a full runtime with its realm on the host, finds a
// built-in by its dotted path from the global object ("Math.max", "Array.prototype.map"), calls
// or constructs it with arguments, and returns the value or the thrown value.
//

const std = @import("std");
const builtin = @import("builtin");
const function = @import("function.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

const imports_none: [1]u64 = .{0};

//
// The imports table of the host on macOS and Windows: the address of each function the runtime
// imports, in table order, filled by init_host_platform. Unused on Linux.
//
var host_imports: [@max(platform_module.macos_imports.len, platform_module.windows_imports.len)]u64 = undefined;

//
// Fills `platform` for the operating system the tests run on, so the runtime makes its system
// calls the way an executable for that system does: on Linux with system calls, on macOS through
// libSystem and on Windows through kernel32.dll and bcryptprimitives.dll, whose functions the
// test binary links.
//
pub fn init_host_platform(platform: *platform_module.Platform) void {
    switch (builtin.os.tag) {
        .macos => {
            inline for (platform_module.macos_imports, 0..) |function_import, index| {
                const name = comptime host_import_name(function_import.name);
                const address = @extern(*const anyopaque, .{ .name = name });
                host_imports[index] = @intFromPtr(address);
            }
            platform_module.init_platform(platform, .macos, &host_imports);
        },
        .windows => {
            inline for (platform_module.windows_imports, 0..) |function_import, index| {
                const library = comptime function_import.library[0 .. function_import.library.len - ".dll".len];
                const address = @extern(*const anyopaque, .{ .name = function_import.name, .library_name = library });
                host_imports[index] = @intFromPtr(address);
            }
            platform_module.init_platform(platform, .windows, &host_imports);
        },
        else => {
            platform_module.init_platform(platform, .linux, &imports_none);
        },
    }
}

//
// Returns the symbol name the test binary links for an imports table entry on the host: the
// name itself, except on aarch64, whose libSystem has no $INODE64 forms, where the suffix is
// dropped so the entry holds the unsuffixed function the runtime calls there anyway.
//
pub fn host_import_name(comptime name: []const u8) []const u8 {
    const suffix = "$INODE64";
    if (builtin.cpu.arch == .aarch64 and std.mem.endsWith(u8, name, suffix)) {
        return name[0 .. name.len - suffix.len];
    }
    return name;
}

//
// Returns the highest stack address the locals of the calling test can lie at, for the
// collector's conservative stack scan. Inline, so @frameAddress() is the calling test's frame.
// On Windows on x86_64 the frame pointer can point inside the frame, below some of its locals,
// so there it is the top of the thread's stack, from the thread environment block.
//
pub inline fn stack_base_of_test() u64 {
    if (builtin.os.tag == .windows) {
        return @intFromPtr(std.os.windows.teb().NtTib.StackBase);
    }
    return @frameAddress();
}

//
// A runtime on the host and the platform it runs on. The platform lives in the struct, so a
// TestRuntime must not move between init and deinit.
//
pub const TestRuntime = struct {
    platform: platform_module.Platform,
    rt: *Runtime,

    //
    // Makes the runtime and installs every built-in of its realm. Inline, so @frameAddress() is
    // the calling test's frame: the GC's conservative stack scan then covers the test's locals.
    //
    pub inline fn init(self: *TestRuntime) void {
        init_host_platform(&self.platform);
        self.rt = realm.create_runtime(&self.platform, stack_base_of_test());
    }

    //
    // Frees the runtime and everything it allocated.
    //
    pub fn deinit(self: *TestRuntime) void {
        _ = realm.destroy_runtime(self.rt);
    }
};

//
// What a call did: returned a value or threw one.
//
pub const Outcome = union(enum) {
    value: Value,
    thrown: Value,
};

//
// Returns the value at a dotted path from the global object, such as "JSON.parse". Each part
// must exist; a missing one fails the test with a panic naming the path.
//
pub fn lookup(rt: *Runtime, path: []const u8) Value {
    assert(path.len > 0);
    var current = runtime_state.intrinsic(rt, .global_object);
    var parts = std.mem.splitScalar(u8, path, '.');
    while (parts.next()) |part| {
        const key = object.key_from_bytes(rt, part);
        current = object.get_property(rt, current, key) catch {
            std.debug.panic("reading {s} threw", .{path});
        };
    }
    return current;
}

//
// Calls the getter of the accessor at `path` ("Map.prototype.size") with `this`.
//
pub fn call_getter(rt: *Runtime, path: []const u8, this: Value) Outcome {
    const dot = std.mem.lastIndexOfScalar(u8, path, '.').?;
    const owner = lookup(rt, path[0..dot]);
    var descriptor: object.PropertyDescriptor = .{};
    const key = object.key_from_bytes(rt, path[dot + 1 ..]);
    const found = object.get_own_property(rt, owner, key, &descriptor) catch false;
    assert(found);
    return outcome_of(rt, function.call(rt, descriptor.getter, this, &.{}));
}

//
// Turns an internal result into an Outcome, taking the pending exception when one was thrown.
//
pub fn outcome_of(rt: *Runtime, result: runtime_state.Thrown!Value) Outcome {
    const value = result catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = value_module.undefined_value;
        return .{ .thrown = thrown };
    };
    return .{ .value = value };
}

//
// Calls the built-in at `path` with `this` and arguments.
//
pub fn call(rt: *Runtime, path: []const u8, this: Value, arguments: []const Value) Outcome {
    return outcome_of(rt, function.call(rt, lookup(rt, path), this, arguments));
}

//
// Constructs the built-in at `path` with arguments, as `new` does.
//
pub fn construct(rt: *Runtime, path: []const u8, arguments: []const Value) Outcome {
    const constructor = lookup(rt, path);
    return outcome_of(rt, function.construct(rt, constructor, arguments, constructor));
}

//
// Calls the built-in at `path` and returns its value; a throw fails the test.
//
pub fn call_value(rt: *Runtime, path: []const u8, this: Value, arguments: []const Value) !Value {
    switch (call(rt, path, this, arguments)) {
        .value => |value| return value,
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Returns a string value for ASCII text.
//
pub fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

//
// Returns a number value.
//
pub fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that a call threw an error object whose name is `name` ("TypeError", "RangeError").
//
pub fn expect_thrown(rt: *Runtime, outcome: Outcome, name: []const u8) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try std.testing.expect(value_module.is_object(thrown));
            const key = runtime_state.name_value(rt, .name);
            const actual = object.get_property(rt, thrown, key) catch return error.TestUnexpectedThrow;
            try std.testing.expect(string.equals_latin1(rt, actual, name));
        },
    }
}

//
// Checks that a call returned the number `expected` (NaN matches NaN).
//
pub fn expect_number(outcome: Outcome, expected: f64) !void {
    switch (outcome) {
        .value => |value| {
            try std.testing.expect(value_module.is_number(value));
            const actual = value_module.to_number_unchecked(value);
            if (std.math.isNan(expected)) {
                try std.testing.expect(std.math.isNan(actual));
                return;
            }
            try std.testing.expectEqual(expected, actual);
        },
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks that a call returned a string equal to the ASCII text `expected`.
//
pub fn expect_text(rt: *Runtime, outcome: Outcome, expected: []const u8) !void {
    switch (outcome) {
        .value => |value| try std.testing.expect(string.equals_latin1(rt, value, expected)),
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks that a call returned a string equal to the UTF-8 text `expected`.
//
pub fn expect_unicode_text(rt: *Runtime, outcome: Outcome, expected: []const u8) !void {
    switch (outcome) {
        .value => |value| try std.testing.expect(string.equals(rt, value, string.string_from_wtf8(rt, expected))),
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks that a call returned exactly the value `expected`.
//
pub fn expect_value(outcome: Outcome, expected: Value) !void {
    switch (outcome) {
        .value => |value| try std.testing.expectEqual(expected, value),
        .thrown => return error.TestUnexpectedThrow,
    }
}

test {
    _ = @import("test-runtime.test.zig");
}

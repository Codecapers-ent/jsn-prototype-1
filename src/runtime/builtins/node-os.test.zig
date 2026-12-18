//
// Tests node-os.zig: the operating system object's properties, function names,
// lengths and forms, the constants tables for each system, the home and temporary
// directory choices, cidr working out from netmasks, userInfo encodings, the system
// error a failed call throws and the priority validation, against a full runtime.
// The platform layer facts themselves are the platform layer's to test; here the
// objects built from described processors and addresses are checked from values the
// tests make, and a Buffer the tests make records what userInfo conversion asks it.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_os = @import("node-os.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Checks an object's prototype is Object.prototype, as node's is for the os
// object and the processor and address objects.
//
fn expect_object_prototype(rt: *Runtime, target: Value) !void {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, target));
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Returns the own enumerable string keys of `target` in Object.keys order, as an
// array value.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(rt, object_global, "keys", &.{target});
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys order, are
// `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try keys_of(rt, target);
    try testing.expectEqual(@as(u64, expected.len), array.length_of(keys));
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Returns the descriptor of property `name` of `target`, failing when it has none.
//
fn descriptor_of(rt: *Runtime, target: Value, name: []const u8) !object.PropertyDescriptor {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    return descriptor;
}

//
// Checks a data descriptor's writable, enumerable and configurable bits.
//
fn expect_data_bits(
    descriptor: object.PropertyDescriptor,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !void {
    try testing.expect(!object.is_accessor_descriptor(&descriptor));
    const fields = object.descriptor_field;
    try testing.expectEqual(writable, descriptor.fields & fields.writable != 0);
    try testing.expectEqual(enumerable, descriptor.fields & fields.enumerable != 0);
    try testing.expectEqual(configurable, descriptor.fields & fields.configurable != 0);
}

//
// Makes the shared state the module's functions hold, with the real validateInteger
// from node:internal/errors and a Buffer the tests make in place of node:buffer's.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const validate = try node_shared.state_get(rt, errors_state, "validateInteger");
    node_shared.state_set(rt, state, "validateInteger", validate);
    node_shared.state_set(rt, state, "Buffer", make_buffer(rt, state));
    return state;
}

//
// Makes a Buffer value for the tests: an object whose from function gives an object
// holding the text and encoding it was given and a toString giving a fixed text, so
// a test reads what userInfo conversion asked Buffer for.
//
fn make_buffer(rt: *Runtime, state: Value) Value {
    const made = object.create_plain_object(rt);
    const from = node_shared.make_plain_function(rt, buffer_from_body, "from", 2, state);
    node_shared.define_data(rt, made, "from", from, property_table.attribute.default_data);
    return made;
}

//
// Buffer.from(text, encoding) for the tests: an object holding the text and the
// encoding under those names, with a toString giving "converted".
//
fn buffer_from_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const made = object.create_plain_object(rt);
    const attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "input", define.argument(call, 0), attributes);
    node_shared.define_data(rt, made, "encoding", define.argument(call, 1), attributes);
    const to_string = node_shared.make_plain_function(
        rt,
        buffer_to_string_body,
        "toString",
        1,
        state,
    );
    node_shared.define_data(rt, made, "toString", to_string, attributes);
    return made;
}

//
// The toString of a Buffer the tests made: the fixed text "converted", holding the
// encoding it was asked for under askedEncoding on the object it was called on.
//
fn buffer_to_string_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const attributes = property_table.attribute.default_data;
    const asked = define.argument(call, 0);
    node_shared.define_data(rt, call.this, "askedEncoding", asked, attributes);
    return text(rt, "converted");
}

//
// Checks the operating system object's keys, function names, lengths and forms, the
// Symbol.toPrimitive marks and the descriptors node gives its properties.
//
test "the os object holds node's properties in node's order" {
    //
    // The object is ordinary, its keys are node's order, each function has
    // node's name and length, the plain functions are constructors holding a
    // prototype and the native ones are neither, the wrapped functions hold a
    // checkError as withoutStackTrace, and only the functions node marks carry
    // Symbol.toPrimitive.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = node_os.create_os_object(rt, state);
    try expect_object_prototype(rt, made);
    try expect_keys(rt, made, &node_os.export_names);
    // Each case is the export name, the function name, the length, whether the
    // function is plain and whether it carries Symbol.toPrimitive.
    const cases = [_]struct { []const u8, []const u8, f64, bool, bool }{
        .{ "arch", "arch", 0, true, true },
        .{ "availableParallelism", "", 0, false, true },
        .{ "cpus", "cpus", 0, true, false },
        .{ "endianness", "endianness", 0, true, true },
        .{ "freemem", "", 0, false, true },
        .{ "getPriority", "getPriority", 1, true, false },
        .{ "homedir", "wrappedFn", 0, true, true },
        .{ "hostname", "wrappedFn", 0, true, true },
        .{ "loadavg", "loadavg", 0, true, false },
        .{ "networkInterfaces", "networkInterfaces", 0, true, false },
        .{ "platform", "platform", 0, true, true },
        .{ "release", "getOSRelease", 0, false, true },
        .{ "setPriority", "setPriority", 2, true, false },
        .{ "tmpdir", "tmpdir", 0, true, true },
        .{ "totalmem", "", 0, false, true },
        .{ "type", "getOSType", 0, false, true },
        .{ "userInfo", "userInfo", 1, true, false },
        .{ "uptime", "wrappedFn", 0, true, true },
        .{ "version", "getOSVersion", 0, false, true },
        .{ "machine", "getMachine", 0, false, true },
    };
    const symbol = runtime_state.well_known_symbol(rt, .to_primitive);
    for (cases) |case| {
        const held = try property(rt, made, case[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), case[1]);
        try expect_number(try property(rt, held, "length"), case[2]);
        try testing.expectEqual(case[3], object.is_constructor(held));
        const prototype = try property(rt, held, "prototype");
        try testing.expectEqual(case[3], value_module.is_object(prototype));
        try expect_data_bits(try descriptor_of(rt, made, case[0]), true, true, true);
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(rt, held, symbol, &descriptor);
        try testing.expectEqual(case[4], found);
        if (found) {
            try expect_data_bits(descriptor, true, true, true);
            try expect_text(rt, try property(rt, descriptor.value, "name"), "");
            try expect_number(try property(rt, descriptor.value, "length"), 0);
            try testing.expect(!object.is_constructor(descriptor.value));
        }
    }
    const wrapped_names = [_][]const u8{ "homedir", "hostname", "uptime" };
    for (wrapped_names) |name| {
        const held = try property(rt, made, name);
        const inner = try property(rt, held, "withoutStackTrace");
        try testing.expect(object.is_callable(inner));
        try expect_text(rt, try property(rt, inner, "name"), "checkError");
        try expect_number(try property(rt, inner, "length"), 0);
        try expect_data_bits(try descriptor_of(rt, held, "withoutStackTrace"), true, true, true);
    }
    try expect_data_bits(try descriptor_of(rt, made, "constants"), false, true, false);
    try expect_data_bits(try descriptor_of(rt, made, "EOL"), false, true, true);
    try expect_data_bits(try descriptor_of(rt, made, "devNull"), false, true, true);
    const arch = try property(rt, made, "arch");
    const arch_value = try function.call(rt, arch, undefined_value, &.{});
    const primitive = try object.get_property(rt, arch, symbol);
    const primitive_value = try function.call(rt, primitive, made, &.{text(rt, "string")});
    try testing.expect(string.equals(rt, arch_value, primitive_value));
}

//
// Checks the constants object the module makes for the host system: its groups, the
// descriptors of the groups and their values, and the priority values.
//
test "the constants object holds node's groups and descriptors" {
    //
    // The object and its groups are null-prototype, the groups are in node's order
    // and writable, enumerable and configurable, their values and UV_UDP_REUSEADDR
    // are enumerable and neither writable nor configurable, and the priority group
    // holds node's six values in node's order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = node_os.make_constants(rt, rt.platform.os);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, made));
    const group_names = [_][]const u8{
        "UV_UDP_REUSEADDR", "dlopen", "errno", "signals", "priority",
    };
    try expect_keys(rt, made, &group_names);
    try expect_number(try property(rt, made, "UV_UDP_REUSEADDR"), 4);
    try expect_data_bits(try descriptor_of(rt, made, "UV_UDP_REUSEADDR"), false, true, false);
    for (group_names[1..]) |name| {
        const group = try property(rt, made, name);
        try testing.expect(value_module.is_object(group));
        try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, group));
        try expect_data_bits(try descriptor_of(rt, made, name), true, true, true);
    }
    const priority = try property(rt, made, "priority");
    const priority_names = [_][]const u8{
        "PRIORITY_LOW",         "PRIORITY_BELOW_NORMAL", "PRIORITY_NORMAL",
        "PRIORITY_ABOVE_NORMAL", "PRIORITY_HIGH",        "PRIORITY_HIGHEST",
    };
    try expect_keys(rt, priority, &priority_names);
    const priority_values = [_]f64{ 19, 10, 0, -7, -14, -20 };
    for (priority_names, priority_values) |name, value| {
        try expect_number(try property(rt, priority, name), value);
        try expect_data_bits(try descriptor_of(rt, priority, name), false, true, false);
    }
}

//
// Returns a constant's value on a system by name, or null when the table holds no
// such name or the system does not define it.
//
fn constant_named(
    table: []const node_os.OsConstant,
    name: []const u8,
    os: platform_module.Os,
) ?i32 {
    for (table) |entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            return node_os.constant_value(entry, os);
        }
    }
    return null;
}

//
// Counts the constants of a table a system defines.
//
fn constant_count(table: []const node_os.OsConstant, os: platform_module.Os) u32 {
    var count: u32 = 0;
    for (table) |entry| {
        if (node_os.constant_value(entry, os) != null) {
            count += 1;
        }
    }
    return count;
}

//
// Checks the constants tables for each system: how many names each system defines
// and the values that differ between systems.
//
test "the constants tables give each system's values" {
    //
    // Linux defines 79 error names, 33 signals and 5 dlopen names; macOS 79, 31 and
    // 4; Windows 134 error names with the socket names, 11 signals and no dlopen
    // names. Values that differ, such as EADDRINUSE, SIGUSR1 and RTLD_GLOBAL, hold
    // each system's value, and a name a system does not define gives null there.
    //
    try testing.expectEqual(@as(u32, 79), constant_count(&node_os.errno_constants, .linux));
    try testing.expectEqual(@as(u32, 79), constant_count(&node_os.errno_constants, .macos));
    try testing.expectEqual(@as(u32, 134), constant_count(&node_os.errno_constants, .windows));
    try testing.expectEqual(@as(u32, 33), constant_count(&node_os.signal_constants, .linux));
    try testing.expectEqual(@as(u32, 31), constant_count(&node_os.signal_constants, .macos));
    try testing.expectEqual(@as(u32, 11), constant_count(&node_os.signal_constants, .windows));
    try testing.expectEqual(@as(u32, 5), constant_count(&node_os.dlopen_constants, .linux));
    try testing.expectEqual(@as(u32, 4), constant_count(&node_os.dlopen_constants, .macos));
    try testing.expectEqual(@as(u32, 0), constant_count(&node_os.dlopen_constants, .windows));
    try testing.expectEqual(@as(u32, 6), constant_count(&node_os.priority_constants, .linux));
    const errno_cases = [_]struct { name: []const u8, linux: ?i32, macos: ?i32, windows: ?i32 }{
        .{ .name = "EACCES", .linux = 13, .macos = 13, .windows = 13 },
        .{ .name = "EADDRINUSE", .linux = 98, .macos = 48, .windows = 100 },
        .{ .name = "EAGAIN", .linux = 11, .macos = 35, .windows = 11 },
        .{ .name = "EWOULDBLOCK", .linux = 11, .macos = 35, .windows = 140 },
        .{ .name = "ENOTSUP", .linux = 95, .macos = 45, .windows = 129 },
        .{ .name = "EOPNOTSUPP", .linux = 95, .macos = 102, .windows = 130 },
        .{ .name = "EDQUOT", .linux = 122, .macos = 69, .windows = null },
        .{ .name = "EMULTIHOP", .linux = 72, .macos = 95, .windows = null },
        .{ .name = "ESTALE", .linux = 116, .macos = 70, .windows = null },
        .{ .name = "WSAEACCES", .linux = null, .macos = null, .windows = 10013 },
        .{ .name = "WSAECONNREFUSED", .linux = null, .macos = null, .windows = 10061 },
        .{ .name = "WSAEREFUSED", .linux = null, .macos = null, .windows = 10112 },
    };
    for (errno_cases) |case| {
        const errno_table = &node_os.errno_constants;
        try testing.expectEqual(case.linux, constant_named(errno_table, case.name, .linux));
        try testing.expectEqual(case.macos, constant_named(errno_table, case.name, .macos));
        try testing.expectEqual(
            case.windows,
            constant_named(errno_table, case.name, .windows),
        );
    }
    const signal_cases = [_]struct { name: []const u8, linux: ?i32, macos: ?i32, windows: ?i32 }{
        .{ .name = "SIGHUP", .linux = 1, .macos = 1, .windows = 1 },
        .{ .name = "SIGABRT", .linux = 6, .macos = 6, .windows = 22 },
        .{ .name = "SIGUSR1", .linux = 10, .macos = 30, .windows = null },
        .{ .name = "SIGCHLD", .linux = 17, .macos = 20, .windows = null },
        .{ .name = "SIGSTKFLT", .linux = 16, .macos = null, .windows = null },
        .{ .name = "SIGBREAK", .linux = null, .macos = null, .windows = 21 },
        .{ .name = "SIGINFO", .linux = null, .macos = 29, .windows = null },
        .{ .name = "SIGSYS", .linux = 31, .macos = 12, .windows = null },
        .{ .name = "SIGWINCH", .linux = 28, .macos = 28, .windows = 28 },
    };
    for (signal_cases) |case| {
        const signal_table = &node_os.signal_constants;
        try testing.expectEqual(case.linux, constant_named(signal_table, case.name, .linux));
        try testing.expectEqual(case.macos, constant_named(signal_table, case.name, .macos));
        try testing.expectEqual(
            case.windows,
            constant_named(signal_table, case.name, .windows),
        );
    }
    try testing.expectEqual(
        @as(?i32, 256),
        constant_named(&node_os.dlopen_constants, "RTLD_GLOBAL", .linux),
    );
    try testing.expectEqual(
        @as(?i32, 8),
        constant_named(&node_os.dlopen_constants, "RTLD_GLOBAL", .macos),
    );
    try testing.expectEqual(
        @as(?i32, 0),
        constant_named(&node_os.dlopen_constants, "RTLD_LOCAL", .linux),
    );
    try testing.expectEqual(
        @as(?i32, 4),
        constant_named(&node_os.dlopen_constants, "RTLD_LOCAL", .macos),
    );
    try testing.expectEqual(
        @as(?i32, 8),
        constant_named(&node_os.dlopen_constants, "RTLD_DEEPBIND", .linux),
    );
    try testing.expectEqual(
        @as(?i32, null),
        constant_named(&node_os.dlopen_constants, "RTLD_DEEPBIND", .macos),
    );
}

//
// Checks the system names, end-of-line markers, null device paths and endianness
// names the module gives for each system and byte order.
//
test "the system names and markers match node" {
    //
    // type gives Linux, Darwin and Windows_NT; EOL a line feed away from Windows and
    // a carriage return and line feed on it; devNull /dev/null away from Windows and
    // the Windows null device path on it; endianness LE and BE for the byte orders.
    //
    try testing.expectEqualStrings("Linux", node_os.os_type_name(.linux));
    try testing.expectEqualStrings("Darwin", node_os.os_type_name(.macos));
    try testing.expectEqualStrings("Windows_NT", node_os.os_type_name(.windows));
    try testing.expectEqualStrings("\n", node_os.end_of_line_text(.linux));
    try testing.expectEqualStrings("\n", node_os.end_of_line_text(.macos));
    try testing.expectEqualStrings("\r\n", node_os.end_of_line_text(.windows));
    try testing.expectEqualStrings("/dev/null", node_os.dev_null_path(.linux));
    try testing.expectEqualStrings("/dev/null", node_os.dev_null_path(.macos));
    try testing.expectEqualStrings("\\\\.\\nul", node_os.dev_null_path(.windows));
    try testing.expectEqualStrings("LE", node_os.endianness_name(.little));
    try testing.expectEqualStrings("BE", node_os.endianness_name(.big));
    try testing.expectEqualStrings("IPv4", node_os.address_family_name(.ipv4));
    try testing.expectEqualStrings("IPv6", node_os.address_family_name(.ipv6));
}

//
// Checks the home directory choice for each system from the values node reads.
//
test "the home directory choice follows node on each system" {
    //
    // Away from Windows HOME wins whenever it is set, even empty, and the user's
    // home directory is the fallback. On Windows a non-empty USERPROFILE wins, then
    // HOMEDRIVE and HOMEPATH together, then the user's home directory, and no value
    // at all gives null.
    //
    var buffer: [256]u8 = undefined;
    const home_from = node_os.home_directory_from;
    const linux_inputs: node_os.HomeDirectoryInputs = .{
        .home = "/home/ada",
        .user_profile = "C:\\Users\\ada",
        .home_drive = "C:",
        .home_path = "\\Users\\ada",
        .user_home = "/root",
    };
    try testing.expectEqualStrings(
        "/home/ada",
        home_from(.linux, &linux_inputs, &buffer).?,
    );
    try testing.expectEqualStrings(
        "/home/ada",
        home_from(.macos, &linux_inputs, &buffer).?,
    );
    try testing.expectEqualStrings(
        "C:\\Users\\ada",
        home_from(.windows, &linux_inputs, &buffer).?,
    );
    var inputs = linux_inputs;
    inputs.home = "";
    try testing.expectEqualStrings("", home_from(.linux, &inputs, &buffer).?);
    inputs.home = null;
    try testing.expectEqualStrings("/root", home_from(.linux, &inputs, &buffer).?);
    inputs.user_profile = "";
    try testing.expectEqualStrings(
        "C:\\Users\\ada",
        home_from(.windows, &inputs, &buffer).?,
    );
    inputs.home_path = null;
    try testing.expectEqualStrings("/root", home_from(.windows, &inputs, &buffer).?);
    inputs.user_home = null;
    try testing.expectEqual(@as(?[]u8, null), home_from(.linux, &inputs, &buffer));
    try testing.expectEqual(@as(?[]u8, null), home_from(.windows, &inputs, &buffer));
    var small: [4]u8 = undefined;
    try testing.expectEqual(
        @as(?[]u8, null),
        home_from(.linux, &linux_inputs, &small),
    );
}

//
// Checks the temporary directory choice for each system from the values node reads.
//
test "the temporary directory choice follows node on each system" {
    //
    // Away from Windows a non-empty TMPDIR wins with one trailing slash removed, a
    // root keeps its slash, and an empty or missing TMPDIR gives /tmp. On Windows
    // TEMP wins over TMP, one trailing separator is removed but a root keeps its
    // own, and the fallback is the temp directory under SystemRoot.
    //
    var buffer: [256]u8 = undefined;
    const tmp_from = node_os.tmp_directory_from;
    var inputs: node_os.TmpDirectoryInputs = .{
        .tmpdir = "/var/tmp/",
        .temp = "C:\\Temp\\",
        .tmp = "C:\\Tmp",
        .system_root = "C:\\Windows",
    };
    try testing.expectEqualStrings("/var/tmp", tmp_from(.linux, &inputs, &buffer));
    try testing.expectEqualStrings("C:\\Temp", tmp_from(.windows, &inputs, &buffer));
    inputs.tmpdir = "/var/tmp//";
    try testing.expectEqualStrings("/var/tmp/", tmp_from(.linux, &inputs, &buffer));
    inputs.tmpdir = "/";
    try testing.expectEqualStrings("/", tmp_from(.linux, &inputs, &buffer));
    inputs.tmpdir = "//";
    try testing.expectEqualStrings("/", tmp_from(.linux, &inputs, &buffer));
    inputs.tmpdir = "";
    try testing.expectEqualStrings("/tmp", tmp_from(.macos, &inputs, &buffer));
    inputs.tmpdir = null;
    try testing.expectEqualStrings("/tmp", tmp_from(.linux, &inputs, &buffer));
    inputs.temp = "";
    try testing.expectEqualStrings("C:\\Tmp", tmp_from(.windows, &inputs, &buffer));
    inputs.tmp = "D:\\";
    try testing.expectEqualStrings("D:\\", tmp_from(.windows, &inputs, &buffer));
    inputs.tmp = null;
    try testing.expectEqualStrings(
        "C:\\Windows\\temp",
        tmp_from(.windows, &inputs, &buffer),
    );
    inputs.system_root = "C:\\Windows\\";
    try testing.expectEqualStrings(
        "C:\\Windows\\temp",
        tmp_from(.windows, &inputs, &buffer),
    );
    inputs.system_root = null;
    try testing.expectEqualStrings(
        "C:\\Windows\\temp",
        tmp_from(.windows, &inputs, &buffer),
    );
    try testing.expectEqualStrings("/a", node_os.strip_one_trailing_separator("/a/", '/'));
    try testing.expectEqualStrings("/", node_os.strip_one_trailing_separator("/", '/'));
    try testing.expectEqualStrings("C:\\a", node_os.strip_one_windows_separator("C:\\a/"));
    try testing.expect(node_os.is_windows_root("C:\\"));
    try testing.expect(node_os.is_windows_root("\\"));
    try testing.expect(!node_os.is_windows_root("C:\\a"));
    try testing.expect(!node_os.is_windows_root("C:"));
}

//
// Checks cidr working out from netmasks of both families, including netmasks node
// gives a null cidr for.
//
test "cidr is worked out from the netmask" {
    //
    // A netmask that is a leading run of one bits gives its count after the address,
    // for IPv4 and IPv6 netmasks including the empty and full runs. A netmask with a
    // one bit after a zero bit, or one that does not parse, gives null.
    //
    var buffer: [128]u8 = undefined;
    // Each case is the address, the netmask, the family and the cidr node gives.
    const cases = [_]struct {
        []const u8,
        []const u8,
        platform_module.AddressFamily,
        ?[]const u8,
    }{
        .{ "127.0.0.1", "255.0.0.0", .ipv4, "127.0.0.1/8" },
        .{ "192.168.1.2", "255.255.255.0", .ipv4, "192.168.1.2/24" },
        .{ "10.0.0.1", "255.255.255.252", .ipv4, "10.0.0.1/30" },
        .{ "10.0.0.1", "0.0.0.0", .ipv4, "10.0.0.1/0" },
        .{ "10.0.0.1", "255.255.255.255", .ipv4, "10.0.0.1/32" },
        .{ "10.0.0.1", "255.0.255.0", .ipv4, null },
        .{ "10.0.0.1", "255.255.255", .ipv4, null },
        .{ "10.0.0.1", "255.255.255.256", .ipv4, null },
        .{ "::1", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", .ipv6, "::1/128" },
        .{ "fe80::1", "ffff:ffff:ffff:ffff::", .ipv6, "fe80::1/64" },
        .{ "2001:db8::1", "ffff:ffff::", .ipv6, "2001:db8::1/32" },
        .{ "::", "::", .ipv6, "::/0" },
        .{ "fe80::1", "ffff:0:ffff::", .ipv6, null },
        .{ "fe80::1", "ffff::ffff", .ipv6, null },
        .{ "fe80::1", "gggg::", .ipv6, null },
        .{ "fe80::1", "1:2:3", .ipv6, null },
    };
    for (cases) |case| {
        const made = node_os.cidr_text(case[0], case[1], case[2], &buffer);
        if (case[3]) |expected| {
            try testing.expectEqualStrings(expected, made.?);
        } else {
            try testing.expectEqual(@as(?[]u8, null), made);
        }
    }
    try testing.expectEqual(@as(?u128, 0), node_os.parse_ipv6_address("::"));
    try testing.expectEqual(@as(?u128, 1), node_os.parse_ipv6_address("::1"));
    try testing.expect(node_os.parse_ipv6_address("1:2:3:4:5:6:7:8") != null);
    try testing.expect(node_os.parse_ipv6_address("::ffff:192.168.0.1") != null);
    try testing.expectEqual(@as(?u128, null), node_os.parse_ipv6_address("1::2::3"));
    try testing.expectEqual(@as(?u128, null), node_os.parse_ipv6_address("12345::"));
    try testing.expectEqual(@as(?u128, null), node_os.parse_ipv6_address(":1:2"));
    try testing.expectEqual(@as(?u128, null), node_os.parse_ipv6_address("1:2:"));
    try testing.expectEqual(@as(?u32, 24), node_os.netmask_prefix_length("255.255.255.0", .ipv4));
}

//
// Checks the objects built from a described processor and described addresses.
//
test "processor and address objects hold node's properties" {
    //
    // A processor object is ordinary with model, speed and an ordinary times
    // object in node's order. An address object is ordinary with node's
    // properties in node's order, scopeid only for IPv6, and addresses group under
    // their interface name in first-seen order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var info: platform_module.CpuInfo = undefined;
    @memset(&info.model, 0);
    @memcpy(info.model[0..5], "model");
    info.model_length = 5;
    info.speed_mhz = 2400;
    info.times = .{
        .user = 10,
        .nice = 1,
        .system = 5,
        .idle = 90,
        .interrupt = 2,
    };
    const cpu = node_os.make_cpu_object(rt, &info);
    try expect_object_prototype(rt, cpu);
    try expect_keys(rt, cpu, &.{ "model", "speed", "times" });
    try expect_text(rt, try property(rt, cpu, "model"), "model");
    try expect_number(try property(rt, cpu, "speed"), 2400);
    const times = try property(rt, cpu, "times");
    try expect_object_prototype(rt, times);
    try expect_keys(rt, times, &.{ "user", "nice", "sys", "idle", "irq" });
    try expect_number(try property(rt, times, "user"), 10);
    try expect_number(try property(rt, times, "nice"), 1);
    try expect_number(try property(rt, times, "sys"), 5);
    try expect_number(try property(rt, times, "idle"), 90);
    try expect_number(try property(rt, times, "irq"), 2);

    const result = object.create_plain_object(rt);
    const first = make_address("lo", "127.0.0.1", "255.0.0.0", .ipv4, true, 0);
    const full_mask = "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff";
    const second = make_address("lo", "::1", full_mask, .ipv6, true, 0);
    const third = make_address("eth0", "192.168.1.2", "255.255.255.0", .ipv4, false, 0);
    try node_os.add_network_address(rt, result, &first);
    try node_os.add_network_address(rt, result, &third);
    try node_os.add_network_address(rt, result, &second);
    try expect_keys(rt, result, &.{ "lo", "eth0" });
    const lo = try property(rt, result, "lo");
    try testing.expectEqual(@as(u64, 2), array.length_of(lo));
    const first_object = try object.get_property(rt, lo, object.index_key(0));
    try expect_object_prototype(rt, result);
    try expect_object_prototype(rt, first_object);
    try expect_keys(
        rt,
        first_object,
        &.{ "address", "netmask", "family", "mac", "internal", "cidr" },
    );
    try expect_text(rt, try property(rt, first_object, "family"), "IPv4");
    try expect_text(rt, try property(rt, first_object, "mac"), "00:11:22:33:44:55");
    try testing.expectEqual(value_module.true_value, try property(rt, first_object, "internal"));
    try expect_text(rt, try property(rt, first_object, "cidr"), "127.0.0.1/8");
    const second_object = try object.get_property(rt, lo, object.index_key(1));
    try expect_keys(
        rt,
        second_object,
        &.{ "address", "netmask", "family", "mac", "internal", "cidr", "scopeid" },
    );
    try expect_text(rt, try property(rt, second_object, "cidr"), "::1/128");
    try expect_number(try property(rt, second_object, "scopeid"), 0);
    const bad = make_address("eth0", "10.0.0.1", "255.0.255.0", .ipv4, false, 0);
    const bad_object = node_os.make_network_address_object(rt, &bad);
    try testing.expectEqual(value_module.null_value, try property(rt, bad_object, "cidr"));
    // An interface named for a member of Object.prototype groups under its
    // own name, as node's networkInterfaces object holds it.
    const named = make_address("toString", "10.0.0.2", "255.0.0.0", .ipv4, false, 0);
    try node_os.add_network_address(rt, result, &named);
    try expect_keys(rt, result, &.{ "lo", "eth0", "toString" });
    const named_group = try property(rt, result, "toString");
    try testing.expectEqual(@as(u64, 1), array.length_of(named_group));
}

//
// Makes a described address for the tests, with a fixed mac address.
//
fn make_address(
    interface_name: []const u8,
    address: []const u8,
    netmask: []const u8,
    family: platform_module.AddressFamily,
    internal: bool,
    scope_id: u32,
) platform_module.NetworkAddress {
    var entry: platform_module.NetworkAddress = undefined;
    @memset(&entry.interface_name, 0);
    @memcpy(entry.interface_name[0..interface_name.len], interface_name);
    entry.interface_name_length = @intCast(interface_name.len);
    @memset(&entry.address, 0);
    @memcpy(entry.address[0..address.len], address);
    entry.address_length = @intCast(address.len);
    @memset(&entry.netmask, 0);
    @memcpy(entry.netmask[0..netmask.len], netmask);
    entry.netmask_length = @intCast(netmask.len);
    @memset(&entry.mac, 0);
    @memcpy(entry.mac[0..17], "00:11:22:33:44:55");
    entry.family = family;
    entry.internal = internal;
    entry.scope_id = scope_id;
    return entry;
}

//
// Checks userInfo encoding names and the reading of the encoding option.
//
test "userInfo encodings match node" {
    //
    // Encoding names match without regard to case, the aliases node knows give their
    // encodings, an unknown name gives UTF-8, and the option is read from values of
    // any type as node reads it, with null and undefined giving UTF-8.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const encoding_from = node_os.user_info_encoding_from;
    try testing.expectEqual(node_os.UserInfoEncoding.buffer, encoding_from("buffer"));
    try testing.expectEqual(node_os.UserInfoEncoding.buffer, encoding_from("BUFFER"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf8, encoding_from("utf8"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf8, encoding_from("UTF-8"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf8, encoding_from("bogus"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf8, encoding_from(""));
    try testing.expectEqual(node_os.UserInfoEncoding.hex, encoding_from("Hex"));
    try testing.expectEqual(node_os.UserInfoEncoding.base64, encoding_from("base64"));
    try testing.expectEqual(
        node_os.UserInfoEncoding.base64url,
        encoding_from("base64url"),
    );
    try testing.expectEqual(node_os.UserInfoEncoding.latin1, encoding_from("binary"));
    try testing.expectEqual(node_os.UserInfoEncoding.ascii, encoding_from("ascii"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf16le, encoding_from("ucs2"));
    try testing.expectEqual(node_os.UserInfoEncoding.utf16le, encoding_from("utf-16le"));
    try testing.expectEqualStrings("utf16le", node_os.buffer_encoding_name(.utf16le));
    try testing.expectEqual(
        node_os.UserInfoEncoding.utf8,
        try node_os.user_info_encoding_argument(rt, undefined_value),
    );
    try testing.expectEqual(
        node_os.UserInfoEncoding.utf8,
        try node_os.user_info_encoding_argument(rt, value_module.null_value),
    );
    try testing.expectEqual(
        node_os.UserInfoEncoding.utf8,
        try node_os.user_info_encoding_argument(rt, text(rt, "x")),
    );
    try testing.expectEqual(
        node_os.UserInfoEncoding.utf8,
        try node_os.user_info_encoding_argument(rt, value_module.from_number(123)),
    );
    const options = object.create_plain_object(rt);
    const attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, options, "encoding", text(rt, "hex"), attributes);
    try testing.expectEqual(
        node_os.UserInfoEncoding.hex,
        try node_os.user_info_encoding_argument(rt, options),
    );
    node_shared.define_data(rt, options, "encoding", value_module.from_number(1), attributes);
    try testing.expectEqual(
        node_os.UserInfoEncoding.utf8,
        try node_os.user_info_encoding_argument(rt, options),
    );
}

//
// Checks the conversion of a userInfo string value to each kind of encoding,
// through the Buffer the tests made.
//
test "userInfo values convert through Buffer" {
    //
    // UTF-8 gives the string itself without asking Buffer. The buffer encoding gives
    // what Buffer.from gives for the text in UTF-8. Another encoding gives what that
    // Buffer's toString gives for the encoding's name.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const plain = try node_os.convert_user_info_text(rt, state, "ada", .utf8);
    try expect_text(rt, plain, "ada");
    const buffered = try node_os.convert_user_info_text(rt, state, "ada", .buffer);
    try expect_text(rt, try property(rt, buffered, "input"), "ada");
    try expect_text(rt, try property(rt, buffered, "encoding"), "utf8");
    const converted = try node_os.convert_user_info_text(rt, state, "ada", .hex);
    try expect_text(rt, converted, "converted");
}

//
// Checks what a system error carries for codes in each form the platform layer can
// give, and the error object built from one.
//
test "system errors carry node's code, message and info" {
    //
    // A system value is named from the system's table and reported negative, a libuv
    // code is named from the libuv table, on Windows a Windows error code is
    // translated as libuv translates it, and zero or an unnamed code gives UNKNOWN.
    // A negative pid gives the no such process errno on Linux and macOS and the
    // invalid parameter code on Windows. The error object is
    // named SystemError with code ERR_SYSTEM_ERROR, node's message, an info object
    // in node's order that is not writable, and errno and syscall accessors that
    // read and write the info object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const linux = node_os.system_error_info(.linux, 3);
    try testing.expectEqual(@as(i32, -3), linux.errno_value);
    try testing.expectEqualStrings("ESRCH", linux.name);
    try testing.expectEqualStrings("no such process", linux.message);
    const negative = node_os.system_error_info(.linux, -3);
    try testing.expectEqual(@as(i32, -3), negative.errno_value);
    try testing.expectEqualStrings("ESRCH", negative.name);
    const macos = node_os.system_error_info(.macos, 13);
    try testing.expectEqual(@as(i32, -13), macos.errno_value);
    try testing.expectEqualStrings("EACCES", macos.name);
    const windows = node_os.system_error_info(.windows, 87);
    try testing.expectEqual(@as(i32, -4071), windows.errno_value);
    try testing.expectEqualStrings("EINVAL", windows.name);
    const denied = node_os.system_error_info(.windows, 5);
    try testing.expectEqual(@as(i32, -4092), denied.errno_value);
    try testing.expectEqualStrings("EACCES", denied.name);
    const missing = node_os.system_error_info(.windows, 2);
    try testing.expectEqual(@as(i32, -4058), missing.errno_value);
    try testing.expectEqualStrings("ENOENT", missing.name);
    const untranslated = node_os.system_error_info(.windows, 9999);
    try testing.expectEqual(@as(i32, -4094), untranslated.errno_value);
    try testing.expectEqualStrings("UNKNOWN", untranslated.name);
    try testing.expectEqualStrings("ENOENT", node_os.windows_error_name(3).?);
    try testing.expectEqualStrings("EPERM", node_os.windows_error_name(1314).?);
    try testing.expectEqual(@as(?[]const u8, null), node_os.windows_error_name(9999));
    try testing.expectEqual(@as(i32, 3), node_os.negative_pid_code(.linux));
    try testing.expectEqual(@as(i32, 3), node_os.negative_pid_code(.macos));
    try testing.expectEqual(@as(i32, 87), node_os.negative_pid_code(.windows));
    const libuv = node_os.system_error_info(.windows, -4092);
    try testing.expectEqual(@as(i32, -4092), libuv.errno_value);
    try testing.expectEqualStrings("EACCES", libuv.name);
    try testing.expectEqualStrings("permission denied", libuv.message);
    const shared = node_os.system_error_info(.linux, 11);
    try testing.expectEqualStrings("EAGAIN", shared.name);
    const unknown = node_os.system_error_info(.linux, 0);
    try testing.expectEqual(@as(i32, 0), unknown.errno_value);
    try testing.expectEqualStrings("UNKNOWN", unknown.name);
    const unnamed = node_os.system_error_info(.linux, 999);
    try testing.expectEqual(@as(i32, -999), unnamed.errno_value);
    try testing.expectEqualStrings("UNKNOWN", unnamed.name);

    // The code 3 is the ESRCH errno on Linux and macOS, and the Windows
    // error ERROR_PATH_NOT_FOUND on Windows, which libuv names ENOENT, so the
    // error object carries the name of the system the test runs on.
    const made = try node_os.make_system_error(rt, "uv_os_getpriority", 3);
    try expect_text(rt, try property(rt, made, "name"), "SystemError");
    try expect_text(rt, try property(rt, made, "code"), "ERR_SYSTEM_ERROR");
    var expected_message: []const u8 =
        "A system error occurred: uv_os_getpriority returned ESRCH (no such process)";
    var expected_code: []const u8 = "ESRCH";
    var expected_errno: f64 = -3;
    if (rt.platform.os == .windows) {
        expected_message = "A system error occurred: uv_os_getpriority returned " ++
            "ENOENT (no such file or directory)";
        expected_code = "ENOENT";
        expected_errno = -4058;
    }
    try expect_text(rt, try property(rt, made, "message"), expected_message);
    try expect_keys(rt, made, &.{ "code", "info", "errno", "syscall" });
    try expect_data_bits(try descriptor_of(rt, made, "code"), true, true, true);
    try expect_data_bits(try descriptor_of(rt, made, "name"), true, false, true);
    try expect_data_bits(try descriptor_of(rt, made, "message"), true, false, true);
    try expect_data_bits(try descriptor_of(rt, made, "info"), false, true, true);
    const info = try property(rt, made, "info");
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, info));
    try expect_keys(rt, info, &.{ "errno", "code", "message", "syscall" });
    try expect_text(rt, try property(rt, info, "code"), expected_code);
    try expect_number(try property(rt, info, "errno"), expected_errno);
    try expect_text(rt, try property(rt, info, "syscall"), "uv_os_getpriority");
    const errno_descriptor = try descriptor_of(rt, made, "errno");
    try testing.expect(object.is_accessor_descriptor(&errno_descriptor));
    try expect_text(rt, try property(rt, errno_descriptor.getter, "name"), "get");
    try expect_text(rt, try property(rt, errno_descriptor.setter, "name"), "set");
    const errno_value = try property(rt, made, "errno");
    try testing.expect(value_module.is_number(errno_value));
    try node_shared.set_property(rt, made, "errno", value_module.from_number(42));
    try expect_number(try property(rt, info, "errno"), 42);
    try expect_number(try property(rt, made, "errno"), 42);
    try node_shared.set_property(rt, made, "syscall", text(rt, "other"));
    try expect_text(rt, try property(rt, info, "syscall"), "other");
}

//
// Validates an integer argument and gives it as a number value, for the validation
// test to read the outcome of.
//
fn validate_as_value(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    minimum: i64,
    maximum: i64,
) runtime_state.Thrown!Value {
    const held = try node_os.validate_integer_argument(rt, state, value, name, minimum, maximum);
    return value_module.from_number(@floatFromInt(held));
}

//
// Checks the priority argument validation through node:internal/errors'
// validateInteger, with node's error codes and messages.
//
test "priority arguments are validated as node validates them" {
    //
    // An integer in range gives itself. A value of the wrong type throws
    // ERR_INVALID_ARG_TYPE naming the argument, and a number out of range or not an
    // integer throws ERR_OUT_OF_RANGE, as getPriority and setPriority throw.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const good = test_runtime.outcome_of(
        rt,
        validate_as_value(rt, state, value_module.from_number(19), "priority", -20, 19),
    );
    try test_runtime.expect_number(good, 19);
    const wrong_type = test_runtime.outcome_of(
        rt,
        validate_as_value(rt, state, text(rt, "x"), "pid", -2147483648, 2147483647),
    );
    try test_runtime.expect_thrown(rt, wrong_type, "TypeError");
    switch (wrong_type) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
            try expect_text(
                rt,
                try property(rt, thrown, "message"),
                "The \"pid\" argument must be of type number. Received type string ('x')",
            );
        },
    }
    const out_of_range = test_runtime.outcome_of(
        rt,
        validate_as_value(rt, state, value_module.from_number(20), "priority", -20, 19),
    );
    try test_runtime.expect_thrown(rt, out_of_range, "RangeError");
    switch (out_of_range) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_OUT_OF_RANGE");
            try expect_text(
                rt,
                try property(rt, thrown, "message"),
                "The value of \"priority\" is out of range. " ++
                    "It must be >= -20 && <= 19. Received 20",
            );
        },
    }
    const not_integer = test_runtime.outcome_of(
        rt,
        validate_as_value(rt, state, value_module.from_number(1.5), "pid", -2147483648, 2147483647),
    );
    switch (not_integer) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_OUT_OF_RANGE");
            try expect_text(
                rt,
                try property(rt, thrown, "message"),
                "The value of \"pid\" is out of range. It must be an integer. Received 1.5",
            );
        },
    }
}

//
// Checks the small helpers the module builds on: capacities, fixed buffers and
// copying into a buffer.
//
test "the small helpers bound their values" {
    //
    // next_capacity doubles a filled capacity, grows to a larger reported count and
    // stops at the limit. fixed_text cuts a length at its buffer. Copying and
    // joining into a buffer give null when the text does not fit.
    //
    try testing.expectEqual(@as(u32, 512), node_os.next_capacity(256, 256));
    try testing.expectEqual(@as(u32, 1000), node_os.next_capacity(256, 1000));
    try testing.expectEqual(@as(u32, 65536), node_os.next_capacity(65536, 65536));
    try testing.expectEqual(@as(u32, 65536), node_os.next_capacity(40000, 40000));
    try testing.expectEqualStrings("abc", node_os.fixed_text("abcdef", 3));
    try testing.expectEqualStrings("abcdef", node_os.fixed_text("abcdef", 99));
    try testing.expectEqualStrings("", node_os.fixed_text("abcdef", 0));
    var buffer: [8]u8 = undefined;
    try testing.expectEqualStrings("abc", node_os.copy_into_buffer(&buffer, "abc").?);
    try testing.expectEqual(@as(?[]u8, null), node_os.copy_into_buffer(&buffer, "abcdefghi"));
    try testing.expectEqualStrings("abcdef", node_os.join_into_buffer(&buffer, "abc", "def").?);
    try testing.expectEqual(@as(?[]u8, null), node_os.join_into_buffer(&buffer, "abcde", "fghi"));
}

//
// The tests below drive node:os through the native module harness, as a compiled
// program importing the module does. Values that depend on the machine are checked
// for their kind and range, as node gives them on the machine the test runs on.
//
const node_modules_test = @import("node-modules.test.zig");

//
// Returns property `name` of `target` for the module tests.
//
fn mod_prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text for the module tests.
//
fn mod_text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Calls method `name` of `target` and returns its outcome.
//
fn mod_call(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, arguments));
}

//
// Checks that `outcome` returned a non-empty string, and returns it.
//
fn mod_expect_nonempty_text(rt: *Runtime, outcome: test_runtime.Outcome) !Value {
    _ = rt;
    try testing.expect(outcome == .value);
    try testing.expect(value_module.is_string(outcome.value));
    try testing.expect(string.length_of(outcome.value) > 0);
    return outcome.value;
}

//
// Checks that `outcome` returned a number in the range from `low` to `high`, and
// returns it.
//
fn mod_expect_number_range(outcome: test_runtime.Outcome, low: f64, high: f64) !f64 {
    try testing.expect(outcome == .value);
    try testing.expect(value_module.is_number(outcome.value));
    const number = value_module.to_number_unchecked(outcome.value);
    try testing.expect(number >= low);
    try testing.expect(number <= high);
    return number;
}

//
// Checks that `outcome` threw an error whose name is `name` and whose code is
// `code`, when a code is given.
//
fn mod_expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
) !void {
    try testing.expect(outcome == .thrown);
    try expect_text(rt, try mod_prop(rt, outcome.thrown, "name"), name);
    if (code) |expected| {
        try expect_text(rt, try mod_prop(rt, outcome.thrown, "code"), expected);
    }
}

test "node:os default export holds node's functions and values" {
    //
    // The default export holds every function and the constants, EOL and devNull
    // values, each the same value as its named export, with node's names and
    // lengths. EOL and devNull hold the values of the system the test runs on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os = modules.export_of("node:os", "default");
    try testing.expect(value_module.is_object(os));
    const entries = [_]struct { name: []const u8, function_name: []const u8, length: f64 }{
        .{ .name = "arch", .function_name = "arch", .length = 0 },
        .{ .name = "availableParallelism", .function_name = "", .length = 0 },
        .{ .name = "cpus", .function_name = "cpus", .length = 0 },
        .{ .name = "endianness", .function_name = "endianness", .length = 0 },
        .{ .name = "freemem", .function_name = "", .length = 0 },
        .{ .name = "getPriority", .function_name = "getPriority", .length = 1 },
        .{ .name = "homedir", .function_name = "wrappedFn", .length = 0 },
        .{ .name = "hostname", .function_name = "wrappedFn", .length = 0 },
        .{ .name = "loadavg", .function_name = "loadavg", .length = 0 },
        .{ .name = "networkInterfaces", .function_name = "networkInterfaces", .length = 0 },
        .{ .name = "platform", .function_name = "platform", .length = 0 },
        .{ .name = "release", .function_name = "getOSRelease", .length = 0 },
        .{ .name = "setPriority", .function_name = "setPriority", .length = 2 },
        .{ .name = "tmpdir", .function_name = "tmpdir", .length = 0 },
        .{ .name = "totalmem", .function_name = "", .length = 0 },
        .{ .name = "type", .function_name = "getOSType", .length = 0 },
        .{ .name = "userInfo", .function_name = "userInfo", .length = 1 },
        .{ .name = "uptime", .function_name = "wrappedFn", .length = 0 },
        .{ .name = "version", .function_name = "getOSVersion", .length = 0 },
        .{ .name = "machine", .function_name = "getMachine", .length = 0 },
    };
    for (entries) |entry| {
        const held = try mod_prop(rt, os, entry.name);
        try testing.expectEqual(modules.export_of("node:os", entry.name), held);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try mod_prop(rt, held, "name"), entry.function_name);
        const length = try mod_prop(rt, held, "length");
        try testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
    }
    for ([_][]const u8{ "constants", "EOL", "devNull" }) |name| {
        try testing.expectEqual(modules.export_of("node:os", name), try mod_prop(rt, os, name));
    }
    const eol = try mod_prop(rt, os, "EOL");
    try testing.expect(value_module.is_string(eol));
    const eol_length = string.length_of(eol);
    try testing.expect(eol_length == 1 or eol_length == 2);
    const dev_null = try mod_prop(rt, os, "devNull");
    try testing.expect(value_module.is_string(dev_null));
    try testing.expect(string.length_of(dev_null) > 0);
    if (rt.platform.os != .windows) {
        try expect_text(rt, eol, "\n");
        try expect_text(rt, dev_null, "/dev/null");
    }
}

test "node:os names, directories and machine facts" {
    //
    // arch, platform, type, release, version, machine, hostname, homedir, tmpdir
    // and endianness each give a non-empty string, arch and platform agree with
    // the process values, endianness is LE or BE, and homedir and tmpdir are
    // absolute paths on a system that is not Windows.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os = modules.export_of("node:os", "default");
    const process = modules.export_of("node:process", "default");
    const names = [_][]const u8{
        "arch", "platform", "type", "release", "version",
        "machine", "hostname", "homedir", "tmpdir", "endianness",
    };
    for (names) |name| {
        _ = try mod_expect_nonempty_text(rt, mod_call(rt, os, name, &.{}));
    }
    const arch = mod_call(rt, os, "arch", &.{});
    try testing.expect(string.equals(rt, try mod_prop(rt, process, "arch"), arch.value));
    const platform = mod_call(rt, os, "platform", &.{});
    const process_platform = try mod_prop(rt, process, "platform");
    try testing.expect(string.equals(rt, process_platform, platform.value));
    const endianness = mod_call(rt, os, "endianness", &.{});
    const is_le = string.equals_latin1(rt, endianness.value, "LE");
    const is_be = string.equals_latin1(rt, endianness.value, "BE");
    try testing.expect(is_le or is_be);
    const known_arches = [_][]const u8{
        "x64", "arm64", "arm", "ia32", "ppc64", "s390x", "riscv64", "loong64",
    };
    var arch_known = false;
    for (known_arches) |known| {
        if (string.equals_latin1(rt, arch.value, known)) {
            arch_known = true;
        }
    }
    try testing.expect(arch_known);
    if (rt.platform.os != .windows) {
        const homedir = mod_call(rt, os, "homedir", &.{});
        try testing.expect(string.equals_latin1(rt, homedir.value, "/") or
            string.length_of(homedir.value) > 1);
        const tmpdir = mod_call(rt, os, "tmpdir", &.{});
        try testing.expect(string.length_of(tmpdir.value) >= 1);
        const type_name = mod_call(rt, os, "type", &.{});
        const known_types = [_][]const u8{ "Linux", "Darwin" };
        var type_known = false;
        for (known_types) |known| {
            if (string.equals_latin1(rt, type_name.value, known)) {
                type_known = true;
            }
        }
        try testing.expect(type_known);
    }
    const again = mod_call(rt, os, "hostname", &.{});
    const first = mod_call(rt, os, "hostname", &.{});
    try testing.expect(string.equals(rt, again.value, first.value));
}

test "node:os memory, load, uptime and processors" {
    //
    // totalmem and freemem give byte counts with freemem no more than totalmem,
    // uptime gives seconds since boot, loadavg gives three numbers,
    // availableParallelism gives at least one, and cpus gives one object per
    // processor with a model, a speed and the five times.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os = modules.export_of("node:os", "default");
    const total = try mod_expect_number_range(mod_call(rt, os, "totalmem", &.{}), 1, 1e18);
    const free = try mod_expect_number_range(mod_call(rt, os, "freemem", &.{}), 0, 1e18);
    try testing.expect(free <= total);
    _ = try mod_expect_number_range(mod_call(rt, os, "uptime", &.{}), 0, 1e12);
    const load = mod_call(rt, os, "loadavg", &.{});
    try testing.expect(load == .value);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, load.value));
    for (0..3) |index| {
        const entry = try node_shared.array_at(rt, load.value, index);
        try testing.expect(value_module.is_number(entry));
        try testing.expect(value_module.to_number_unchecked(entry) >= 0);
    }
    const parallelism = try mod_expect_number_range(
        mod_call(rt, os, "availableParallelism", &.{}),
        1,
        100000,
    );
    try testing.expectEqual(@floor(parallelism), parallelism);
    const cpus = mod_call(rt, os, "cpus", &.{});
    try testing.expect(cpus == .value);
    const count = try node_shared.array_length(rt, cpus.value);
    try testing.expect(count >= 1);
    for (0..count) |index| {
        const cpu = try node_shared.array_at(rt, cpus.value, index);
        try testing.expect(value_module.is_object(cpu));
        const model = try mod_prop(rt, cpu, "model");
        try testing.expect(value_module.is_string(model));
        const speed = try mod_prop(rt, cpu, "speed");
        try testing.expect(value_module.is_number(speed));
        try testing.expect(value_module.to_number_unchecked(speed) >= 0);
        const times = try mod_prop(rt, cpu, "times");
        for ([_][]const u8{ "user", "nice", "sys", "idle", "irq" }) |name| {
            const held = try mod_prop(rt, times, name);
            try testing.expect(value_module.is_number(held));
            try testing.expect(value_module.to_number_unchecked(held) >= 0);
        }
    }
}

test "node:os userInfo and networkInterfaces" {
    //
    // userInfo gives the uid, gid, username, homedir and shell of the user the
    // test runs as, as strings by default and as Buffers with the buffer
    // encoding. networkInterfaces gives an object whose values are arrays of
    // address objects with node's fields.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os = modules.export_of("node:os", "default");
    const info = mod_call(rt, os, "userInfo", &.{});
    try testing.expect(info == .value);
    for ([_][]const u8{ "uid", "gid" }) |name| {
        const held = try mod_prop(rt, info.value, name);
        try testing.expect(value_module.is_number(held));
        try testing.expect(value_module.to_number_unchecked(held) >= -1);
    }
    for ([_][]const u8{ "username", "homedir" }) |name| {
        const held = try mod_prop(rt, info.value, name);
        try testing.expect(value_module.is_string(held));
        try testing.expect(string.length_of(held) > 0);
    }
    const shell = try mod_prop(rt, info.value, "shell");
    try testing.expect(value_module.is_string(shell) or shell == value_module.null_value);
    const options = object.create_plain_object(rt);
    node_shared.define_data(rt, options, "encoding", mod_text(rt, "buffer"), 7);
    const buffered = mod_call(rt, os, "userInfo", &.{options});
    try testing.expect(buffered == .value);
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const is_buffer = try mod_prop(rt, buffer_class, "isBuffer");
    for ([_][]const u8{ "username", "homedir" }) |name| {
        const held = try mod_prop(rt, buffered.value, name);
        const checked = try function.call(rt, is_buffer, buffer_class, &.{held});
        try testing.expectEqual(value_module.true_value, checked);
        const as_text = mod_call(rt, held, "toString", &.{});
        try testing.expect(as_text == .value);
        const plain = try mod_prop(rt, info.value, name);
        try testing.expect(string.equals(rt, as_text.value, plain));
    }
    const utf8_options = object.create_plain_object(rt);
    node_shared.define_data(rt, utf8_options, "encoding", mod_text(rt, "utf8"), 7);
    const utf8_info = mod_call(rt, os, "userInfo", &.{utf8_options});
    try testing.expect(utf8_info == .value);
    try testing.expect(value_module.is_string(try mod_prop(rt, utf8_info.value, "username")));
    const interfaces = mod_call(rt, os, "networkInterfaces", &.{});
    try testing.expect(interfaces == .value);
    try testing.expect(value_module.is_object(interfaces.value));
    const keys = try test_runtime.call_value(rt, "Object.keys", undefined_value, &.{
        interfaces.value,
    });
    const key_count = try node_shared.array_length(rt, keys);
    for (0..key_count) |index| {
        const key = try node_shared.array_at(rt, keys, index);
        const addresses = try node_shared.call_method(
            rt,
            interfaces.value,
            "hasOwnProperty",
            &.{key},
        );
        try testing.expectEqual(value_module.true_value, addresses);
    }
    if (key_count > 0) {
        const first_key = try node_shared.array_at(rt, keys, 0);
        const list = try object.get_property(rt, interfaces.value, first_key);
        try testing.expect(try node_shared.array_length(rt, list) >= 1);
        const address = try node_shared.array_at(rt, list, 0);
        for ([_][]const u8{ "address", "netmask", "family", "mac", "cidr" }) |name| {
            const held = try mod_prop(rt, address, name);
            try testing.expect(value_module.is_string(held) or held == value_module.null_value);
        }
        const internal = try mod_prop(rt, address, "internal");
        try testing.expect(value_module.is_boolean(internal));
        const family = try mod_prop(rt, address, "family");
        const is_v4 = string.equals_latin1(rt, family, "IPv4");
        const is_v6 = string.equals_latin1(rt, family, "IPv6");
        try testing.expect(is_v4 or is_v6);
    }
}

test "node:os priority and constants" {
    //
    // getPriority gives this process's priority with no argument, with 0 and with
    // this process's pid, setPriority to the same priority gives undefined, and
    // the arguments node refuses throw node's coded errors. constants holds the
    // signals, errno, priority and dlopen groups with node's values for the
    // entries every system has.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const os = modules.export_of("node:os", "default");
    const process = modules.export_of("node:process", "default");
    const pid = try mod_prop(rt, process, "pid");
    const priority = try mod_expect_number_range(mod_call(rt, os, "getPriority", &.{}), -20, 19);
    const by_zero = try mod_expect_number_range(
        mod_call(rt, os, "getPriority", &.{test_runtime.number(0)}),
        -20,
        19,
    );
    try testing.expectEqual(priority, by_zero);
    const by_pid = try mod_expect_number_range(mod_call(rt, os, "getPriority", &.{pid}), -20, 19);
    try testing.expectEqual(priority, by_pid);
    const set = mod_call(rt, os, "setPriority", &.{ pid, test_runtime.number(priority) });
    try testing.expect(set == .value);
    try testing.expectEqual(undefined_value, set.value);
    const set_zero = mod_call(
        rt,
        os,
        "setPriority",
        &.{ test_runtime.number(0), test_runtime.number(priority) },
    );
    try testing.expect(set_zero == .value);
    try mod_expect_thrown(
        rt,
        mod_call(rt, os, "getPriority", &.{mod_text(rt, "x")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, os, "setPriority", &.{ pid, test_runtime.number(99) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, os, "setPriority", &.{ pid, test_runtime.number(-99) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    try mod_expect_thrown(
        rt,
        mod_call(rt, os, "setPriority", &.{ pid, mod_text(rt, "high") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const constants = try mod_prop(rt, os, "constants");
    try testing.expect(value_module.is_object(constants));
    const signals = try mod_prop(rt, constants, "signals");
    const sigint = try mod_prop(rt, signals, "SIGINT");
    try testing.expect(value_module.is_number(sigint));
    try testing.expect(value_module.to_number_unchecked(sigint) > 0);
    const sigterm = try mod_prop(rt, signals, "SIGTERM");
    try testing.expect(value_module.to_number_unchecked(sigterm) > 0);
    const errno_group = try mod_prop(rt, constants, "errno");
    const enoent = try mod_prop(rt, errno_group, "ENOENT");
    try testing.expect(value_module.is_number(enoent));
    try testing.expect(value_module.to_number_unchecked(enoent) > 0);
    const priority_group = try mod_prop(rt, constants, "priority");
    const normal = try mod_prop(rt, priority_group, "PRIORITY_NORMAL");
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(normal));
    const highest = try mod_prop(rt, priority_group, "PRIORITY_HIGHEST");
    try testing.expect(value_module.to_number_unchecked(highest) < 0);
    const lowest = try mod_prop(rt, priority_group, "PRIORITY_LOW");
    try testing.expect(value_module.to_number_unchecked(lowest) > 0);
    const dlopen = try mod_prop(rt, constants, "dlopen");
    try testing.expect(value_module.is_object(dlopen));
    if (rt.platform.os == .windows) {
        // Windows defines no dlopen constants, so node gives the group as an
        // empty object there.
        try expect_keys(rt, dlopen, &.{});
        try testing.expectEqual(
            value_module.undefined_value,
            try mod_prop(rt, dlopen, "RTLD_NOW"),
        );
    } else {
        const rtld_now = try mod_prop(rt, dlopen, "RTLD_NOW");
        try testing.expect(value_module.is_number(rtld_now));
    }
}

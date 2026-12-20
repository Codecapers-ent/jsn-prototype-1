//
// Tests node-fs.zig: glob pattern matching, the system error table, flag text
// reading, the constants of each system, path joining and parent folders, and
// watcher snapshot comparison. The tests after those drive the node:fs and
// node:fs/promises exports in process, through the native module harness, on
// temporary folders under .zig-cache, as a compiled program importing the
// modules would call them. The examples and smoke tests cover the same
// operations against node, and the platform layer's own tests cover the
// system calls.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_fs = @import("node-fs.zig");
const node_modules_test = @import("node-modules.test.zig");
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
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

test "glob segments match stars, questions, classes and braces" {
    try testing.expect(node_fs.glob_segment_matches("*.txt", "note.txt"));
    try testing.expect(!node_fs.glob_segment_matches("*.txt", "note.md"));
    try testing.expect(node_fs.glob_segment_matches("a?c", "abc"));
    try testing.expect(!node_fs.glob_segment_matches("a?c", "ac"));
    try testing.expect(node_fs.glob_segment_matches("[a-c]x", "bx"));
    try testing.expect(!node_fs.glob_segment_matches("[!a-c]x", "bx"));
    try testing.expect(node_fs.glob_segment_matches("[!a-c]x", "zx"));
    try testing.expect(node_fs.glob_segment_matches("*.{js,ts}", "main.ts"));
    try testing.expect(node_fs.glob_segment_matches("*.{js,ts}", "main.js"));
    try testing.expect(!node_fs.glob_segment_matches("*.{js,ts}", "main.zig"));
    try testing.expect(node_fs.glob_segment_matches("exact", "exact"));
    try testing.expect(!node_fs.glob_segment_matches("exact", "exact2"));
    try testing.expect(node_fs.glob_segment_matches("*", ""));
}

test "glob paths match double stars across segments" {
    try testing.expect(node_fs.glob_path_matches("**/*.txt", "a/b/c.txt"));
    try testing.expect(node_fs.glob_path_matches("**/*.txt", "c.txt"));
    try testing.expect(!node_fs.glob_path_matches("*.txt", "a/c.txt"));
    try testing.expect(node_fs.glob_path_matches("src/**/main.js", "src/main.js"));
    try testing.expect(node_fs.glob_path_matches("src/**/main.js", "src/a/b/main.js"));
    try testing.expect(!node_fs.glob_path_matches("src/*.js", "src/a/main.js"));
    try testing.expect(node_fs.glob_path_matches("./*.md", "readme.md"));
    try testing.expect(node_fs.glob_path_matches("a/b", "a/b"));
    try testing.expect(!node_fs.glob_path_matches("a/b", "a/c"));
}

test "error names carry each system's errno" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    try testing.expectEqual(@as(i32, 2), node_fs.errno_of(rt, "ENOENT"));
    try testing.expectEqual(@as(i32, 21), node_fs.errno_of(rt, "EISDIR"));
    const entry = node_fs.error_name_of(rt, 2);
    try testing.expect(entry != null);
    try testing.expectEqualStrings("ENOENT", entry.?.name);
    try testing.expectEqual(@as(i32, 26), node_fs.errno_of(rt, "ETXTBSY"));
    try testing.expectEqual(@as(i32, 37), node_fs.errno_of(rt, "ENOLCK"));
    rt.platform.os = .macos;
    try testing.expectEqual(@as(i32, 63), node_fs.errno_of(rt, "ENAMETOOLONG"));
    try testing.expectEqual(@as(i32, 77), node_fs.errno_of(rt, "ENOLCK"));
    const lock_entry = node_fs.error_name_of(rt, 77);
    try testing.expect(lock_entry != null);
    try testing.expectEqualStrings("ENOLCK", lock_entry.?.name);
    try testing.expect(node_fs.error_name_of(rt, 9999) == null);
    rt.platform.os = .linux;
}

test "windows error codes map to node error names" {
    var errno_value: i32 = 0;
    try testing.expectEqualStrings("ENOENT", node_fs.windows_error_name(2, &errno_value));
    try testing.expectEqual(@as(i32, 2), errno_value);
    try testing.expectEqualStrings("EEXIST", node_fs.windows_error_name(183, &errno_value));
    try testing.expectEqualStrings("ENOTDIR", node_fs.windows_error_name(267, &errno_value));
    try testing.expectEqualStrings("ENOENT", node_fs.windows_error_name(123, &errno_value));
    try testing.expectEqualStrings("ENOTSUP", node_fs.windows_error_name(50, &errno_value));
    try testing.expectEqualStrings("EISDIR", node_fs.windows_error_name(1, &errno_value));
    try testing.expectEqualStrings("EXDEV", node_fs.windows_error_name(17, &errno_value));
    try testing.expectEqualStrings("ENOTEMPTY", node_fs.windows_error_name(145, &errno_value));
    try testing.expectEqual(@as(i32, 41), errno_value);
    try testing.expectEqualStrings("UNKNOWN", node_fs.windows_error_name(9999, &errno_value));
}

test "flag numbers read in the running system's values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    const read_write = node_fs.flags_of_number(rt, 2 | 64 | 512);
    try testing.expect(read_write.bits & platform_module.file_open_read != 0);
    try testing.expect(read_write.bits & platform_module.file_open_write != 0);
    try testing.expect(read_write.bits & platform_module.file_open_create != 0);
    try testing.expect(read_write.bits & platform_module.file_open_truncate != 0);
    const append = node_fs.flags_of_number(rt, 1 | 1024);
    try testing.expect(append.bits & platform_module.file_open_append != 0);
    try testing.expect(append.bits & platform_module.file_open_read == 0);
    const linux_sync = node_fs.flags_of_number(rt, 1 | 1052672);
    try testing.expect(linux_sync.bits & platform_module.file_open_sync != 0);
    try testing.expect(linux_sync.bits & platform_module.file_open_datasync != 0);
    rt.platform.os = .macos;
    const macos_sync = node_fs.flags_of_number(rt, 1 | 128);
    try testing.expect(macos_sync.bits & platform_module.file_open_sync != 0);
    try testing.expect(macos_sync.bits & platform_module.file_open_datasync == 0);
    const macos_datasync = node_fs.flags_of_number(rt, 1 | 4194304);
    try testing.expect(macos_datasync.bits & platform_module.file_open_datasync != 0);
    try testing.expect(macos_datasync.bits & platform_module.file_open_sync == 0);
    rt.platform.os = .windows;
    const windows_create = node_fs.flags_of_number(rt, 1 | 256 | 512);
    try testing.expect(windows_create.bits & platform_module.file_open_write != 0);
    try testing.expect(windows_create.bits & platform_module.file_open_create != 0);
    try testing.expect(windows_create.bits & platform_module.file_open_truncate != 0);
    try testing.expect(windows_create.bits & platform_module.file_open_sync == 0);
    rt.platform.os = .linux;
}

test "constants differ by system where the systems differ" {
    const linux = node_fs.constants_for(.linux);
    const macos = node_fs.constants_for(.macos);
    const windows = node_fs.constants_for(.windows);
    try testing.expectEqual(@as(i64, 64), linux.o_creat);
    try testing.expectEqual(@as(i64, 512), macos.o_creat);
    try testing.expectEqual(@as(i64, 256), windows.o_creat);
    try testing.expectEqual(@as(i64, 65536), linux.o_directory);
}

test "path joining and parents follow the separator" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    const gpa = runtime_state.system_allocator(rt);
    var joined = node_fs.join_path_bytes(rt, "/tmp/folder", "note.txt");
    defer joined.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder/note.txt", joined.items);
    var joined_slash = node_fs.join_path_bytes(rt, "/tmp/folder/", "note.txt");
    defer joined_slash.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder/note.txt", joined_slash.items);
    var parent = node_fs.parent_path_bytes(rt, "/tmp/folder/note.txt");
    defer parent.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder", parent.items);
    var root_parent = node_fs.parent_path_bytes(rt, "/note.txt");
    defer root_parent.deinit(gpa);
    try testing.expectEqualStrings("/", root_parent.items);
    var no_parent = node_fs.parent_path_bytes(rt, "note.txt");
    defer no_parent.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), no_parent.items.len);
    var glob_result = node_fs.glob_result_path(rt, "sub/deep/note.txt");
    defer glob_result.deinit(gpa);
    try testing.expectEqualStrings("sub/deep/note.txt", glob_result.items);
    try testing.expectEqualStrings(
        "note.txt",
        node_fs.watch_filename(rt, "/tmp/folder/note.txt"),
    );
    try testing.expectEqualStrings(
        "folder\\note.txt",
        node_fs.watch_filename(rt, "/tmp/folder\\note.txt"),
    );
    rt.platform.os = .windows;
    var windows_glob_result = node_fs.glob_result_path(rt, "sub/deep/note.txt");
    defer windows_glob_result.deinit(gpa);
    try testing.expectEqualStrings("sub\\deep\\note.txt", windows_glob_result.items);
    try testing.expectEqualStrings(
        "note.txt",
        node_fs.watch_filename(rt, "C:\\folder\\note.txt"),
    );
    try testing.expectEqualStrings(
        "note.txt",
        node_fs.watch_filename(rt, "folder/note.txt"),
    );
    rt.platform.os = .linux;
}

test "export names hold node order without exists" {
    try testing.expectEqualStrings("appendFile", node_fs.export_names[0]);
    try testing.expectEqualStrings("promises", node_fs.export_names[node_fs.export_names.len - 1]);
    for (node_fs.export_names) |name| {
        try testing.expect(!std.mem.eql(u8, name, "exists"));
    }
    try testing.expectEqualStrings("access", node_fs.promises_export_names[0]);
    try testing.expectEqualStrings(
        "constants",
        node_fs.promises_export_names[node_fs.promises_export_names.len - 1],
    );
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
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
// Checks that `value` is a number above zero.
//
fn expect_positive(value: Value) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expect(value_module.to_number_unchecked(value) > 0);
}

//
// Returns the Latin-1 text of a string value, failing when it is not one. The
// slice points into the string, so a caller copies it before allocating more
// values when it keeps it.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

//
// Copies the Latin-1 text of `value` into `buffer` and returns the copy.
//
fn copy_text(rt: *Runtime, value: Value, buffer: []u8) ![]u8 {
    return std.fmt.bufPrint(buffer, "{s}", .{try text_of(rt, value)});
}

//
// Calls method `name` of `target` with `arguments`, failing when it throws.
//
fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls method `name` of `target` and gives the outcome, value or thrown, for
// the error checks.
//
fn call_outcome(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, arguments));
}

//
// Checks that `outcome` threw an error named `name` with code `code`, and
// returns the thrown value. A null code leaves the code unchecked.
//
fn expect_error(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
) !Value {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), name);
            if (code) |expected| {
                try expect_text(rt, try property(rt, thrown, "code"), expected);
            }
            try testing.expect(value_module.is_string(try property(rt, thrown, "message")));
            return thrown;
        },
    }
}

//
// Checks that `outcome` threw node's system error with code `code` and
// syscall `syscall`: name Error, a negative errno, and a message naming the
// code. Returns the thrown value.
//
fn expect_system_error(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    code: []const u8,
    syscall: []const u8,
) !Value {
    const thrown = try expect_error(rt, outcome, "Error", code);
    try expect_text(rt, try property(rt, thrown, "syscall"), syscall);
    const errno_value = try property(rt, thrown, "errno");
    try testing.expect(value_module.is_number(errno_value));
    try testing.expect(value_module.to_number_unchecked(errno_value) < 0);
    const message = try text_of(rt, try property(rt, thrown, "message"));
    try testing.expect(std.mem.startsWith(u8, message, code));
    return thrown;
}

//
// One named option for make_options.
//
const Option = struct {
    name: []const u8,
    value: Value,
};

//
// Makes an options object holding the named values given.
//
fn make_options(rt: *Runtime, options: []const Option) Value {
    const made = object.create_plain_object(rt);
    for (options) |option| {
        node_shared.define_data(
            rt,
            made,
            option.name,
            option.value,
            property_table.attribute.default_data,
        );
    }
    return made;
}

//
// Returns an array value holding `values`.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

//
// Returns element `index` of array `list`.
//
fn element(rt: *Runtime, list: Value, index: u64) !Value {
    return object.get_property(rt, list, object.index_key(@intCast(index)));
}

//
// Returns the own enumerable string keys of `target` in Object.keys order.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    return node_shared.call_method(rt, object_global, "keys", &.{target});
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys
// order, are `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = try keys_of(rt, target);
    try testing.expectEqual(@as(u64, expected.len), array.length_of(keys));
    for (expected, 0..) |name, index| {
        try expect_text(rt, try element(rt, keys, index), name);
    }
}

//
// Checks that array `list` holds exactly the strings `expected`, in any
// order, as directory readings give entries in the system's order.
//
fn expect_text_set(rt: *Runtime, list: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, expected.len), array.length_of(list));
    for (expected) |wanted| {
        var found = false;
        var index: u64 = 0;
        while (index < expected.len) : (index += 1) {
            const held = try element(rt, list, index);
            if (value_module.is_string(held) and string.equals_latin1(rt, held, wanted)) {
                found = true;
            }
        }
        try testing.expect(found);
    }
}

//
// Checks that array `list` holds the string `wanted` among its elements.
//
fn expect_text_present(rt: *Runtime, list: Value, wanted: []const u8) !void {
    const count = array.length_of(list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const held = try element(rt, list, index);
        if (value_module.is_string(held) and string.equals_latin1(rt, held, wanted)) {
            return;
        }
    }
    return error.TestUnexpectedResult;
}

//
// Returns the path of a temporary folder under .zig-cache, written into
// `buffer`, for the folder `temporary` the testing harness made there.
//
fn base_path(temporary: *std.testing.TmpDir, buffer: []u8) ![]u8 {
    return std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
}

//
// Returns the string value of `suffix` under folder `base`, joined with a
// slash. An empty suffix gives the folder itself.
//
fn path_in(rt: *Runtime, base: []const u8, suffix: []const u8) Value {
    var buffer: [1024]u8 = undefined;
    if (suffix.len == 0) {
        return text(rt, base);
    }
    const path = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ base, suffix }) catch unreachable;
    return text(rt, path);
}

//
// Returns a Buffer holding the Latin-1 text `bytes`, through Buffer.from.
//
fn buffer_of(rt: *Runtime, buffer: Value, bytes: []const u8) !Value {
    return call(rt, buffer, "from", &.{ text(rt, bytes), text(rt, "latin1") });
}

//
// Returns a Buffer of `size` zero bytes, through Buffer.alloc.
//
fn buffer_alloc(rt: *Runtime, buffer: Value, size: f64) !Value {
    return call(rt, buffer, "alloc", &.{number(size)});
}

//
// Checks that `value` is a Buffer holding the Latin-1 text `expected`.
//
fn expect_buffer_text(rt: *Runtime, buffer: Value, value: Value, expected: []const u8) !void {
    const is_buffer = try call(rt, buffer, "isBuffer", &.{value});
    try testing.expectEqual(true_value, is_buffer);
    const made = try call(rt, value, "toString", &.{text(rt, "latin1")});
    try expect_text(rt, made, expected);
}

//
// Checks that `value` has `constructor` in its prototype chain, as
// `value instanceof constructor` gives.
//
fn expect_instance(rt: *Runtime, value: Value, constructor: Value) !void {
    const wanted = try property(rt, constructor, "prototype");
    var current = try object.get_prototype_of(rt, value);
    while (current != null_value) {
        if (current == wanted) {
            return;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return error.TestUnexpectedResult;
}

//
// Returns a Date value for `milliseconds` since the epoch.
//
fn date_of(rt: *Runtime, milliseconds: f64) !Value {
    const constructor = test_runtime.lookup(rt, "Date");
    return function.construct(rt, constructor, &.{number(milliseconds)}, constructor);
}

//
// Records a callback or event call in the held state: the call count, the
// argument count, `this`, the first four arguments, and every string first
// argument joined onto the held text, as stream data arrives.
//
fn record_body(rt: *Runtime, native: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(native);
    const calls = try node_shared.state_get(rt, held, "calls");
    const count = value_module.to_number_unchecked(calls) + 1;
    node_shared.state_set(rt, held, "calls", number(count));
    node_shared.state_set(rt, held, "argc", number(@floatFromInt(native.arguments.len)));
    node_shared.state_set(rt, held, "this", native.this);
    const names = [_][]const u8{ "arg0", "arg1", "arg2", "arg3" };
    for (names, 0..) |name, index| {
        node_shared.state_set(rt, held, name, define.argument(native, index));
    }
    const first = define.argument(native, 0);
    if (value_module.is_string(first)) {
        const held_text = try node_shared.state_get(rt, held, "text");
        const combined = try string.concat(rt, held_text, first);
        node_shared.state_set(rt, held, "text", combined);
    }
    return undefined_value;
}

//
// Makes the held state a recorder writes, with no calls recorded yet.
//
fn make_held(rt: *Runtime) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", number(0));
    node_shared.state_set(rt, held, "argc", number(0));
    node_shared.state_set(rt, held, "this", undefined_value);
    node_shared.state_set(rt, held, "arg0", undefined_value);
    node_shared.state_set(rt, held, "arg1", undefined_value);
    node_shared.state_set(rt, held, "arg2", undefined_value);
    node_shared.state_set(rt, held, "arg3", undefined_value);
    node_shared.state_set(rt, held, "text", text(rt, ""));
    return held;
}

//
// Makes a recorder function writing into held state `held`.
//
fn recorder(rt: *Runtime, held: Value) Value {
    return node_shared.make_plain_function(rt, record_body, "recorder", 3, held);
}

//
// Returns a value a recorder held under `name`.
//
fn held_value(rt: *Runtime, held: Value, name: []const u8) !Value {
    return node_shared.state_get(rt, held, name);
}

//
// Checks that a recorder was called once with a null error first argument,
// as a callback form calls back on success.
//
fn expect_callback_ok(rt: *Runtime, held: Value) !void {
    try expect_number(try held_value(rt, held, "calls"), 1);
    try testing.expectEqual(null_value, try held_value(rt, held, "arg0"));
}

//
// Checks that a recorder was called once with an error holding code `code`
// as its first argument, as a callback form calls back on failure.
//
fn expect_callback_error(rt: *Runtime, held: Value, code: []const u8) !Value {
    try expect_number(try held_value(rt, held, "calls"), 1);
    const error_value = try held_value(rt, held, "arg0");
    try testing.expect(value_module.is_object(error_value));
    try expect_text(rt, try property(rt, error_value, "code"), code);
    return error_value;
}

//
// Records a promise fulfilment in the held state.
//
fn record_fulfilled(rt: *Runtime, native: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(native);
    node_shared.state_set(rt, held, "settled", text(rt, "fulfilled"));
    node_shared.state_set(rt, held, "value", define.argument(native, 0));
    return undefined_value;
}

//
// Records a promise rejection in the held state.
//
fn record_rejected(rt: *Runtime, native: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(native);
    node_shared.state_set(rt, held, "settled", text(rt, "rejected"));
    node_shared.state_set(rt, held, "value", define.argument(native, 0));
    return undefined_value;
}

//
// Attaches recording reactions to `promise_value` and returns the held state
// they write, so a test can queue several promises, run the loop once, and
// then read each outcome.
//
fn track_promise(rt: *Runtime, promise_value: Value) !Value {
    try testing.expect(value_module.is_object(promise_value));
    const then = try property(rt, promise_value, "then");
    try testing.expect(object.is_callable(then));
    const held = make_held(rt);
    node_shared.state_set(rt, held, "settled", text(rt, "pending"));
    node_shared.state_set(rt, held, "value", undefined_value);
    const on_fulfilled = node_shared.make_plain_function(rt, record_fulfilled, "", 1, held);
    const on_rejected = node_shared.make_plain_function(rt, record_rejected, "", 1, held);
    _ = try call(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
    return held;
}

//
// Runs the event loop to completion, failing when a callback throws or a
// rejection goes unhandled.
//
fn run_loop(rt: *Runtime) !void {
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_event_loop(rt));
}

//
// Waits for `promise_value` by running the event loop, and gives its outcome
// as a value or a thrown rejection reason.
//
fn await_promise(rt: *Runtime, promise_value: Value) !test_runtime.Outcome {
    const held = try track_promise(rt, promise_value);
    try run_loop(rt);
    return tracked_outcome(rt, held);
}

//
// Gives the outcome a tracked promise settled with, failing when it is still
// pending after the loop ran.
//
fn tracked_outcome(rt: *Runtime, held: Value) !test_runtime.Outcome {
    const settled = try held_value(rt, held, "settled");
    const value = try held_value(rt, held, "value");
    if (string.equals_latin1(rt, settled, "fulfilled")) {
        return .{ .value = value };
    }
    if (string.equals_latin1(rt, settled, "rejected")) {
        return .{ .thrown = value };
    }
    return error.TestUnexpectedResult;
}

//
// Checks that a tracked promise fulfilled, and returns its value.
//
fn expect_fulfilled(rt: *Runtime, held: Value) !Value {
    switch (try tracked_outcome(rt, held)) {
        .value => |value| return value,
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks that a tracked promise rejected with code `code`, and returns the
// reason.
//
fn expect_rejected(rt: *Runtime, held: Value, code: []const u8) !Value {
    switch (try tracked_outcome(rt, held)) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), code);
            return thrown;
        },
    }
}

//
// Awaits a promise whose value does not matter, failing the test when it
// rejects instead of fulfilling.
//
fn expect_resolved(rt: *Runtime, promise: Value) !void {
    switch (try await_promise(rt, promise)) {
        .value => {},
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Runs one bounded turn of the loop for watcher tests: due timers, queued
// immediates and microtasks, then a short sleep, so a polling watcher gets
// its next turn without the loop waiting on its timer for good.
//
fn pump_once(rt: *Runtime) !void {
    const now = event_loop.update_loop_time(rt);
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_timers(rt, now));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_immediates(rt));
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    platform_module.sleep_nanoseconds(&rt.platform, 2 * std.time.ns_per_ms);
}

//
// Checks the module objects themselves: key order, named exports, function
// names and lengths, the classes, the constants, and the identities node
// gives between node:fs, node:fs/promises and node:buffer.
//
test "the fs objects hold node's exports in node's order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const promises = modules.export_of("node:fs/promises", "default");
    try testing.expect(value_module.is_object(fs));
    try testing.expect(value_module.is_object(promises));
    try expect_keys(rt, fs, &node_fs.export_names);
    try expect_keys(rt, promises, &node_fs.promises_export_names);
    for (node_fs.export_names) |name| {
        const named = modules.export_of("node:fs", name);
        try testing.expectEqual(named, try property(rt, fs, name));
    }
    for (node_fs.promises_export_names) |name| {
        const named = modules.export_of("node:fs/promises", name);
        try testing.expectEqual(named, try property(rt, promises, name));
    }
    try testing.expectEqual(promises, try property(rt, fs, "promises"));
    const constants = try property(rt, fs, "constants");
    try testing.expectEqual(constants, try property(rt, promises, "constants"));
    const buffer_default = modules.export_of("node:buffer", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    try testing.expectEqual(buffer, try property(rt, buffer_default, "Buffer"));
    try testing.expect(object.is_callable(try property(rt, buffer, "from")));
    // fs.exists is left out because node deprecates it, so the object holds no
    // such property and the named exports hold no such name either.
    try testing.expectEqual(undefined_value, try property(rt, fs, "exists"));
    // Every table function is callable with node's name and length, on both
    // objects. lchmod and lchmodSync are undefined away from macOS, as node
    // gives them there, and callable on macOS.
    for (node_fs.fs_functions) |entry| {
        const held = try property(rt, fs, entry.name);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), entry.name);
        try expect_number(try property(rt, held, "length"), @floatFromInt(entry.length));
    }
    for (node_fs.promises_functions) |entry| {
        const held = try property(rt, promises, entry.name);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), entry.name);
        try expect_number(try property(rt, held, "length"), @floatFromInt(entry.length));
    }
    const special = [_]struct { []const u8, f64 }{
        .{ "createReadStream", 2 }, .{ "createWriteStream", 2 },
        .{ "existsSync", 1 },       .{ "mkdtempDisposableSync", 2 },
        .{ "unwatchFile", 2 },      .{ "watch", 3 },
        .{ "watchFile", 3 },        .{ "_toUnixTimestamp", 1 },
    };
    for (special) |entry| {
        const held = try property(rt, fs, entry[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), entry[0]);
        try expect_number(try property(rt, held, "length"), entry[1]);
    }
    const promises_special = [_]struct { []const u8, f64 }{
        .{ "open", 3 }, .{ "mkdtempDisposable", 2 }, .{ "watch", 1 }, .{ "glob", 2 },
    };
    for (promises_special) |entry| {
        const held = try property(rt, promises, entry[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), entry[0]);
        try expect_number(try property(rt, held, "length"), entry[1]);
    }
    if (rt.platform.os == .macos) {
        try testing.expect(object.is_callable(try property(rt, fs, "lchmod")));
        try testing.expect(object.is_callable(try property(rt, fs, "lchmodSync")));
        try expect_number(try property(rt, try property(rt, fs, "lchmod"), "length"), 3);
        try expect_number(try property(rt, try property(rt, fs, "lchmodSync"), "length"), 2);
    } else {
        try testing.expectEqual(undefined_value, try property(rt, fs, "lchmod"));
        try testing.expectEqual(undefined_value, try property(rt, fs, "lchmodSync"));
        // The promises form is a function on every system, and calling it
        // rejects with node's not-implemented error away from macOS.
        const lchmod = try property(rt, promises, "lchmod");
        try testing.expect(object.is_callable(lchmod));
    }
    const classes = [_]struct { []const u8, []const u8, f64 }{
        .{ "Dirent", "Dirent", 3 },         .{ "Stats", "deprecated", 18 },
        .{ "ReadStream", "ReadStream", 2 }, .{ "WriteStream", "WriteStream", 2 },
        .{ "Utf8Stream", "Utf8Stream", 0 }, .{ "Dir", "Dir", 3 },
    };
    for (classes) |entry| {
        const held = try property(rt, fs, entry[0]);
        try testing.expect(object.is_callable(held));
        try testing.expect(object.is_constructor(held));
        try expect_text(rt, try property(rt, held, "name"), entry[1]);
        try expect_number(try property(rt, held, "length"), entry[2]);
        const prototype = try property(rt, held, "prototype");
        try testing.expect(value_module.is_object(prototype));
        try testing.expectEqual(held, try property(rt, prototype, "constructor"));
    }
    try testing.expectEqual(
        try property(rt, fs, "ReadStream"),
        try property(rt, fs, "FileReadStream"),
    );
    try testing.expectEqual(
        try property(rt, fs, "WriteStream"),
        try property(rt, fs, "FileWriteStream"),
    );
    const realpath = try property(rt, fs, "realpath");
    const realpath_native = try property(rt, realpath, "native");
    try testing.expect(object.is_callable(realpath_native));
    try expect_text(rt, try property(rt, realpath_native, "name"), "native");
    try expect_number(try property(rt, realpath_native, "length"), 3);
    const realpath_sync = try property(rt, fs, "realpathSync");
    const realpath_sync_native = try property(rt, realpath_sync, "native");
    try testing.expect(object.is_callable(realpath_sync_native));
    try expect_number(try property(rt, realpath_sync_native, "length"), 2);
    // A property of the module object is writable, enumerable and
    // configurable, as an assignment to the object node builds makes it.
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(
        rt,
        fs,
        define.key_of(rt, "readFileSync"),
        &descriptor,
    );
    try testing.expect(found);
    const fields = object.descriptor_field;
    try testing.expect(descriptor.fields & fields.writable != 0);
    try testing.expect(descriptor.fields & fields.enumerable != 0);
    try testing.expect(descriptor.fields & fields.configurable != 0);
    // The constants hold node's names in node's order, with the running
    // system's values for the ones that differ between systems.
    const constant_names = [_][]const u8{
        "UV_FS_SYMLINK_DIR",      "UV_FS_SYMLINK_JUNCTION", "O_RDONLY",
        "O_WRONLY",               "O_RDWR",                 "UV_DIRENT_UNKNOWN",
        "UV_DIRENT_FILE",         "UV_DIRENT_DIR",          "UV_DIRENT_LINK",
        "UV_DIRENT_FIFO",         "UV_DIRENT_SOCKET",       "UV_DIRENT_CHAR",
        "UV_DIRENT_BLOCK",        "S_IFMT",                 "S_IFREG",
        "S_IFDIR",                "S_IFCHR",                "S_IFBLK",
        "S_IFIFO",                "S_IFLNK",                "S_IFSOCK",
        "O_CREAT",                "O_EXCL",                 "UV_FS_O_FILEMAP",
        "UV_FS_O_TEMPORARY",      "UV_FS_O_SHORT_LIVED",    "UV_FS_O_SEQUENTIAL",
        "UV_FS_O_RANDOM",         "O_NOCTTY",               "O_TRUNC",
        "O_APPEND",               "O_DIRECTORY",            "O_NOATIME",
        "O_NOFOLLOW",             "O_SYNC",                 "O_DSYNC",
        "O_DIRECT",               "O_NONBLOCK",             "S_IRWXU",
        "S_IRUSR",                "S_IWUSR",                "S_IXUSR",
        "S_IRWXG",                "S_IRGRP",                "S_IWGRP",
        "S_IXGRP",                "S_IRWXO",                "S_IROTH",
        "S_IWOTH",                "S_IXOTH",                "F_OK",
        "R_OK",                   "W_OK",                   "X_OK",
        "UV_FS_COPYFILE_EXCL",    "COPYFILE_EXCL",          "UV_FS_COPYFILE_FICLONE",
        "COPYFILE_FICLONE",       "UV_FS_COPYFILE_FICLONE_FORCE",
        "COPYFILE_FICLONE_FORCE",
    };
    try expect_keys(rt, constants, &constant_names);
    const fixed = [_]struct { []const u8, f64 }{
        .{ "UV_FS_SYMLINK_DIR", 1 }, .{ "UV_FS_SYMLINK_JUNCTION", 2 },
        .{ "O_RDONLY", 0 },          .{ "O_WRONLY", 1 },
        .{ "O_RDWR", 2 },            .{ "UV_DIRENT_UNKNOWN", 0 },
        .{ "UV_DIRENT_FILE", 1 },    .{ "UV_DIRENT_DIR", 2 },
        .{ "UV_DIRENT_LINK", 3 },    .{ "UV_DIRENT_FIFO", 4 },
        .{ "UV_DIRENT_SOCKET", 5 },  .{ "UV_DIRENT_CHAR", 6 },
        .{ "UV_DIRENT_BLOCK", 7 },   .{ "S_IFMT", 0o170000 },
        .{ "S_IFREG", 0o100000 },    .{ "S_IFDIR", 0o040000 },
        .{ "S_IFCHR", 0o020000 },    .{ "S_IFBLK", 0o060000 },
        .{ "S_IFIFO", 0o010000 },    .{ "S_IFLNK", 0o120000 },
        .{ "S_IFSOCK", 0o140000 },   .{ "S_IRWXU", 0o700 },
        .{ "S_IRUSR", 0o400 },       .{ "S_IWUSR", 0o200 },
        .{ "S_IXUSR", 0o100 },       .{ "S_IRWXG", 0o070 },
        .{ "S_IRGRP", 0o040 },       .{ "S_IWGRP", 0o020 },
        .{ "S_IXGRP", 0o010 },       .{ "S_IRWXO", 0o007 },
        .{ "S_IROTH", 0o004 },       .{ "S_IWOTH", 0o002 },
        .{ "S_IXOTH", 0o001 },       .{ "F_OK", 0 },
        .{ "R_OK", 4 },              .{ "W_OK", 2 },
        .{ "X_OK", 1 },              .{ "COPYFILE_EXCL", 1 },
        .{ "COPYFILE_FICLONE", 2 },  .{ "COPYFILE_FICLONE_FORCE", 4 },
        .{ "UV_FS_COPYFILE_EXCL", 1 },
    };
    for (fixed) |entry| {
        try expect_number(try property(rt, constants, entry[0]), entry[1]);
    }
    const system = node_fs.constants_for(rt.platform.os);
    const varying = [_]struct { []const u8, i64 }{
        .{ "O_CREAT", system.o_creat },         .{ "O_EXCL", system.o_excl },
        .{ "O_NOCTTY", system.o_noctty },       .{ "O_TRUNC", system.o_trunc },
        .{ "O_APPEND", system.o_append },       .{ "O_DIRECTORY", system.o_directory },
        .{ "O_NOATIME", system.o_noatime },     .{ "O_NOFOLLOW", system.o_nofollow },
        .{ "O_SYNC", system.o_sync },           .{ "O_DSYNC", system.o_dsync },
        .{ "O_DIRECT", system.o_direct },       .{ "O_NONBLOCK", system.o_nonblock },
    };
    for (varying) |entry| {
        try expect_number(
            try property(rt, constants, entry[0]),
            @floatFromInt(entry[1]),
        );
    }
    if (rt.platform.os == .linux) {
        try expect_number(try property(rt, constants, "O_CREAT"), 64);
        try expect_number(try property(rt, constants, "O_APPEND"), 1024);
        try expect_number(try property(rt, constants, "O_DIRECTORY"), 65536);
    }
    // _toUnixTimestamp gives a number of seconds as itself and a Date as its
    // seconds.
    const converted = try call(rt, fs, "_toUnixTimestamp", &.{number(1000)});
    try expect_number(converted, 1000);
    const from_date = try call(rt, fs, "_toUnixTimestamp", &.{try date_of(rt, 1500)});
    try expect_number(from_date, 1.5);
    const from_epoch = try call(rt, fs, "_toUnixTimestamp", &.{try date_of(rt, 0)});
    try expect_number(from_epoch, 0);
}

//
// Checks the synchronous writing and reading operations on a temporary
// folder: writeFileSync, appendFileSync, readFileSync in its encodings,
// existsSync, accessSync, statSync of the file made, and the descriptor and
// Buffer and URL path forms.
//
test "sync writing and reading round trip through a file" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "note.txt");
    const missing = path_in(rt, base, "missing.txt");
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{file}));
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "writeFileSync", &.{ file, text(rt, "first line\n") }),
    );
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{file}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{missing}));
    const first_read = try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") });
    try expect_text(rt, first_read, "first line\n");
    const raw = try call(rt, fs, "readFileSync", &.{file});
    try expect_buffer_text(rt, buffer, raw, "first line\n");
    try expect_number(try property(rt, raw, "length"), 11);
    const raw_buffer = try call(
        rt,
        fs,
        "readFileSync",
        &.{ file, make_options(rt, &.{.{ .name = "encoding", .value = text(rt, "buffer") }}) },
    );
    try expect_buffer_text(rt, buffer, raw_buffer, "first line\n");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "appendFileSync", &.{ file, text(rt, "second line\n") }),
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "first line\nsecond line\n",
    );
    // Encodings convert both ways: hex and base64 writing, latin1 and
    // utf16le reading of known bytes.
    const encoded = path_in(rt, base, "encoded.txt");
    _ = try call(
        rt,
        fs,
        "writeFileSync",
        &.{ encoded, text(rt, "68656c6c6f"), text(rt, "hex") },
    );
    try expect_text(rt, try call(rt, fs, "readFileSync", &.{ encoded, text(rt, "utf8") }), "hello");
    const hex_read = try call(rt, fs, "readFileSync", &.{ encoded, text(rt, "hex") });
    try expect_text(rt, hex_read, "68656c6c6f");
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ encoded, text(rt, "base64") }),
        "aGVsbG8=",
    );
    _ = try call(
        rt,
        fs,
        "writeFileSync",
        &.{ encoded, text(rt, "aGVsbG8="), make_options(rt, &.{
            .{ .name = "encoding", .value = text(rt, "base64") },
        }) },
    );
    try expect_text(rt, try call(rt, fs, "readFileSync", &.{ encoded, text(rt, "utf8") }), "hello");
    const wide = path_in(rt, base, "wide.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ wide, text(rt, "hi"), text(rt, "utf16le") });
    try expect_number(
        try property(rt, try call(rt, fs, "statSync", &.{wide}), "size"),
        4,
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ wide, text(rt, "utf16le") }),
        "hi",
    );
    // A Buffer, a Uint8Array and an iterable of chunks are file data too.
    const binary = path_in(rt, base, "binary.bin");
    _ = try call(rt, fs, "writeFileSync", &.{ binary, try buffer_of(rt, buffer, "abc") });
    const view_constructor = test_runtime.lookup(rt, "Uint8Array");
    const view = try function.construct(
        rt,
        view_constructor,
        &.{array_of(rt, &.{ number(100), number(101), number(102) })},
        view_constructor,
    );
    _ = try call(rt, fs, "appendFileSync", &.{ binary, view });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ binary, text(rt, "latin1") }),
        "abcdef",
    );
    const chunks = array_of(rt, &.{ text(rt, "one "), text(rt, "two") });
    _ = try call(rt, fs, "writeFileSync", &.{ binary, chunks });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ binary, text(rt, "utf8") }),
        "one two",
    );
    // The flag and mode options: wx refuses an existing file, a flush write
    // still writes, and a mode option is accepted.
    const exclusive = call_outcome(rt, fs, "writeFileSync", &.{
        file,
        text(rt, "again"),
        make_options(rt, &.{.{ .name = "flag", .value = text(rt, "wx") } }),
    });
    _ = try expect_system_error(rt, exclusive, "EEXIST", "open");
    _ = try call(rt, fs, "writeFileSync", &.{
        binary,
        text(rt, "flushed"),
        make_options(rt, &.{
            .{ .name = "flush", .value = true_value },
            .{ .name = "mode", .value = number(0o600) },
        }),
    });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ binary, text(rt, "utf8") }),
        "flushed",
    );
    // accessSync gives undefined for the modes the file allows and throws
    // for a missing file. The constants name the modes.
    const constants = try property(rt, fs, "constants");
    try testing.expectEqual(undefined_value, try call(rt, fs, "accessSync", &.{file}));
    const read_mode = try property(rt, constants, "R_OK");
    const write_mode = try property(rt, constants, "W_OK");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "accessSync", &.{ file, read_mode }),
    );
    const both = number(value_module.to_number_unchecked(read_mode) +
        value_module.to_number_unchecked(write_mode));
    try testing.expectEqual(undefined_value, try call(rt, fs, "accessSync", &.{ file, both }));
    const no_access = call_outcome(rt, fs, "accessSync", &.{missing});
    const access_error = try expect_system_error(rt, no_access, "ENOENT", "access");
    try testing.expectEqual(missing, try property(rt, access_error, "path"));
    if (rt.platform.os != .windows) {
        const execute_mode = try property(rt, constants, "X_OK");
        const denied = call_outcome(rt, fs, "accessSync", &.{ file, execute_mode });
        _ = try expect_system_error(rt, denied, "EACCES", "access");
    }
    // A Buffer path and a file URL path name the same file, and existsSync
    // gives false for values that are no path at all.
    var file_buffer: [1024]u8 = undefined;
    const file_text = try std.fmt.bufPrint(&file_buffer, "{s}/note.txt", .{base});
    const buffer_path = try buffer_of(rt, buffer, file_text);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ buffer_path, text(rt, "utf8") }),
        "first line\nsecond line\n",
    );
    const url_module = modules.export_of("node:url", "default");
    const real_file = try call(rt, fs, "realpathSync", &.{file});
    const file_url = try call(rt, url_module, "pathToFileURL", &.{real_file});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file_url, text(rt, "utf8") }),
        "first line\nsecond line\n",
    );
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{file_url}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{number(123)}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{null_value}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{undefined_value}));
    // The descriptor forms of readFileSync, writeFileSync and appendFileSync
    // work at the descriptor's position.
    const fd = try call(rt, fs, "openSync", &.{ binary, text(rt, "r+") });
    try testing.expect(value_module.is_number(fd));
    try testing.expect(value_module.to_number_unchecked(fd) >= 0);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ fd, text(rt, "utf8") }),
        "flushed",
    );
    _ = try call(rt, fs, "writeFileSync", &.{ fd, text(rt, "!") });
    _ = try call(rt, fs, "appendFileSync", &.{ fd, text(rt, "?") });
    try testing.expectEqual(undefined_value, try call(rt, fs, "closeSync", &.{fd}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ binary, text(rt, "utf8") }),
        "flushed!?",
    );
    // Reading a folder and reading a missing file throw node's errors.
    const folder_read = call_outcome(rt, fs, "readFileSync", &.{text(rt, base)});
    _ = try expect_system_error(rt, folder_read, "EISDIR", "read");
    const missing_read = call_outcome(rt, fs, "readFileSync", &.{ missing, text(rt, "utf8") });
    const missing_error = try expect_system_error(rt, missing_read, "ENOENT", "open");
    try testing.expectEqual(missing, try property(rt, missing_error, "path"));
    var message_buffer: [1200]u8 = undefined;
    const wanted_message = try std.fmt.bufPrint(
        &message_buffer,
        "ENOENT: no such file or directory, open '{s}/missing.txt'",
        .{base},
    );
    try expect_text(rt, try property(rt, missing_error, "message"), wanted_message);
}

//
// Checks mkdirSync in its forms, readdirSync with names, Dirents, recursive
// readings and buffer names, and opendirSync with the Dir it gives.
//
test "sync folders list their entries and open as a Dir" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const folder = path_in(rt, base, "folder");
    try testing.expectEqual(undefined_value, try call(rt, fs, "mkdirSync", &.{folder}));
    const again = call_outcome(rt, fs, "mkdirSync", &.{folder});
    _ = try expect_system_error(rt, again, "EEXIST", "mkdir");
    const nested = path_in(rt, base, "a/b/c");
    const no_parent = call_outcome(rt, fs, "mkdirSync", &.{nested});
    _ = try expect_system_error(rt, no_parent, "ENOENT", "mkdir");
    const recursive = make_options(rt, &.{.{ .name = "recursive", .value = true_value }});
    const first_made = try call(rt, fs, "mkdirSync", &.{ nested, recursive });
    var first_buffer: [1024]u8 = undefined;
    const first_text = try std.fmt.bufPrint(&first_buffer, "{s}/a", .{base});
    try expect_text(rt, first_made, first_text);
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "mkdirSync", &.{ nested, recursive }),
    );
    const file = path_in(rt, base, "folder/note.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "note") });
    const file_recursive = call_outcome(rt, fs, "mkdirSync", &.{ file, recursive });
    _ = try expect_system_error(rt, file_recursive, "EEXIST", "mkdir");
    // A mode argument, as a number and in the options, is accepted.
    const moded = path_in(rt, base, "moded");
    _ = try call(rt, fs, "mkdirSync", &.{ moded, number(0o750) });
    if (rt.platform.os != .windows) {
        const mode = try property(rt, try call(rt, fs, "statSync", &.{moded}), "mode");
        const bits = @as(i64, @intFromFloat(value_module.to_number_unchecked(mode))) & 0o777;
        try testing.expectEqual(@as(i64, 0o750), bits);
    }
    _ = try call(rt, fs, "rmdirSync", &.{moded});
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{moded}));
    const inner = path_in(rt, base, "folder/inner");
    _ = try call(rt, fs, "mkdirSync", &.{
        inner,
        make_options(rt, &.{.{ .name = "mode", .value = number(0o755) } }),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, base, "folder/inner/deep.txt"),
        text(rt, "deep"),
    });
    const names = try call(rt, fs, "readdirSync", &.{folder});
    try expect_text_set(rt, names, &.{ "note.txt", "inner" });
    const recursive_names = try call(rt, fs, "readdirSync", &.{ folder, recursive });
    try testing.expectEqual(@as(u64, 3), array.length_of(recursive_names));
    try expect_text_present(rt, recursive_names, "note.txt");
    try expect_text_present(rt, recursive_names, "inner");
    if (rt.platform.os == .windows) {
        try expect_text_present(rt, recursive_names, "inner\\deep.txt");
    } else {
        try expect_text_present(rt, recursive_names, "inner/deep.txt");
    }
    const buffer_names = try call(rt, fs, "readdirSync", &.{ folder, text(rt, "buffer") });
    try testing.expectEqual(@as(u64, 2), array.length_of(buffer_names));
    var index: u64 = 0;
    while (index < 2) : (index += 1) {
        const entry = try element(rt, buffer_names, index);
        try testing.expectEqual(true_value, try call(rt, buffer, "isBuffer", &.{entry}));
    }
    // Dirents carry the name and parent path and answer the kind checks.
    const dirents = try call(rt, fs, "readdirSync", &.{
        folder,
        make_options(rt, &.{.{ .name = "withFileTypes", .value = true_value }}),
    });
    try testing.expectEqual(@as(u64, 2), array.length_of(dirents));
    const dirent_class = try property(rt, fs, "Dirent");
    index = 0;
    var saw_file = false;
    var saw_folder = false;
    while (index < 2) : (index += 1) {
        const entry = try element(rt, dirents, index);
        try expect_instance(rt, entry, dirent_class);
        try expect_keys(rt, entry, &.{ "name", "parentPath" });
        try expect_text(rt, try property(rt, entry, "parentPath"), try text_of(rt, folder));
        const name = try text_of(rt, try property(rt, entry, "name"));
        if (std.mem.eql(u8, name, "note.txt")) {
            saw_file = true;
            try testing.expectEqual(true_value, try call(rt, entry, "isFile", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isDirectory", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isSymbolicLink", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isBlockDevice", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isCharacterDevice", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isFIFO", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isSocket", &.{}));
        } else {
            try testing.expectEqualStrings("inner", name);
            saw_folder = true;
            try testing.expectEqual(true_value, try call(rt, entry, "isDirectory", &.{}));
            try testing.expectEqual(false_value, try call(rt, entry, "isFile", &.{}));
        }
    }
    try testing.expect(saw_file and saw_folder);
    const file_listing = call_outcome(rt, fs, "readdirSync", &.{file});
    _ = try expect_error(rt, file_listing, "Error", "ENOTDIR");
    const missing_listing = call_outcome(rt, fs, "readdirSync", &.{path_in(rt, base, "no")});
    _ = try expect_error(rt, missing_listing, "Error", "ENOENT");
    // opendirSync gives a Dir reading the same entries one at a time, then
    // null, and closing twice throws.
    const dir = try call(rt, fs, "opendirSync", &.{folder});
    try expect_instance(rt, dir, try property(rt, fs, "Dir"));
    try expect_text(rt, try property(rt, dir, "path"), try text_of(rt, folder));
    var read_names: [2]Value = undefined;
    var read_count: u64 = 0;
    while (read_count < 2) : (read_count += 1) {
        const entry = try call(rt, dir, "readSync", &.{});
        try expect_instance(rt, entry, dirent_class);
        read_names[read_count] = try property(rt, entry, "name");
    }
    const read_list = array_of(rt, &read_names);
    try expect_text_set(rt, read_list, &.{ "note.txt", "inner" });
    try testing.expectEqual(null_value, try call(rt, dir, "readSync", &.{}));
    try testing.expectEqual(undefined_value, try call(rt, dir, "closeSync", &.{}));
    const close_again = call_outcome(rt, dir, "closeSync", &.{});
    _ = try expect_error(rt, close_again, "Error", null);
    // The promise and callback readings of a Dir, and its entries iterator.
    const dir_two = try call(rt, fs, "opendirSync", &.{folder});
    const first_entry = switch (try await_promise(rt, try call(rt, dir_two, "read", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_instance(rt, first_entry, dirent_class);
    const held = make_held(rt);
    try testing.expectEqual(
        undefined_value,
        try call(rt, dir_two, "read", &.{recorder(rt, held)}),
    );
    try run_loop(rt);
    try expect_callback_ok(rt, held);
    try expect_instance(rt, try held_value(rt, held, "arg1"), dirent_class);
    const close_held = make_held(rt);
    _ = try call(rt, dir_two, "close", &.{recorder(rt, close_held)});
    try run_loop(rt);
    try expect_callback_ok(rt, close_held);
    const dir_three = try call(rt, fs, "opendirSync", &.{folder});
    const entries = try call(rt, dir_three, "entries", &.{});
    const async_iterator = runtime_state.well_known_symbol(rt, .async_iterator);
    const self_method = try object.get_property(rt, entries, async_iterator);
    try testing.expect(object.is_callable(self_method));
    const self = try function.call(rt, self_method, entries, &.{});
    try testing.expectEqual(entries, self);
    var entry_count: u64 = 0;
    while (true) {
        const step = switch (try await_promise(rt, try call(rt, entries, "next", &.{}))) {
            .value => |value| value,
            .thrown => return error.TestUnexpectedThrow,
        };
        if ((try property(rt, step, "done")) == true_value) {
            try testing.expectEqual(undefined_value, try property(rt, step, "value"));
            break;
        }
        try expect_instance(rt, try property(rt, step, "value"), dirent_class);
        entry_count += 1;
        try testing.expect(entry_count <= 2);
    }
    try testing.expectEqual(@as(u64, 2), entry_count);
    try expect_resolved(rt, try call(rt, dir_three, "close", &.{}));
    const open_file_dir = call_outcome(rt, fs, "opendirSync", &.{file});
    _ = try expect_system_error(rt, open_file_dir, "ENOTDIR", "opendir");
    // rmdirSync removes an empty folder and refuses a full one and a file.
    const full = call_outcome(rt, fs, "rmdirSync", &.{folder});
    const full_error = try expect_error(rt, full, "Error", null);
    const full_code = try text_of(rt, try property(rt, full_error, "code"));
    try testing.expect(std.mem.eql(u8, full_code, "ENOTEMPTY") or
        std.mem.eql(u8, full_code, "EEXIST"));
    const file_rmdir = call_outcome(rt, fs, "rmdirSync", &.{file});
    _ = try expect_system_error(rt, file_rmdir, "ENOTDIR", "rmdir");
    _ = try call(rt, fs, "rmSync", &.{ folder, recursive });
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{folder}));
}

//
// Checks renameSync, copyFileSync, cpSync, linkSync, symlinkSync,
// readlinkSync and realpathSync, with the errors each gives.
//
test "sync renaming, copying and linking move files" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const real_base_value = try call(rt, fs, "realpathSync", &.{text(rt, base)});
    var real_buffer: [1024]u8 = undefined;
    const real_base = try copy_text(rt, real_base_value, &real_buffer);
    const source = path_in(rt, real_base, "source.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ source, text(rt, "payload") });
    const renamed = path_in(rt, real_base, "renamed.txt");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "renameSync", &.{ source, renamed }),
    );
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{source}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ renamed, text(rt, "utf8") }),
        "payload",
    );
    const rename_missing = call_outcome(rt, fs, "renameSync", &.{
        path_in(rt, real_base, "missing.txt"),
        path_in(rt, real_base, "other.txt"),
    });
    const rename_error = try expect_system_error(rt, rename_missing, "ENOENT", "rename");
    try expect_text(
        rt,
        try property(rt, rename_error, "dest"),
        try text_of(rt, path_in(rt, real_base, "other.txt")),
    );
    // Renaming over an existing file replaces it.
    const victim = path_in(rt, real_base, "victim.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ victim, text(rt, "old") });
    _ = try call(rt, fs, "renameSync", &.{ renamed, victim });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ victim, text(rt, "utf8") }),
        "payload",
    );
    // copyFileSync copies bytes and mode, refuses with COPYFILE_EXCL when
    // the destination exists, and accepts the clone flags.
    const copy = path_in(rt, real_base, "copy.txt");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "copyFileSync", &.{ victim, copy }),
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ copy, text(rt, "utf8") }),
        "payload",
    );
    const constants = try property(rt, fs, "constants");
    const excl = try property(rt, constants, "COPYFILE_EXCL");
    const copy_excl = call_outcome(rt, fs, "copyFileSync", &.{ victim, copy, excl });
    _ = try expect_error(rt, copy_excl, "Error", "EEXIST");
    const ficlone = try property(rt, constants, "COPYFILE_FICLONE");
    const clone = path_in(rt, real_base, "clone.txt");
    _ = try call(rt, fs, "copyFileSync", &.{ victim, clone, ficlone });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ clone, text(rt, "utf8") }),
        "payload",
    );
    const copy_missing = call_outcome(rt, fs, "copyFileSync", &.{
        path_in(rt, real_base, "missing.txt"),
        path_in(rt, real_base, "never.txt"),
    });
    _ = try expect_error(rt, copy_missing, "Error", "ENOENT");
    // A hard link names the same file: writing through one name is read
    // through the other, and the link count rises.
    const hard = path_in(rt, real_base, "hard.txt");
    try testing.expectEqual(undefined_value, try call(rt, fs, "linkSync", &.{ victim, hard }));
    _ = try call(rt, fs, "appendFileSync", &.{ hard, text(rt, "!") });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ victim, text(rt, "utf8") }),
        "payload!",
    );
    const victim_stats = try call(rt, fs, "statSync", &.{victim});
    const hard_stats = try call(rt, fs, "statSync", &.{hard});
    try testing.expectEqual(
        try property(rt, victim_stats, "ino"),
        try property(rt, hard_stats, "ino"),
    );
    if (rt.platform.os != .windows) {
        try expect_number(try property(rt, victim_stats, "nlink"), 2);
    }
    const link_again = call_outcome(rt, fs, "linkSync", &.{ victim, hard });
    _ = try expect_system_error(rt, link_again, "EEXIST", "link");
    _ = try call(rt, fs, "unlinkSync", &.{hard});
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{hard}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ victim, text(rt, "utf8") }),
        "payload!",
    );
    if (rt.platform.os != .windows) {
        // A symbolic link holds its target text, stat follows it and lstat
        // does not, and realpath resolves it to the file.
        const link = path_in(rt, real_base, "link.txt");
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "symlinkSync", &.{ text(rt, "victim.txt"), link }),
        );
        try expect_text(rt, try call(rt, fs, "readlinkSync", &.{link}), "victim.txt");
        const link_buffer = try call(rt, fs, "readlinkSync", &.{ link, text(rt, "buffer") });
        const buffer = modules.export_of("node:buffer", "Buffer");
        try expect_buffer_text(rt, buffer, link_buffer, "victim.txt");
        try expect_text(
            rt,
            try call(rt, fs, "readFileSync", &.{ link, text(rt, "utf8") }),
            "payload!",
        );
        const followed = try call(rt, fs, "statSync", &.{link});
        try testing.expectEqual(true_value, try call(rt, followed, "isFile", &.{}));
        try testing.expectEqual(false_value, try call(rt, followed, "isSymbolicLink", &.{}));
        const not_followed = try call(rt, fs, "lstatSync", &.{link});
        try testing.expectEqual(true_value, try call(rt, not_followed, "isSymbolicLink", &.{}));
        try testing.expectEqual(false_value, try call(rt, not_followed, "isFile", &.{}));
        try expect_number(try property(rt, not_followed, "size"), 10);
        try expect_text(rt, try call(rt, fs, "realpathSync", &.{link}), try text_of(rt, victim));
        const realpath_native = try property(
            rt,
            try property(rt, fs, "realpathSync"),
            "native",
        );
        const native_result = try function.call(rt, realpath_native, fs, &.{link});
        try expect_text(rt, native_result, try text_of(rt, victim));
        const dir_link = path_in(rt, real_base, "dir-link");
        _ = try call(rt, fs, "mkdirSync", &.{path_in(rt, real_base, "real-dir")});
        _ = try call(rt, fs, "symlinkSync", &.{
            path_in(rt, real_base, "real-dir"),
            dir_link,
            text(rt, "dir"),
        });
        const dir_stats = try call(rt, fs, "statSync", &.{dir_link});
        try testing.expectEqual(true_value, try call(rt, dir_stats, "isDirectory", &.{}));
        const readlink_file = call_outcome(rt, fs, "readlinkSync", &.{victim});
        _ = try expect_system_error(rt, readlink_file, "EINVAL", "readlink");
        const symlink_again = call_outcome(rt, fs, "symlinkSync", &.{
            text(rt, "victim.txt"),
            link,
        });
        _ = try expect_system_error(rt, symlink_again, "EEXIST", "symlink");
        // A dangling link exists for lstat and not for stat or existsSync.
        const dangling = path_in(rt, real_base, "dangling.txt");
        _ = try call(rt, fs, "symlinkSync", &.{ text(rt, "no-such.txt"), dangling });
        try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{dangling}));
        const dangling_stats = try call(rt, fs, "lstatSync", &.{dangling});
        try testing.expectEqual(true_value, try call(rt, dangling_stats, "isSymbolicLink", &.{}));
        const dangling_stat = call_outcome(rt, fs, "statSync", &.{dangling});
        _ = try expect_system_error(rt, dangling_stat, "ENOENT", "stat");
    }
    const realpath_missing = call_outcome(rt, fs, "realpathSync", &.{
        path_in(rt, real_base, "missing.txt"),
    });
    _ = try expect_system_error(rt, realpath_missing, "ENOENT", "realpath");
    const realpath_buffer = try call(
        rt,
        fs,
        "realpathSync",
        &.{ victim, text(rt, "buffer") },
    );
    const buffer = modules.export_of("node:buffer", "Buffer");
    var victim_buffer: [1024]u8 = undefined;
    const separator: []const u8 = if (rt.platform.os == .windows) "\\" else "/";
    const victim_text = try std.fmt.bufPrint(
        &victim_buffer,
        "{s}{s}victim.txt",
        .{ real_base, separator },
    );
    try expect_buffer_text(rt, buffer, realpath_buffer, victim_text);
    // cpSync copies a file, a folder tree with recursive, and refuses a
    // folder without it. errorOnExist refuses an existing destination.
    const cp_file = path_in(rt, real_base, "cp-file.txt");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "cpSync", &.{ victim, cp_file }),
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ cp_file, text(rt, "utf8") }),
        "payload!",
    );
    const tree = path_in(rt, real_base, "tree");
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, real_base, "tree/sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, real_base, "tree/sub/leaf.txt"),
        text(rt, "leaf"),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, real_base, "tree/top.txt"),
        text(rt, "top"),
    });
    const cp_tree = path_in(rt, real_base, "cp-tree");
    const cp_no_recursive = call_outcome(rt, fs, "cpSync", &.{ tree, cp_tree });
    _ = try expect_error(rt, cp_no_recursive, "Error", null);
    _ = try call(rt, fs, "cpSync", &.{
        tree,
        cp_tree,
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{
            path_in(rt, real_base, "cp-tree/sub/leaf.txt"),
            text(rt, "utf8"),
        }),
        "leaf",
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{
            path_in(rt, real_base, "cp-tree/top.txt"),
            text(rt, "utf8"),
        }),
        "top",
    );
    const cp_exist = call_outcome(rt, fs, "cpSync", &.{
        victim,
        cp_file,
        make_options(rt, &.{
            .{ .name = "errorOnExist", .value = true_value },
            .{ .name = "force", .value = false_value },
        }),
    });
    _ = try expect_error(rt, cp_exist, "Error", null);
    const cp_missing = call_outcome(rt, fs, "cpSync", &.{
        path_in(rt, real_base, "missing.txt"),
        path_in(rt, real_base, "never.txt"),
    });
    _ = try expect_error(rt, cp_missing, "Error", "ENOENT");
    // unlinkSync removes a file and refuses a folder and a missing path.
    _ = try call(rt, fs, "unlinkSync", &.{copy});
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{copy}));
    const unlink_dir = call_outcome(rt, fs, "unlinkSync", &.{tree});
    _ = try expect_error(rt, unlink_dir, "Error", null);
    const unlink_missing = call_outcome(rt, fs, "unlinkSync", &.{copy});
    _ = try expect_system_error(rt, unlink_missing, "ENOENT", "unlink");
}

//
// Checks Stats and Dirent objects: their keys, kind checks, time getters,
// the bigint form, throwIfNoEntry, and the constructors node gives.
//
test "Stats and Dirent objects hold node's fields and checks" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "sized.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "1234567") });
    const stats = try call(rt, fs, "statSync", &.{file});
    try expect_instance(rt, stats, try property(rt, fs, "Stats"));
    const stat_names = [_][]const u8{
        "dev", "mode", "nlink", "uid", "gid", "rdev", "blksize", "ino",
        "size", "blocks", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs",
    };
    try expect_keys(rt, stats, &stat_names);
    try expect_number(try property(rt, stats, "size"), 7);
    try expect_number(try property(rt, stats, "nlink"), 1);
    for (stat_names) |name| {
        try testing.expect(value_module.is_number(try property(rt, stats, name)));
    }
    const mode = value_module.to_number_unchecked(try property(rt, stats, "mode"));
    try testing.expect(@as(i64, @intFromFloat(mode)) & 0o170000 == 0o100000);
    try testing.expect(value_module.to_number_unchecked(try property(rt, stats, "ino")) != 0);
    try expect_positive(try property(rt, stats, "mtimeMs"));
    const kind_checks = [_]struct { []const u8, Value }{
        .{ "isFile", true_value },           .{ "isDirectory", false_value },
        .{ "isBlockDevice", false_value },   .{ "isCharacterDevice", false_value },
        .{ "isSymbolicLink", false_value },  .{ "isFIFO", false_value },
        .{ "isSocket", false_value },
    };
    for (kind_checks) |check| {
        try testing.expectEqual(check[1], try call(rt, stats, check[0], &.{}));
    }
    // The time getters give Dates of the millisecond fields.
    const date_class = test_runtime.lookup(rt, "Date");
    const time_fields = [_]struct { []const u8, []const u8 }{
        .{ "atime", "atimeMs" }, .{ "mtime", "mtimeMs" },
        .{ "ctime", "ctimeMs" }, .{ "birthtime", "birthtimeMs" },
    };
    for (time_fields) |field| {
        const date = try property(rt, stats, field[0]);
        try expect_instance(rt, date, date_class);
        const milliseconds = try call(rt, date, "getTime", &.{});
        const held = value_module.to_number_unchecked(try property(rt, stats, field[1]));
        const given = value_module.to_number_unchecked(milliseconds);
        try testing.expect(@abs(given - held) < 1);
    }
    const folder_stats = try call(rt, fs, "statSync", &.{text(rt, base)});
    try testing.expectEqual(true_value, try call(rt, folder_stats, "isDirectory", &.{}));
    try testing.expectEqual(false_value, try call(rt, folder_stats, "isFile", &.{}));
    // The bigint form gives BigInt fields, with the nanosecond fields too.
    const bigint_stats = try call(rt, fs, "statSync", &.{
        file,
        make_options(rt, &.{.{ .name = "bigint", .value = true_value }}),
    });
    const bigint_names = [_][]const u8{
        "dev", "mode", "nlink", "uid", "gid", "rdev", "blksize", "ino",
        "size", "blocks", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs",
        "atimeNs", "mtimeNs", "ctimeNs", "birthtimeNs",
    };
    try expect_keys(rt, bigint_stats, &bigint_names);
    for (bigint_names) |name| {
        try testing.expect(value_module.is_bigint(try property(rt, bigint_stats, name)));
    }
    const bigint_size = try property(rt, bigint_stats, "size");
    try expect_text(rt, try call(rt, bigint_size, "toString", &.{}), "7");
    const bigint_mtime_ns = try property(rt, bigint_stats, "mtimeNs");
    const mtime_ns_text = try text_of(rt, try call(rt, bigint_mtime_ns, "toString", &.{}));
    try testing.expect(mtime_ns_text.len > 10);
    try testing.expectEqual(true_value, try call(rt, bigint_stats, "isFile", &.{}));
    // throwIfNoEntry false gives undefined for a missing path, for stat and
    // lstat, and the default throws.
    const missing = path_in(rt, base, "missing.txt");
    const no_throw = make_options(rt, &.{
        .{ .name = "throwIfNoEntry", .value = false_value },
    });
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "statSync", &.{ missing, no_throw }),
    );
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "lstatSync", &.{ missing, no_throw }),
    );
    const missing_stat = call_outcome(rt, fs, "statSync", &.{missing});
    _ = try expect_system_error(rt, missing_stat, "ENOENT", "stat");
    const missing_lstat = call_outcome(rt, fs, "lstatSync", &.{missing});
    _ = try expect_system_error(rt, missing_lstat, "ENOENT", "lstat");
    // A descriptor stats the same file, through statSync and fstatSync.
    const fd = try call(rt, fs, "openSync", &.{ file, text(rt, "r") });
    const fd_stats = try call(rt, fs, "fstatSync", &.{fd});
    try expect_number(try property(rt, fd_stats, "size"), 7);
    try testing.expectEqual(
        try property(rt, stats, "ino"),
        try property(rt, fd_stats, "ino"),
    );
    const stat_fd = call_outcome(rt, fs, "statSync", &.{fd});
    _ = try expect_error(rt, stat_fd, "TypeError", "ERR_INVALID_ARG_TYPE");
    _ = try call(rt, fs, "closeSync", &.{fd});
    // The Stats constructor makes an object with the fields given, and its
    // kind checks read the mode. Dirent's constructor takes a name, a type
    // number from the constants, and a parent path.
    const stats_class = try property(rt, fs, "Stats");
    const made_stats = try function.construct(rt, stats_class, &.{
        number(1), number(0o100644), number(1), number(2), number(3),
        number(0), number(4096), number(9), number(7), number(8),
        number(1000), number(2000), number(3000), number(4000),
    }, stats_class);
    try expect_instance(rt, made_stats, stats_class);
    try expect_number(try property(rt, made_stats, "size"), 7);
    try testing.expectEqual(true_value, try call(rt, made_stats, "isFile", &.{}));
    try testing.expectEqual(false_value, try call(rt, made_stats, "isDirectory", &.{}));
    const made_mtime = try property(rt, made_stats, "mtime");
    try expect_instance(rt, made_mtime, date_class);
    const dirent_class = try property(rt, fs, "Dirent");
    const constants = try property(rt, fs, "constants");
    const type_cases = [_]struct { []const u8, []const u8 }{
        .{ "UV_DIRENT_FILE", "isFile" },       .{ "UV_DIRENT_DIR", "isDirectory" },
        .{ "UV_DIRENT_LINK", "isSymbolicLink" }, .{ "UV_DIRENT_FIFO", "isFIFO" },
        .{ "UV_DIRENT_SOCKET", "isSocket" },   .{ "UV_DIRENT_CHAR", "isCharacterDevice" },
        .{ "UV_DIRENT_BLOCK", "isBlockDevice" },
    };
    for (type_cases) |case| {
        const type_value = try property(rt, constants, case[0]);
        const made = try function.construct(
            rt,
            dirent_class,
            &.{ text(rt, "entry"), type_value, text(rt, "/parent") },
            dirent_class,
        );
        try expect_instance(rt, made, dirent_class);
        try expect_text(rt, try property(rt, made, "name"), "entry");
        try expect_text(rt, try property(rt, made, "parentPath"), "/parent");
        try testing.expectEqual(true_value, try call(rt, made, case[1], &.{}));
    }
    const unknown = try function.construct(rt, dirent_class, &.{
        text(rt, "entry"),
        try property(rt, constants, "UV_DIRENT_UNKNOWN"),
    }, dirent_class);
    for (kind_checks) |check| {
        try testing.expectEqual(false_value, try call(rt, unknown, check[0], &.{}));
    }
    try testing.expectEqual(undefined_value, try property(rt, unknown, "parentPath"));
}

//
// Checks the descriptor operations: openSync with flag texts and numbers,
// readSync and writeSync in their forms, readvSync and writevSync,
// fstatSync, ftruncateSync, fsyncSync, fdatasyncSync, fchmodSync,
// fchownSync, futimesSync and closeSync.
//
test "sync descriptor operations read and write at positions" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "data.txt");
    const fd = try call(rt, fs, "openSync", &.{ file, text(rt, "w+"), number(0o600) });
    try testing.expect(value_module.is_number(fd));
    try testing.expect(value_module.to_number_unchecked(fd) >= 0);
    // writeSync of a string, with position and encoding, and of a buffer
    // with offset and length.
    try expect_number(
        try call(rt, fs, "writeSync", &.{ fd, text(rt, "hello world") }),
        11,
    );
    try expect_number(
        try call(rt, fs, "writeSync", &.{ fd, text(rt, "WORLD"), number(6), text(rt, "utf8") }),
        5,
    );
    const bang = try buffer_of(rt, buffer, "!!");
    try expect_number(
        try call(rt, fs, "writeSync", &.{ fd, bang, number(0), number(1), number(11) }),
        1,
    );
    try expect_number(try property(rt, try call(rt, fs, "fstatSync", &.{fd}), "size"), 12);
    // readSync into a buffer at an offset, at a position, and through the
    // options object. The current offset moves only without a position.
    const into = try buffer_alloc(rt, buffer, 5);
    try expect_number(
        try call(rt, fs, "readSync", &.{ fd, into, number(0), number(5), number(0) }),
        5,
    );
    try expect_buffer_text(rt, buffer, into, "hello");
    const offset_into = try buffer_of(rt, buffer, ".....");
    try expect_number(
        try call(rt, fs, "readSync", &.{ fd, offset_into, number(2), number(3), number(6) }),
        3,
    );
    try expect_buffer_text(rt, buffer, offset_into, "..WOR");
    const options_into = try buffer_alloc(rt, buffer, 4);
    const read_options = make_options(rt, &.{
        .{ .name = "buffer", .value = options_into },
        .{ .name = "offset", .value = number(1) },
        .{ .name = "length", .value = number(2) },
        .{ .name = "position", .value = number(1) },
    });
    try expect_number(try call(rt, fs, "readSync", &.{ fd, read_options }), 2);
    const options_text = try call(rt, options_into, "toString", &.{text(rt, "latin1")});
    try testing.expectEqual(@as(u32, 4), string.length_of(options_text));
    const at_end = try buffer_alloc(rt, buffer, 4);
    try expect_number(
        try call(rt, fs, "readSync", &.{ fd, at_end, number(0), number(4), number(100) }),
        0,
    );
    // readvSync and writevSync move several buffers in one call.
    const first = try buffer_alloc(rt, buffer, 5);
    const second = try buffer_alloc(rt, buffer, 5);
    const buffers = array_of(rt, &.{ first, second });
    try expect_number(try call(rt, fs, "readvSync", &.{ fd, buffers, number(0) }), 10);
    try expect_buffer_text(rt, buffer, first, "hello");
    try expect_buffer_text(rt, buffer, second, " WORL");
    const write_buffers = array_of(rt, &.{
        try buffer_of(rt, buffer, "ab"),
        try buffer_of(rt, buffer, "cd"),
    });
    try expect_number(
        try call(rt, fs, "writevSync", &.{ fd, write_buffers, number(12) }),
        4,
    );
    try expect_number(try property(rt, try call(rt, fs, "fstatSync", &.{fd}), "size"), 16);
    // Syncing, truncating, mode, owner and times through the descriptor.
    try testing.expectEqual(undefined_value, try call(rt, fs, "fsyncSync", &.{fd}));
    try testing.expectEqual(undefined_value, try call(rt, fs, "fdatasyncSync", &.{fd}));
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "ftruncateSync", &.{ fd, number(5) }),
    );
    try expect_number(try property(rt, try call(rt, fs, "fstatSync", &.{fd}), "size"), 5);
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "ftruncateSync", &.{fd}),
    );
    try expect_number(try property(rt, try call(rt, fs, "fstatSync", &.{fd}), "size"), 0);
    _ = try call(rt, fs, "writeSync", &.{ fd, text(rt, "again"), number(0) });
    if (rt.platform.os != .windows) {
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "fchmodSync", &.{ fd, number(0o640) }),
        );
        const mode = try property(rt, try call(rt, fs, "fstatSync", &.{fd}), "mode");
        const bits = @as(i64, @intFromFloat(value_module.to_number_unchecked(mode))) & 0o777;
        try testing.expectEqual(@as(i64, 0o640), bits);
        const stats = try call(rt, fs, "fstatSync", &.{fd});
        const uid = try property(rt, stats, "uid");
        const gid = try property(rt, stats, "gid");
        try testing.expect(value_module.is_number(gid));
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "fchownSync", &.{ fd, uid, number(-1) }),
        );
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "fchownSync", &.{ fd, number(-1), number(-1) }),
        );
    }
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "futimesSync", &.{ fd, number(1000), number(2000) }),
    );
    const timed = try call(rt, fs, "fstatSync", &.{fd});
    try expect_number(try property(rt, timed, "atimeMs"), 1000000);
    try expect_number(try property(rt, timed, "mtimeMs"), 2000000);
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "futimesSync", &.{
            fd,
            try date_of(rt, 3000000),
            try date_of(rt, 4000000),
        }),
    );
    const retimed = try call(rt, fs, "fstatSync", &.{fd});
    try expect_number(try property(rt, retimed, "mtimeMs"), 4000000);
    try testing.expectEqual(undefined_value, try call(rt, fs, "closeSync", &.{fd}));
    const close_again = call_outcome(rt, fs, "closeSync", &.{fd});
    _ = try expect_system_error(rt, close_again, "EBADF", "close");
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "again",
    );
    // Flag texts: r refuses a missing file, wx refuses an existing one, a
    // appends, and a numeric flag value opens as the constants name.
    const missing = path_in(rt, base, "missing.txt");
    const open_missing = call_outcome(rt, fs, "openSync", &.{ missing, text(rt, "r") });
    _ = try expect_system_error(rt, open_missing, "ENOENT", "open");
    const open_exclusive = call_outcome(rt, fs, "openSync", &.{ file, text(rt, "wx") });
    _ = try expect_system_error(rt, open_exclusive, "EEXIST", "open");
    const append_fd = try call(rt, fs, "openSync", &.{ file, text(rt, "a") });
    _ = try call(rt, fs, "writeSync", &.{ append_fd, text(rt, "!") });
    _ = try call(rt, fs, "closeSync", &.{append_fd});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "again!",
    );
    const constants = try property(rt, fs, "constants");
    const read_write = try property(rt, constants, "O_RDWR");
    const numeric_fd = try call(rt, fs, "openSync", &.{ file, read_write });
    const numeric_into = try buffer_alloc(rt, buffer, 5);
    try expect_number(try call(rt, fs, "readSync", &.{ numeric_fd, numeric_into }), 5);
    try expect_buffer_text(rt, buffer, numeric_into, "again");
    _ = try call(rt, fs, "closeSync", &.{numeric_fd});
    // A read offset past the buffer and a write length past it throw range
    // errors, and a bad descriptor throws for each operation.
    const read_fd = try call(rt, fs, "openSync", &.{ file, text(rt, "r") });
    const small = try buffer_alloc(rt, buffer, 2);
    const read_past = call_outcome(rt, fs, "readSync", &.{
        read_fd, small, number(5), number(1), number(0),
    });
    _ = try expect_error(rt, read_past, "RangeError", "ERR_OUT_OF_RANGE");
    const write_past = call_outcome(rt, fs, "writeSync", &.{
        read_fd, small, number(0), number(9), number(0),
    });
    _ = try expect_error(rt, write_past, "RangeError", "ERR_OUT_OF_RANGE");
    _ = try call(rt, fs, "closeSync", &.{read_fd});
    const bad_fd = number(99999);
    const bad_read = call_outcome(rt, fs, "readSync", &.{ bad_fd, small });
    _ = try expect_error(rt, bad_read, "Error", "EBADF");
    const bad_fstat = call_outcome(rt, fs, "fstatSync", &.{bad_fd});
    _ = try expect_error(rt, bad_fstat, "Error", "EBADF");
    const bad_fsync = call_outcome(rt, fs, "fsyncSync", &.{bad_fd});
    _ = try expect_system_error(rt, bad_fsync, "EBADF", "fsync");
    const bad_fdatasync = call_outcome(rt, fs, "fdatasyncSync", &.{bad_fd});
    _ = try expect_system_error(rt, bad_fdatasync, "EBADF", "fdatasync");
}

//
// Checks chmodSync, chownSync, lchownSync, utimesSync, lutimesSync,
// truncateSync, statfsSync and rmSync on a temporary folder.
//
test "sync mode, owner, times, length and removal" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "timed.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "0123456789") });
    if (rt.platform.os != .windows) {
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "chmodSync", &.{ file, number(0o640) }),
        );
        var mode = try property(rt, try call(rt, fs, "statSync", &.{file}), "mode");
        var bits = @as(i64, @intFromFloat(value_module.to_number_unchecked(mode))) & 0o777;
        try testing.expectEqual(@as(i64, 0o640), bits);
        // An octal string names the mode too.
        _ = try call(rt, fs, "chmodSync", &.{ file, text(rt, "600") });
        mode = try property(rt, try call(rt, fs, "statSync", &.{file}), "mode");
        bits = @as(i64, @intFromFloat(value_module.to_number_unchecked(mode))) & 0o777;
        try testing.expectEqual(@as(i64, 0o600), bits);
        const stats = try call(rt, fs, "statSync", &.{file});
        const uid = try property(rt, stats, "uid");
        const gid = try property(rt, stats, "gid");
        try testing.expect(value_module.is_number(gid));
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "chownSync", &.{ file, uid, number(-1) }),
        );
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "chownSync", &.{ file, number(-1), number(-1) }),
        );
        const link = path_in(rt, base, "timed-link.txt");
        _ = try call(rt, fs, "symlinkSync", &.{ text(rt, "timed.txt"), link });
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "lchownSync", &.{ link, uid, number(-1) }),
        );
        // lutimesSync sets the link's own times and leaves the file's.
        _ = try call(rt, fs, "utimesSync", &.{ file, number(1000), number(2000) });
        try testing.expectEqual(
            undefined_value,
            try call(rt, fs, "lutimesSync", &.{ link, number(3000), number(4000) }),
        );
        const link_stats = try call(rt, fs, "lstatSync", &.{link});
        try expect_number(try property(rt, link_stats, "mtimeMs"), 4000000);
        const file_stats = try call(rt, fs, "statSync", &.{file});
        try expect_number(try property(rt, file_stats, "mtimeMs"), 2000000);
        if (rt.platform.os == .macos) {
            _ = try call(rt, fs, "lchmodSync", &.{ link, number(0o777) });
        }
    }
    // utimesSync takes seconds and Dates.
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "utimesSync", &.{ file, number(1000), number(2000) }),
    );
    var timed = try call(rt, fs, "statSync", &.{file});
    try expect_number(try property(rt, timed, "atimeMs"), 1000000);
    try expect_number(try property(rt, timed, "mtimeMs"), 2000000);
    _ = try call(rt, fs, "utimesSync", &.{
        file,
        try date_of(rt, 5000000),
        try date_of(rt, 6000000),
    });
    timed = try call(rt, fs, "statSync", &.{file});
    try expect_number(try property(rt, timed, "atimeMs"), 5000000);
    try expect_number(try property(rt, timed, "mtimeMs"), 6000000);
    const utimes_missing = call_outcome(rt, fs, "utimesSync", &.{
        path_in(rt, base, "missing.txt"),
        number(0),
        number(0),
    });
    _ = try expect_error(rt, utimes_missing, "Error", "ENOENT");
    // truncateSync sets the length by path, padding with zero bytes when it
    // grows, and by descriptor through the same name.
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "truncateSync", &.{ file, number(4) }),
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "0123",
    );
    _ = try call(rt, fs, "truncateSync", &.{ file, number(6) });
    const padded = try call(rt, fs, "readFileSync", &.{file});
    try expect_number(try property(rt, padded, "length"), 6);
    try expect_number(try element(rt, padded, 4), 0);
    try expect_number(try element(rt, padded, 5), 0);
    const fd = try call(rt, fs, "openSync", &.{ file, text(rt, "r+") });
    _ = try call(rt, fs, "truncateSync", &.{ fd, number(2) });
    _ = try call(rt, fs, "closeSync", &.{fd});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "01",
    );
    _ = try call(rt, fs, "truncateSync", &.{file});
    try expect_number(try property(rt, try call(rt, fs, "statSync", &.{file}), "size"), 0);
    const truncate_missing = call_outcome(rt, fs, "truncateSync", &.{
        path_in(rt, base, "missing.txt"),
        number(1),
    });
    _ = try expect_system_error(rt, truncate_missing, "ENOENT", "open");
    // statfsSync gives the file system fields, as numbers and as BigInts.
    const statfs = try call(rt, fs, "statfsSync", &.{text(rt, base)});
    const statfs_names = [_][]const u8{
        "type", "bsize", "frsize", "blocks", "bfree", "bavail", "files", "ffree",
    };
    try expect_keys(rt, statfs, &statfs_names);
    for (statfs_names) |name| {
        try testing.expect(value_module.is_number(try property(rt, statfs, name)));
    }
    try expect_positive(try property(rt, statfs, "bsize"));
    try expect_positive(try property(rt, statfs, "blocks"));
    try testing.expect(
        value_module.to_number_unchecked(try property(rt, statfs, "bfree")) <=
            value_module.to_number_unchecked(try property(rt, statfs, "blocks")),
    );
    const bigint_statfs = try call(rt, fs, "statfsSync", &.{
        text(rt, base),
        make_options(rt, &.{.{ .name = "bigint", .value = true_value }}),
    });
    for (statfs_names) |name| {
        try testing.expect(value_module.is_bigint(try property(rt, bigint_statfs, name)));
    }
    const statfs_missing = call_outcome(rt, fs, "statfsSync", &.{
        path_in(rt, base, "missing"),
    });
    _ = try expect_error(rt, statfs_missing, "Error", "ENOENT");
    // rmSync removes a file, refuses a folder without recursive, removes a
    // tree with it, and leaves a missing path alone only with force.
    const tree = path_in(rt, base, "tree");
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "tree/sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, base, "tree/sub/leaf.txt"),
        text(rt, "leaf"),
    });
    const rm_folder = call_outcome(rt, fs, "rmSync", &.{tree});
    const rm_error = try expect_error(rt, rm_folder, "Error", "ERR_FS_EISDIR");
    try expect_text(rt, try property(rt, rm_error, "syscall"), "rm");
    try testing.expectEqual(tree, try property(rt, rm_error, "path"));
    const rm_missing = call_outcome(rt, fs, "rmSync", &.{path_in(rt, base, "missing")});
    _ = try expect_system_error(rt, rm_missing, "ENOENT", "lstat");
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "rmSync", &.{
            path_in(rt, base, "missing"),
            make_options(rt, &.{.{ .name = "force", .value = true_value }}),
        }),
    );
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "rmSync", &.{
            tree,
            make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
        }),
    );
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{tree}));
    try testing.expectEqual(undefined_value, try call(rt, fs, "rmSync", &.{file}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{file}));
}

//
// Checks mkdtempSync, mkstempSync, mkdtempDisposableSync, openAsBlobSync and
// globSync on a temporary folder.
//
test "sync temporary names, blobs and glob patterns" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    // mkdtempSync appends six characters to the prefix and makes the folder.
    var prefix_buffer: [512]u8 = undefined;
    const prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/made-", .{base});
    const made = try call(rt, fs, "mkdtempSync", &.{text(rt, prefix)});
    var made_buffer: [1024]u8 = undefined;
    const made_text = try copy_text(rt, made, &made_buffer);
    try testing.expect(std.mem.startsWith(u8, made_text, prefix));
    try testing.expectEqual(prefix.len + 6, made_text.len);
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{made}));
    const made_stats = try call(rt, fs, "statSync", &.{made});
    try testing.expectEqual(true_value, try call(rt, made_stats, "isDirectory", &.{}));
    const made_buffer_name = try call(rt, fs, "mkdtempSync", &.{
        text(rt, prefix),
        text(rt, "buffer"),
    });
    try testing.expectEqual(
        true_value,
        try call(rt, buffer, "isBuffer", &.{made_buffer_name}),
    );
    const second_buffer_name = try call(rt, made_buffer_name, "toString", &.{});
    _ = try call(rt, fs, "rmdirSync", &.{second_buffer_name});
    const mkdtemp_missing = call_outcome(rt, fs, "mkdtempSync", &.{
        path_in(rt, base, "no/made-"),
    });
    _ = try expect_error(rt, mkdtemp_missing, "Error", "ENOENT");
    // mkstempSync gives the path and an open descriptor for a new file.
    const stamp_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/stamp-", .{base});
    const stamped = try call(rt, fs, "mkstempSync", &.{text(rt, stamp_prefix)});
    try expect_keys(rt, stamped, &.{ "path", "fd" });
    const stamped_path = try property(rt, stamped, "path");
    var stamped_buffer: [1024]u8 = undefined;
    const stamped_text = try copy_text(rt, stamped_path, &stamped_buffer);
    try testing.expect(std.mem.startsWith(u8, stamped_text, stamp_prefix));
    try testing.expectEqual(stamp_prefix.len + 6, stamped_text.len);
    const stamped_fd = try property(rt, stamped, "fd");
    try testing.expect(value_module.is_number(stamped_fd));
    _ = try call(rt, fs, "writeSync", &.{ stamped_fd, text(rt, "stamped") });
    _ = try call(rt, fs, "closeSync", &.{stamped_fd});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ stamped_path, text(rt, "utf8") }),
        "stamped",
    );
    // The disposable form holds the path, a remove method and the dispose
    // symbol method, and removing takes the tree away.
    const disposable_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/disp-", .{base});
    const disposable = try call(
        rt,
        fs,
        "mkdtempDisposableSync",
        &.{text(rt, disposable_prefix)},
    );
    try expect_keys(rt, disposable, &.{ "path", "remove" });
    const disposable_path = try property(rt, disposable, "path");
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{disposable_path}));
    const remove = try property(rt, disposable, "remove");
    try testing.expect(object.is_callable(remove));
    try expect_text(rt, try property(rt, remove, "name"), "remove");
    const dispose_symbol = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = try object.get_property(rt, disposable, dispose_symbol);
    try testing.expect(object.is_callable(dispose));
    _ = try call(rt, fs, "writeFileSync", &.{
        try string.concat(rt, disposable_path, text(rt, "/inside.txt")),
        text(rt, "inside"),
    });
    try testing.expectEqual(undefined_value, try call(rt, disposable, "remove", &.{}));
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{disposable_path}));
    // openAsBlobSync gives a Blob of the file bytes, with the type option.
    const blob_file = path_in(rt, base, "blob.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ blob_file, text(rt, "blob bytes") });
    const blob = try call(rt, fs, "openAsBlobSync", &.{blob_file});
    try expect_number(try property(rt, blob, "size"), 10);
    try expect_text(rt, try property(rt, blob, "type"), "");
    const typed_blob = try call(rt, fs, "openAsBlobSync", &.{
        blob_file,
        make_options(rt, &.{.{ .name = "type", .value = text(rt, "text/plain") }}),
    });
    try expect_text(rt, try property(rt, typed_blob, "type"), "text/plain");
    const blob_text = switch (try await_promise(rt, try call(rt, blob, "text", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_text(rt, blob_text, "blob bytes");
    const blob_buffer = switch (try await_promise(
        rt,
        try call(rt, blob, "arrayBuffer", &.{}),
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_number(try property(rt, blob_buffer, "byteLength"), 10);
    const blob_missing = call_outcome(rt, fs, "openAsBlobSync", &.{
        path_in(rt, base, "missing.txt"),
    });
    _ = try expect_system_error(rt, blob_missing, "ENOENT", "stat");
    // globSync matches names under the cwd option, across folders with a
    // double star, and takes an array of patterns.
    const tree = path_in(rt, base, "glob");
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "glob/sub/deep"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    const glob_files = [_][]const u8{
        "glob/one.txt", "glob/two.md", "glob/sub/three.txt", "glob/sub/deep/four.txt",
    };
    for (glob_files) |name| {
        _ = try call(rt, fs, "writeFileSync", &.{ path_in(rt, base, name), text(rt, "x") });
    }
    const cwd = make_options(rt, &.{.{ .name = "cwd", .value = tree }});
    const top = try call(rt, fs, "globSync", &.{ text(rt, "*.txt"), cwd });
    try expect_text_set(rt, top, &.{"one.txt"});
    const all = try call(rt, fs, "globSync", &.{ text(rt, "**/*.txt"), cwd });
    try testing.expectEqual(@as(u64, 3), array.length_of(all));
    try expect_text_present(rt, all, "one.txt");
    if (rt.platform.os == .windows) {
        try expect_text_present(rt, all, "sub\\three.txt");
    } else {
        try expect_text_present(rt, all, "sub/three.txt");
        try expect_text_present(rt, all, "sub/deep/four.txt");
    }
    const braced = try call(rt, fs, "globSync", &.{ text(rt, "*.{txt,md}"), cwd });
    try expect_text_set(rt, braced, &.{ "one.txt", "two.md" });
    const questioned = try call(rt, fs, "globSync", &.{ text(rt, "o?e.txt"), cwd });
    try expect_text_set(rt, questioned, &.{"one.txt"});
    const classed = try call(rt, fs, "globSync", &.{ text(rt, "[ot]*.txt"), cwd });
    try expect_text_set(rt, classed, &.{"one.txt"});
    const patterns = array_of(rt, &.{ text(rt, "*.md"), text(rt, "sub/*.txt") });
    const from_array = try call(rt, fs, "globSync", &.{ patterns, cwd });
    try testing.expectEqual(@as(u64, 2), array.length_of(from_array));
    try expect_text_present(rt, from_array, "two.md");
    const none = try call(rt, fs, "globSync", &.{ text(rt, "*.zig"), cwd });
    try testing.expectEqual(@as(u64, 0), array.length_of(none));
    const missing_cwd = make_options(rt, &.{
        .{ .name = "cwd", .value = path_in(rt, base, "no") },
    });
    const from_missing = try call(rt, fs, "globSync", &.{ text(rt, "*.txt"), missing_cwd });
    try testing.expectEqual(@as(u64, 0), array.length_of(from_missing));
    _ = try call(rt, fs, "rmdirSync", &.{made});
}

//
// Checks the validation errors of the synchronous forms: wrong argument
// kinds, missing values given as undefined, bad flags, options and
// encodings, with node's error names, codes and messages.
//
test "sync validation errors carry node's codes and messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "valid.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "valid") });
    // A path of the wrong kind, and a path holding a null byte.
    const path_cases = [_]struct { Value, []const u8, []const u8 }{
        .{
            undefined_value,
            "ERR_INVALID_ARG_TYPE",
            "The \"path\" argument must be of type string or an instance of " ++
                "Buffer or URL. Received undefined",
        },
        .{
            number(123),
            "ERR_INVALID_ARG_TYPE",
            "The \"path\" argument must be of type string or an instance of " ++
                "Buffer or URL. Received type number (123)",
        },
        .{
            null_value,
            "ERR_INVALID_ARG_TYPE",
            "The \"path\" argument must be of type string or an instance of " ++
                "Buffer or URL. Received null",
        },
        .{
            true_value,
            "ERR_INVALID_ARG_TYPE",
            "The \"path\" argument must be of type string or an instance of " ++
                "Buffer or URL. Received type boolean (true)",
        },
    };
    for (path_cases) |case| {
        const outcome = call_outcome(rt, fs, "statSync", &.{case[0]});
        const thrown = try expect_error(rt, outcome, "TypeError", case[1]);
        try expect_text(rt, try property(rt, thrown, "message"), case[2]);
    }
    const null_byte = try string.concat(rt, text(rt, "a"), text(rt, "\x00b"));
    const null_outcome = call_outcome(rt, fs, "statSync", &.{null_byte});
    const null_thrown = try expect_error(
        rt,
        null_outcome,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const null_message = try text_of(rt, try property(rt, null_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, null_message, "without null bytes") != null);
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{null_byte}));
    // The same path check names the argument each operation calls it.
    const rename_bad = call_outcome(rt, fs, "renameSync", &.{ number(1), file });
    const rename_thrown = try expect_error(rt, rename_bad, "TypeError", "ERR_INVALID_ARG_TYPE");
    const rename_message = try text_of(rt, try property(rt, rename_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, rename_message, "\"oldPath\"") != null);
    const copy_bad = call_outcome(rt, fs, "copyFileSync", &.{ file, number(2) });
    const copy_thrown = try expect_error(rt, copy_bad, "TypeError", "ERR_INVALID_ARG_TYPE");
    const copy_message = try text_of(rt, try property(rt, copy_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, copy_message, "\"dest\"") != null);
    // Encodings and options of the wrong kind or value.
    const bad_encoding = call_outcome(rt, fs, "readFileSync", &.{ file, text(rt, "bogus") });
    const encoding_thrown = try expect_error(
        rt,
        bad_encoding,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    try expect_text(
        rt,
        try property(rt, encoding_thrown, "message"),
        "The argument 'encoding' is invalid encoding. Received 'bogus'",
    );
    const options_number = call_outcome(rt, fs, "readFileSync", &.{ file, number(123) });
    const options_thrown = try expect_error(
        rt,
        options_number,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const options_message = try text_of(rt, try property(rt, options_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, options_message, "\"options\"") != null);
    try testing.expect(std.mem.indexOf(u8, options_message, "Received type number (123)") != null);
    const encoding_option = make_options(rt, &.{
        .{ .name = "encoding", .value = number(5) },
    });
    const bad_encoding_option = call_outcome(rt, fs, "readFileSync", &.{ file, encoding_option });
    _ = try expect_error(rt, bad_encoding_option, "TypeError", "ERR_INVALID_ARG_TYPE");
    const recursive_option = make_options(rt, &.{
        .{ .name = "recursive", .value = text(rt, "yes") },
    });
    const bad_recursive = call_outcome(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "never"),
        recursive_option,
    });
    const recursive_thrown = try expect_error(
        rt,
        bad_recursive,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const recursive_message = try text_of(rt, try property(rt, recursive_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, recursive_message, "options.recursive") != null);
    // Data, flags and modes of the wrong kind or value.
    const bad_data = call_outcome(rt, fs, "writeFileSync", &.{ file, number(123) });
    const data_thrown = try expect_error(rt, bad_data, "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try property(rt, data_thrown, "message"),
        "The \"data\" argument must be of type string or an instance of " ++
            "Buffer, TypedArray, or DataView. Received type number (123)",
    );
    const missing_data = call_outcome(rt, fs, "writeFileSync", &.{ file, undefined_value });
    _ = try expect_error(rt, missing_data, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_flags = call_outcome(rt, fs, "openSync", &.{ file, text(rt, "bogus") });
    const flags_thrown = try expect_error(rt, bad_flags, "TypeError", "ERR_INVALID_ARG_VALUE");
    try expect_text(
        rt,
        try property(rt, flags_thrown, "message"),
        "The argument 'flags' is invalid. Received 'bogus'",
    );
    const empty_flags = call_outcome(rt, fs, "openSync", &.{ file, text(rt, "") });
    _ = try expect_error(rt, empty_flags, "TypeError", "ERR_INVALID_ARG_VALUE");
    const flag_option = make_options(rt, &.{.{ .name = "flag", .value = text(rt, "bogus") }});
    const bad_flag_option = call_outcome(rt, fs, "writeFileSync", &.{
        file,
        text(rt, "x"),
        flag_option,
    });
    _ = try expect_error(rt, bad_flag_option, "TypeError", "ERR_INVALID_ARG_VALUE");
    const bad_mode = call_outcome(rt, fs, "chmodSync", &.{ file, text(rt, "zzz") });
    _ = try expect_error(rt, bad_mode, "TypeError", "ERR_INVALID_ARG_VALUE");
    const mode_object = object.create_plain_object(rt);
    const bad_mode_kind = call_outcome(rt, fs, "chmodSync", &.{ file, mode_object });
    _ = try expect_error(rt, bad_mode_kind, "TypeError", "ERR_INVALID_ARG_TYPE");
    const negative_mode = call_outcome(rt, fs, "chmodSync", &.{ file, number(-1) });
    _ = try expect_error(rt, negative_mode, "RangeError", "ERR_OUT_OF_RANGE");
    // Descriptor arguments of the wrong kind and out of range.
    const fd_text = call_outcome(rt, fs, "closeSync", &.{text(rt, "x")});
    const fd_thrown = try expect_error(rt, fd_text, "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try property(rt, fd_thrown, "message"),
        "The \"fd\" argument must be of type number. Received type string ('x')",
    );
    const fd_negative = call_outcome(rt, fs, "closeSync", &.{number(-1)});
    const fd_range = try expect_error(rt, fd_negative, "RangeError", "ERR_OUT_OF_RANGE");
    try expect_text(
        rt,
        try property(rt, fd_range, "message"),
        "The value of \"fd\" is out of range. It must be >= 0 && <= 2147483647. " ++
            "Received -1",
    );
    const fd_fraction = call_outcome(rt, fs, "fstatSync", &.{number(1.5)});
    _ = try expect_error(rt, fd_fraction, "RangeError", "ERR_OUT_OF_RANGE");
    // Times, ids, lengths and patterns of the wrong kind.
    const bad_time = call_outcome(rt, fs, "utimesSync", &.{
        file,
        mode_object,
        number(0),
    });
    _ = try expect_error(rt, bad_time, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_uid = call_outcome(rt, fs, "chownSync", &.{ file, text(rt, "root"), number(0) });
    _ = try expect_error(rt, bad_uid, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_uid_range = call_outcome(rt, fs, "chownSync", &.{ file, number(-2), number(0) });
    _ = try expect_error(rt, bad_uid_range, "RangeError", "ERR_OUT_OF_RANGE");
    const bad_length = call_outcome(rt, fs, "truncateSync", &.{ file, text(rt, "long") });
    _ = try expect_error(rt, bad_length, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_pattern = call_outcome(rt, fs, "globSync", &.{number(123)});
    _ = try expect_error(rt, bad_pattern, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_pattern_item = call_outcome(rt, fs, "globSync", &.{
        array_of(rt, &.{number(123)}),
    });
    _ = try expect_error(rt, bad_pattern_item, "TypeError", "ERR_INVALID_ARG_TYPE");
    const bad_buffer = call_outcome(rt, fs, "readSync", &.{ number(0), text(rt, "x") });
    _ = try expect_error(rt, bad_buffer, "TypeError", "ERR_INVALID_ARG_TYPE");
    // An aborted signal stops an operation that takes one, with the
    // signal's reason.
    const controller_class = test_runtime.lookup(rt, "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    _ = try call(rt, controller, "abort", &.{});
    const signal = try property(rt, controller, "signal");
    try testing.expectEqual(true_value, try property(rt, signal, "aborted"));
    const aborted = call_outcome(rt, fs, "readFileSync", &.{
        file,
        make_options(rt, &.{.{ .name = "signal", .value = signal }}),
    });
    const aborted_thrown = try expect_error(rt, aborted, "AbortError", null);
    try expect_text(rt, try property(rt, aborted_thrown, "message"), "This operation was aborted");
    const aborted_write = call_outcome(rt, fs, "writeFileSync", &.{
        file,
        text(rt, "never"),
        make_options(rt, &.{.{ .name = "signal", .value = signal }}),
    });
    _ = try expect_error(rt, aborted_write, "AbortError", null);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "valid",
    );
}

//
// Calls callback form `name` of `target` with `arguments` and a recorder
// writing into `held`, checking the call itself gives undefined, as node's
// callback forms do. The callback runs when the loop runs.
//
fn queue_callback(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
    held: Value,
) !void {
    var held_arguments: [9]Value = undefined;
    for (arguments, 0..) |argument, index| {
        held_arguments[index] = argument;
    }
    held_arguments[arguments.len] = recorder(rt, held);
    const result = try call(rt, target, name, held_arguments[0 .. arguments.len + 1]);
    try testing.expectEqual(undefined_value, result);
}

//
// Calls promise form `name` of `target` with `arguments`, attaches recording
// reactions to the promise it gives, and returns the held state they write.
//
fn track_call(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const promise_value = try call(rt, target, name, arguments);
    return track_promise(rt, promise_value);
}

//
// Checks the callback forms on a temporary folder, queued in an order where
// each operation sees the ones before it, then run by the event loop. Every
// callback form is called, and each callback's arguments are checked.
//
test "callback forms run queued operations and call back" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const folder = path_in(rt, base, "cb");
    const file_a = path_in(rt, base, "cb/a.txt");
    const file_b = path_in(rt, base, "cb/b.txt");
    const file_c = path_in(rt, base, "cb/c.txt");
    const file_d = path_in(rt, base, "cb/d.txt");
    const file_e = path_in(rt, base, "cb/e.txt");
    const link = path_in(rt, base, "cb/link.txt");
    _ = try call(rt, fs, "mkdirSync", &.{path_in(rt, base, "empty")});
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "cb-sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    const fd_file = path_in(rt, base, "fd.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ fd_file, text(rt, "0123456789") });
    const fd = try call(rt, fs, "openSync", &.{ fd_file, text(rt, "r+") });
    const fd_stats = try call(rt, fs, "fstatSync", &.{fd});
    const uid = try property(rt, fd_stats, "uid");
    const gid = try property(rt, fd_stats, "gid");
    try testing.expect(value_module.is_number(gid));
    const read_buffer = try buffer_alloc(rt, buffer, 4);
    const read_buffers = array_of(rt, &.{
        try buffer_alloc(rt, buffer, 2),
        try buffer_alloc(rt, buffer, 2),
    });
    const write_buffers = array_of(rt, &.{
        try buffer_of(rt, buffer, "xy"),
        try buffer_of(rt, buffer, "z"),
    });
    const mkdir_held = make_held(rt);
    const write_held = make_held(rt);
    const append_held = make_held(rt);
    const read_file_held = make_held(rt);
    const access_held = make_held(rt);
    const stat_held = make_held(rt);
    const lstat_held = make_held(rt);
    const readdir_held = make_held(rt);
    const rename_held = make_held(rt);
    const copy_held = make_held(rt);
    const cp_held = make_held(rt);
    const link_held = make_held(rt);
    const symlink_held = make_held(rt);
    const readlink_held = make_held(rt);
    const realpath_held = make_held(rt);
    const chmod_held = make_held(rt);
    const chown_held = make_held(rt);
    const lchown_held = make_held(rt);
    const utimes_held = make_held(rt);
    const lutimes_held = make_held(rt);
    const truncate_held = make_held(rt);
    const statfs_held = make_held(rt);
    const glob_held = make_held(rt);
    const mkdtemp_held = make_held(rt);
    const mkstemp_held = make_held(rt);
    const opendir_held = make_held(rt);
    const open_held = make_held(rt);
    const fd_write_held = make_held(rt);
    const fd_read_held = make_held(rt);
    const readv_held = make_held(rt);
    const writev_held = make_held(rt);
    const fstat_held = make_held(rt);
    const fsync_held = make_held(rt);
    const fdatasync_held = make_held(rt);
    const ftruncate_held = make_held(rt);
    const fchmod_held = make_held(rt);
    const fchown_held = make_held(rt);
    const futimes_held = make_held(rt);
    const rmdir_held = make_held(rt);
    const unlink_held = make_held(rt);
    const rm_held = make_held(rt);
    const close_held = make_held(rt);
    try queue_callback(rt, fs, "mkdir", &.{folder}, mkdir_held);
    try queue_callback(rt, fs, "writeFile", &.{ file_a, text(rt, "alpha") }, write_held);
    try queue_callback(rt, fs, "appendFile", &.{ file_a, text(rt, " beta") }, append_held);
    try queue_callback(rt, fs, "readFile", &.{ file_a, text(rt, "utf8") }, read_file_held);
    try queue_callback(rt, fs, "access", &.{file_a}, access_held);
    try queue_callback(rt, fs, "stat", &.{file_a}, stat_held);
    try queue_callback(rt, fs, "lstat", &.{file_a}, lstat_held);
    try queue_callback(rt, fs, "readdir", &.{folder}, readdir_held);
    try queue_callback(rt, fs, "rename", &.{ file_a, file_b }, rename_held);
    try queue_callback(rt, fs, "copyFile", &.{ file_b, file_c }, copy_held);
    try queue_callback(rt, fs, "cp", &.{ file_c, file_d }, cp_held);
    try queue_callback(rt, fs, "link", &.{ file_d, file_e }, link_held);
    if (rt.platform.os != .windows) {
        try queue_callback(rt, fs, "symlink", &.{ text(rt, "b.txt"), link }, symlink_held);
        try queue_callback(rt, fs, "readlink", &.{link}, readlink_held);
        try queue_callback(rt, fs, "realpath", &.{link}, realpath_held);
        try queue_callback(rt, fs, "lchown", &.{ link, uid, number(-1) }, lchown_held);
        try queue_callback(
            rt,
            fs,
            "lutimes",
            &.{ link, number(3000), number(4000) },
            lutimes_held,
        );
    }
    try queue_callback(rt, fs, "chmod", &.{ file_b, number(0o640) }, chmod_held);
    if (rt.platform.os != .windows) {
        try queue_callback(rt, fs, "chown", &.{ file_b, uid, number(-1) }, chown_held);
    }
    try queue_callback(
        rt,
        fs,
        "utimes",
        &.{ file_b, number(1000), number(2000) },
        utimes_held,
    );
    try queue_callback(rt, fs, "truncate", &.{ file_c, number(5) }, truncate_held);
    try queue_callback(rt, fs, "statfs", &.{text(rt, base)}, statfs_held);
    try queue_callback(rt, fs, "glob", &.{
        text(rt, "*.txt"),
        make_options(rt, &.{.{ .name = "cwd", .value = folder }}),
    }, glob_held);
    var prefix_buffer: [512]u8 = undefined;
    const made_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/cb-made-", .{base});
    try queue_callback(rt, fs, "mkdtemp", &.{text(rt, made_prefix)}, mkdtemp_held);
    const stamp_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/cb-stamp-", .{base});
    try queue_callback(rt, fs, "mkstemp", &.{text(rt, stamp_prefix)}, mkstemp_held);
    try queue_callback(rt, fs, "opendir", &.{folder}, opendir_held);
    try queue_callback(rt, fs, "open", &.{ file_b, text(rt, "r") }, open_held);
    try queue_callback(
        rt,
        fs,
        "write",
        &.{ fd, text(rt, "AB"), number(0), text(rt, "utf8") },
        fd_write_held,
    );
    try queue_callback(rt, fs, "read", &.{
        fd, read_buffer, number(0), number(4), number(0),
    }, fd_read_held);
    try queue_callback(rt, fs, "readv", &.{ fd, read_buffers, number(0) }, readv_held);
    try queue_callback(rt, fs, "writev", &.{ fd, write_buffers, number(10) }, writev_held);
    try queue_callback(rt, fs, "fstat", &.{fd}, fstat_held);
    try queue_callback(rt, fs, "fsync", &.{fd}, fsync_held);
    try queue_callback(rt, fs, "fdatasync", &.{fd}, fdatasync_held);
    try queue_callback(rt, fs, "ftruncate", &.{ fd, number(8) }, ftruncate_held);
    if (rt.platform.os != .windows) {
        try queue_callback(rt, fs, "fchmod", &.{ fd, number(0o600) }, fchmod_held);
        try queue_callback(rt, fs, "fchown", &.{ fd, uid, number(-1) }, fchown_held);
    }
    try queue_callback(
        rt,
        fs,
        "futimes",
        &.{ fd, number(1000), number(2000) },
        futimes_held,
    );
    try queue_callback(rt, fs, "rmdir", &.{path_in(rt, base, "empty")}, rmdir_held);
    try queue_callback(rt, fs, "unlink", &.{file_e}, unlink_held);
    try queue_callback(rt, fs, "rm", &.{
        path_in(rt, base, "cb-sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    }, rm_held);
    try queue_callback(rt, fs, "close", &.{fd}, close_held);
    // No callback has run yet: the work waits for the loop, as node's does.
    try expect_number(try held_value(rt, write_held, "calls"), 0);
    try run_loop(rt);
    const ok_helds = [_]Value{
        mkdir_held, write_held, append_held, access_held, rename_held,
        copy_held, cp_held, link_held, chmod_held, utimes_held,
        truncate_held, fsync_held, fdatasync_held, ftruncate_held,
        futimes_held, rmdir_held, unlink_held, rm_held, close_held,
    };
    for (ok_helds) |held| {
        try expect_callback_ok(rt, held);
    }
    if (rt.platform.os != .windows) {
        const posix_helds = [_]Value{
            symlink_held, lchown_held, lutimes_held, chown_held,
            fchmod_held, fchown_held,
        };
        for (posix_helds) |held| {
            try expect_callback_ok(rt, held);
        }
        try expect_callback_ok(rt, readlink_held);
        try expect_text(rt, try held_value(rt, readlink_held, "arg1"), "b.txt");
        try expect_callback_ok(rt, realpath_held);
        const real_b = try call(rt, fs, "realpathSync", &.{file_b});
        try expect_text(
            rt,
            try held_value(rt, realpath_held, "arg1"),
            try text_of(rt, real_b),
        );
    }
    try expect_callback_ok(rt, read_file_held);
    try expect_text(rt, try held_value(rt, read_file_held, "arg1"), "alpha beta");
    try expect_callback_ok(rt, stat_held);
    const stat_result = try held_value(rt, stat_held, "arg1");
    try expect_instance(rt, stat_result, try property(rt, fs, "Stats"));
    try expect_number(try property(rt, stat_result, "size"), 10);
    try expect_callback_ok(rt, lstat_held);
    try expect_number(
        try property(rt, try held_value(rt, lstat_held, "arg1"), "size"),
        10,
    );
    try expect_callback_ok(rt, readdir_held);
    try expect_text_set(rt, try held_value(rt, readdir_held, "arg1"), &.{"a.txt"});
    try expect_callback_ok(rt, statfs_held);
    try expect_positive(
        try property(rt, try held_value(rt, statfs_held, "arg1"), "bsize"),
    );
    try expect_callback_ok(rt, glob_held);
    const glob_result = try held_value(rt, glob_held, "arg1");
    try expect_text_present(rt, glob_result, "b.txt");
    try expect_text_present(rt, glob_result, "c.txt");
    try expect_text_present(rt, glob_result, "d.txt");
    try expect_callback_ok(rt, mkdtemp_held);
    const made_folder = try held_value(rt, mkdtemp_held, "arg1");
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{made_folder}));
    _ = try call(rt, fs, "rmdirSync", &.{made_folder});
    try expect_callback_ok(rt, mkstemp_held);
    const stamped = try held_value(rt, mkstemp_held, "arg1");
    const stamped_fd = try property(rt, stamped, "fd");
    _ = try call(rt, fs, "closeSync", &.{stamped_fd});
    _ = try call(rt, fs, "unlinkSync", &.{try property(rt, stamped, "path")});
    try expect_callback_ok(rt, opendir_held);
    const dir = try held_value(rt, opendir_held, "arg1");
    try expect_instance(rt, dir, try property(rt, fs, "Dir"));
    _ = try call(rt, dir, "closeSync", &.{});
    try expect_callback_ok(rt, open_held);
    const opened_fd = try held_value(rt, open_held, "arg1");
    try testing.expect(value_module.is_number(opened_fd));
    _ = try call(rt, fs, "closeSync", &.{opened_fd});
    try expect_callback_ok(rt, fd_write_held);
    try expect_number(try held_value(rt, fd_write_held, "arg1"), 2);
    try expect_text(rt, try held_value(rt, fd_write_held, "arg2"), "AB");
    try expect_callback_ok(rt, fd_read_held);
    try expect_number(try held_value(rt, fd_read_held, "arg1"), 4);
    try expect_buffer_text(rt, buffer, read_buffer, "AB23");
    try expect_callback_ok(rt, readv_held);
    try expect_number(try held_value(rt, readv_held, "arg1"), 4);
    try expect_callback_ok(rt, writev_held);
    try expect_number(try held_value(rt, writev_held, "arg1"), 3);
    try expect_callback_ok(rt, fstat_held);
    try expect_positive(
        try property(rt, try held_value(rt, fstat_held, "arg1"), "size"),
    );
    // The queued work left the files as the operations name.
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file_b, text(rt, "utf8") }),
        "alpha beta",
    );
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file_c, text(rt, "utf8") }),
        "alpha",
    );
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{file_e}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ fd_file, text(rt, "utf8") }),
        "AB234567",
    );
    const timed = try call(rt, fs, "statSync", &.{file_b});
    try expect_number(try property(rt, timed, "mtimeMs"), 2000000);
}

//
// Checks callback error delivery: system and validation errors arrive as
// the callback's first argument, a missing or wrong callback throws at
// once, and the native realpath callback form works.
//
test "callback forms deliver errors to the callback" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "here.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "here") });
    const missing = path_in(rt, base, "missing.txt");
    const read_held = make_held(rt);
    const stat_held = make_held(rt);
    const write_held = make_held(rt);
    const rename_held = make_held(rt);
    const bad_path_held = make_held(rt);
    const bad_encoding_held = make_held(rt);
    const bad_flags_held = make_held(rt);
    const close_held = make_held(rt);
    const native_held = make_held(rt);
    try queue_callback(rt, fs, "readFile", &.{ missing, text(rt, "utf8") }, read_held);
    try queue_callback(rt, fs, "stat", &.{missing}, stat_held);
    try queue_callback(rt, fs, "writeFile", &.{
        path_in(rt, base, "no/out.txt"),
        text(rt, "x"),
    }, write_held);
    try queue_callback(rt, fs, "rename", &.{ missing, file }, rename_held);
    try queue_callback(rt, fs, "stat", &.{number(123)}, bad_path_held);
    try queue_callback(rt, fs, "readFile", &.{ file, text(rt, "bogus") }, bad_encoding_held);
    try queue_callback(rt, fs, "open", &.{ file, text(rt, "bogus") }, bad_flags_held);
    try queue_callback(rt, fs, "close", &.{number(99999)}, close_held);
    const realpath_native = try property(rt, try property(rt, fs, "realpath"), "native");
    const native_result = try function.call(
        rt,
        realpath_native,
        fs,
        &.{ file, recorder(rt, native_held) },
    );
    try testing.expectEqual(undefined_value, native_result);
    if (rt.platform.os == .macos) {
        const lchmod_held = make_held(rt);
        try queue_callback(rt, fs, "lchmod", &.{ file, number(0o644) }, lchmod_held);
        try run_loop(rt);
        try expect_callback_ok(rt, lchmod_held);
    } else {
        try run_loop(rt);
    }
    const read_error = try expect_callback_error(rt, read_held, "ENOENT");
    try expect_text(rt, try property(rt, read_error, "syscall"), "open");
    try testing.expectEqual(missing, try property(rt, read_error, "path"));
    try testing.expect(
        value_module.to_number_unchecked(try property(rt, read_error, "errno")) < 0,
    );
    const stat_error = try expect_callback_error(rt, stat_held, "ENOENT");
    try expect_text(rt, try property(rt, stat_error, "syscall"), "stat");
    _ = try expect_callback_error(rt, write_held, "ENOENT");
    const rename_error = try expect_callback_error(rt, rename_held, "ENOENT");
    try expect_text(rt, try property(rt, rename_error, "syscall"), "rename");
    try testing.expectEqual(file, try property(rt, rename_error, "dest"));
    _ = try expect_callback_error(rt, bad_path_held, "ERR_INVALID_ARG_TYPE");
    _ = try expect_callback_error(rt, bad_encoding_held, "ERR_INVALID_ARG_VALUE");
    _ = try expect_callback_error(rt, bad_flags_held, "ERR_INVALID_ARG_VALUE");
    _ = try expect_callback_error(rt, close_held, "EBADF");
    try expect_callback_ok(rt, native_held);
    const real_file = try call(rt, fs, "realpathSync", &.{file});
    try expect_text(rt, try held_value(rt, native_held, "arg1"), try text_of(rt, real_file));
    // A missing callback, and a callback of the wrong kind, throw at the
    // call with node's cb error instead of queueing work.
    const no_callback = call_outcome(rt, fs, "readFile", &.{file});
    const no_callback_thrown = try expect_error(
        rt,
        no_callback,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const no_callback_message = try text_of(
        rt,
        try property(rt, no_callback_thrown, "message"),
    );
    try testing.expect(std.mem.indexOf(u8, no_callback_message, "\"cb\"") != null);
    const wrong_callback = call_outcome(rt, fs, "readFile", &.{
        file,
        text(rt, "utf8"),
        text(rt, "x"),
    });
    const wrong_thrown = try expect_error(rt, wrong_callback, "TypeError", "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try property(rt, wrong_thrown, "message"),
        "The \"cb\" argument must be of type function. Received type string ('x')",
    );
    const stat_no_callback = call_outcome(rt, fs, "stat", &.{file});
    _ = try expect_error(rt, stat_no_callback, "TypeError", "ERR_INVALID_ARG_TYPE");
    const write_no_callback = call_outcome(rt, fs, "writeFile", &.{ file, text(rt, "x") });
    _ = try expect_error(rt, write_no_callback, "TypeError", "ERR_INVALID_ARG_TYPE");
    // The file was not changed by the calls that threw.
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "here",
    );
}

//
// Checks the fs/promises forms on a temporary folder, queued in an order
// where each operation sees the ones before it, then settled by the event
// loop. Every promise form is called, and each fulfilment is checked.
//
test "promise forms settle with node's values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const promises = modules.export_of("node:fs/promises", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const folder = path_in(rt, base, "pm");
    const file_a = path_in(rt, base, "pm/a.txt");
    const file_b = path_in(rt, base, "pm/b.txt");
    const file_c = path_in(rt, base, "pm/c.txt");
    const file_d = path_in(rt, base, "pm/d.txt");
    const file_e = path_in(rt, base, "pm/e.txt");
    const link = path_in(rt, base, "pm/link.txt");
    _ = try call(rt, fs, "mkdirSync", &.{path_in(rt, base, "pm-empty")});
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "pm-sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    const base_stats = try call(rt, fs, "statSync", &.{text(rt, base)});
    const uid = try property(rt, base_stats, "uid");
    const gid = try property(rt, base_stats, "gid");
    try testing.expect(value_module.is_number(gid));
    const mkdir_held = try track_call(rt, promises, "mkdir", &.{folder});
    const write_held = try track_call(rt, promises, "writeFile", &.{
        file_a,
        text(rt, "alpha"),
    });
    const append_held = try track_call(rt, promises, "appendFile", &.{
        file_a,
        text(rt, " beta"),
    });
    const read_held = try track_call(rt, promises, "readFile", &.{
        file_a,
        text(rt, "utf8"),
    });
    const access_held = try track_call(rt, promises, "access", &.{file_a});
    const stat_held = try track_call(rt, promises, "stat", &.{file_a});
    const lstat_held = try track_call(rt, promises, "lstat", &.{file_a});
    const readdir_held = try track_call(rt, promises, "readdir", &.{folder});
    const rename_held = try track_call(rt, promises, "rename", &.{ file_a, file_b });
    const copy_held = try track_call(rt, promises, "copyFile", &.{ file_b, file_c });
    const cp_held = try track_call(rt, promises, "cp", &.{ file_c, file_d });
    const link_held = try track_call(rt, promises, "link", &.{ file_d, file_e });
    var symlink_held = undefined_value;
    var readlink_held = undefined_value;
    var realpath_held = undefined_value;
    var lchown_held = undefined_value;
    var lutimes_held = undefined_value;
    var chown_held = undefined_value;
    if (rt.platform.os != .windows) {
        symlink_held = try track_call(rt, promises, "symlink", &.{
            text(rt, "b.txt"),
            link,
        });
        readlink_held = try track_call(rt, promises, "readlink", &.{link});
        realpath_held = try track_call(rt, promises, "realpath", &.{link});
        lchown_held = try track_call(rt, promises, "lchown", &.{ link, uid, number(-1) });
        lutimes_held = try track_call(rt, promises, "lutimes", &.{
            link,
            number(3000),
            number(4000),
        });
        chown_held = try track_call(rt, promises, "chown", &.{ file_b, uid, number(-1) });
    }
    const chmod_held = try track_call(rt, promises, "chmod", &.{ file_b, number(0o640) });
    const lchmod_held = try track_call(rt, promises, "lchmod", &.{ file_b, number(0o640) });
    const utimes_held = try track_call(rt, promises, "utimes", &.{
        file_b,
        number(1000),
        number(2000),
    });
    const truncate_held = try track_call(rt, promises, "truncate", &.{ file_c, number(5) });
    const statfs_held = try track_call(rt, promises, "statfs", &.{text(rt, base)});
    var prefix_buffer: [512]u8 = undefined;
    const made_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/pm-made-", .{base});
    const mkdtemp_held = try track_call(rt, promises, "mkdtemp", &.{text(rt, made_prefix)});
    const stamp_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/pm-stamp-", .{base});
    const mkstemp_held = try track_call(rt, promises, "mkstemp", &.{text(rt, stamp_prefix)});
    const disposable_prefix = try std.fmt.bufPrint(&prefix_buffer, "{s}/pm-disp-", .{base});
    const disposable_held = try track_call(rt, promises, "mkdtempDisposable", &.{
        text(rt, disposable_prefix),
    });
    const opendir_held = try track_call(rt, promises, "opendir", &.{folder});
    const open_held = try track_call(rt, promises, "open", &.{ file_b, text(rt, "r") });
    const rmdir_held = try track_call(rt, promises, "rmdir", &.{
        path_in(rt, base, "pm-empty"),
    });
    const unlink_held = try track_call(rt, promises, "unlink", &.{file_e});
    const rm_held = try track_call(rt, promises, "rm", &.{
        path_in(rt, base, "pm-sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    // Nothing has settled before the loop runs.
    try expect_text(rt, try held_value(rt, read_held, "settled"), "pending");
    try run_loop(rt);
    const undefined_helds = [_]Value{
        mkdir_held, write_held, append_held, access_held, rename_held,
        copy_held, cp_held, link_held, chmod_held, utimes_held,
        truncate_held, rmdir_held, unlink_held, rm_held,
    };
    for (undefined_helds) |held| {
        try testing.expectEqual(undefined_value, try expect_fulfilled(rt, held));
    }
    if (rt.platform.os != .windows) {
        const posix_helds = [_]Value{
            symlink_held, lchown_held, lutimes_held, chown_held,
        };
        for (posix_helds) |held| {
            try testing.expectEqual(undefined_value, try expect_fulfilled(rt, held));
        }
        try expect_text(rt, try expect_fulfilled(rt, readlink_held), "b.txt");
        const real_b = try call(rt, fs, "realpathSync", &.{file_b});
        try expect_text(rt, try expect_fulfilled(rt, realpath_held), try text_of(rt, real_b));
    }
    if (rt.platform.os == .macos) {
        try testing.expectEqual(undefined_value, try expect_fulfilled(rt, lchmod_held));
    } else {
        const reason = try expect_rejected(rt, lchmod_held, "ERR_METHOD_NOT_IMPLEMENTED");
        try expect_text(
            rt,
            try property(rt, reason, "message"),
            "The lchmod() method is not implemented",
        );
    }
    try expect_text(rt, try expect_fulfilled(rt, read_held), "alpha beta");
    const stat_result = try expect_fulfilled(rt, stat_held);
    try expect_instance(rt, stat_result, try property(rt, fs, "Stats"));
    try expect_number(try property(rt, stat_result, "size"), 10);
    try expect_number(try property(rt, try expect_fulfilled(rt, lstat_held), "size"), 10);
    try expect_text_set(rt, try expect_fulfilled(rt, readdir_held), &.{"a.txt"});
    try expect_positive(try property(rt, try expect_fulfilled(rt, statfs_held), "bsize"));
    const made_folder = try expect_fulfilled(rt, mkdtemp_held);
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{made_folder}));
    _ = try call(rt, fs, "rmdirSync", &.{made_folder});
    const stamped = try expect_fulfilled(rt, mkstemp_held);
    _ = try call(rt, fs, "closeSync", &.{try property(rt, stamped, "fd")});
    _ = try call(rt, fs, "unlinkSync", &.{try property(rt, stamped, "path")});
    const disposable = try expect_fulfilled(rt, disposable_held);
    const disposable_path = try property(rt, disposable, "path");
    try testing.expectEqual(true_value, try call(rt, fs, "existsSync", &.{disposable_path}));
    const async_dispose = runtime_state.well_known_symbol(rt, .async_dispose);
    const dispose = try object.get_property(rt, disposable, async_dispose);
    try testing.expect(object.is_callable(dispose));
    const removed = try call(rt, disposable, "remove", &.{});
    switch (try await_promise(rt, removed)) {
        .value => |value| try testing.expectEqual(undefined_value, value),
        .thrown => return error.TestUnexpectedThrow,
    }
    try testing.expectEqual(false_value, try call(rt, fs, "existsSync", &.{disposable_path}));
    const dir = try expect_fulfilled(rt, opendir_held);
    try expect_instance(rt, dir, try property(rt, fs, "Dir"));
    try expect_resolved(rt, try call(rt, dir, "close", &.{}));
    const handle = try expect_fulfilled(rt, open_held);
    try testing.expect(value_module.is_number(try property(rt, handle, "fd")));
    try expect_resolved(rt, try call(rt, handle, "close", &.{}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file_c, text(rt, "utf8") }),
        "alpha",
    );
    const timed = try call(rt, fs, "statSync", &.{file_b});
    try expect_number(try property(rt, timed, "mtimeMs"), 2000000);
    // fs.promises is the same object, so its forms work through fs too.
    const through_fs = try property(rt, fs, "promises");
    const read_again = try track_call(rt, through_fs, "readFile", &.{
        file_b,
        text(rt, "utf8"),
    });
    try run_loop(rt);
    try expect_text(rt, try expect_fulfilled(rt, read_again), "alpha beta");
}

//
// Checks promise rejection for system and validation errors, the glob
// async iterator of fs/promises, and openAsBlob giving a promise for a Blob.
//
test "promise forms reject and glob iterates" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const promises = modules.export_of("node:fs/promises", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "here.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "here") });
    const missing = path_in(rt, base, "missing.txt");
    const read_held = try track_call(rt, promises, "readFile", &.{ missing, text(rt, "utf8") });
    const stat_held = try track_call(rt, promises, "stat", &.{missing});
    const bad_path_held = try track_call(rt, promises, "stat", &.{number(123)});
    const bad_encoding_held = try track_call(rt, promises, "readFile", &.{
        file,
        text(rt, "bogus"),
    });
    const bad_data_held = try track_call(rt, promises, "writeFile", &.{ file, number(1) });
    const open_held = try track_call(rt, promises, "open", &.{ missing, text(rt, "r") });
    const mkdir_held = try track_call(rt, promises, "mkdir", &.{text(rt, base)});
    const blob_held = try track_call(rt, fs, "openAsBlob", &.{file});
    // openAsBlob checks its arguments and stats the file before it makes the
    // promise, so each error throws, as node's does.
    const blob_missing = call_outcome(rt, fs, "openAsBlob", &.{missing});
    _ = try expect_system_error(rt, blob_missing, "ENOENT", "stat");
    const blob_bad_calls = [_][]const Value{
        &.{},
        &.{ file, number(5) },
        &.{ file, null_value },
        &.{ file, make_options(rt, &.{.{ .name = "type", .value = number(5) }}) },
    };
    for (blob_bad_calls) |blob_arguments| {
        const outcome = call_outcome(rt, fs, "openAsBlob", blob_arguments);
        _ = try expect_error(rt, outcome, "TypeError", "ERR_INVALID_ARG_TYPE");
    }
    try run_loop(rt);
    const read_reason = try expect_rejected(rt, read_held, "ENOENT");
    try expect_text(rt, try property(rt, read_reason, "syscall"), "open");
    try testing.expectEqual(missing, try property(rt, read_reason, "path"));
    try testing.expect(
        value_module.to_number_unchecked(try property(rt, read_reason, "errno")) < 0,
    );
    _ = try expect_rejected(rt, stat_held, "ENOENT");
    _ = try expect_rejected(rt, bad_path_held, "ERR_INVALID_ARG_TYPE");
    _ = try expect_rejected(rt, bad_encoding_held, "ERR_INVALID_ARG_VALUE");
    _ = try expect_rejected(rt, bad_data_held, "ERR_INVALID_ARG_TYPE");
    _ = try expect_rejected(rt, open_held, "ENOENT");
    _ = try expect_rejected(rt, mkdir_held, "EEXIST");
    const blob = try expect_fulfilled(rt, blob_held);
    try expect_number(try property(rt, blob, "size"), 4);
    const blob_text = switch (try await_promise(rt, try call(rt, blob, "text", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_text(rt, blob_text, "here");
    // The file was not changed by the rejected write.
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "here",
    );
    // promises.glob gives an async iterator of matching paths, and the
    // iterator gives itself for Symbol.asyncIterator.
    _ = try call(rt, fs, "mkdirSync", &.{
        path_in(rt, base, "glob/sub"),
        make_options(rt, &.{.{ .name = "recursive", .value = true_value }}),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, base, "glob/one.txt"),
        text(rt, "x"),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, base, "glob/sub/two.txt"),
        text(rt, "x"),
    });
    _ = try call(rt, fs, "writeFileSync", &.{
        path_in(rt, base, "glob/three.md"),
        text(rt, "x"),
    });
    const iterator = try call(rt, promises, "glob", &.{
        text(rt, "**/*.txt"),
        make_options(rt, &.{.{ .name = "cwd", .value = path_in(rt, base, "glob") }}),
    });
    const async_iterator = runtime_state.well_known_symbol(rt, .async_iterator);
    const self_method = try object.get_property(rt, iterator, async_iterator);
    try testing.expect(object.is_callable(self_method));
    const self = try function.call(rt, self_method, iterator, &.{});
    try testing.expectEqual(iterator, self);
    const found = node_shared.make_array(rt);
    while (true) {
        const step = switch (try await_promise(rt, try call(rt, iterator, "next", &.{}))) {
            .value => |value| value,
            .thrown => return error.TestUnexpectedThrow,
        };
        if ((try property(rt, step, "done")) == true_value) {
            break;
        }
        _ = try node_shared.array_push(rt, found, try property(rt, step, "value"));
        try testing.expect(array.length_of(found) <= 2);
    }
    try testing.expectEqual(@as(u64, 2), array.length_of(found));
    try expect_text_present(rt, found, "one.txt");
    if (rt.platform.os == .windows) {
        try expect_text_present(rt, found, "sub\\two.txt");
    } else {
        try expect_text_present(rt, found, "sub/two.txt");
    }
    // A pattern of the wrong kind throws at the call, as node's glob does.
    const bad_glob = call_outcome(rt, promises, "glob", &.{number(123)});
    _ = try expect_error(rt, bad_glob, "TypeError", "ERR_INVALID_ARG_TYPE");
}

//
// Checks the FileHandle fs/promises open gives: its descriptor, reading and
// writing methods, stat, truncate, sync, mode, owner and times, readLines,
// its streams, and what a closed handle gives.
//
test "a FileHandle reads, writes and closes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const promises = modules.export_of("node:fs/promises", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "handle.txt");
    const opened = try track_call(rt, promises, "open", &.{ file, text(rt, "w+") });
    try run_loop(rt);
    const handle = try expect_fulfilled(rt, opened);
    const emitter = modules.export_of("node:events", "EventEmitter");
    try expect_instance(rt, handle, emitter);
    try testing.expect(value_module.is_number(try property(rt, handle, "fd")));
    try testing.expect(value_module.to_number_unchecked(try property(rt, handle, "fd")) >= 0);
    const async_id = try call(rt, handle, "getAsyncId", &.{});
    try testing.expect(value_module.is_number(async_id));
    const method_names = [_][]const u8{
        "appendFile", "chmod", "chown", "close", "createReadStream",
        "createWriteStream", "datasync", "getAsyncId", "read", "readFile",
        "readLines", "readableWebStream", "readv", "stat", "sync",
        "truncate", "utimes", "write", "writeFile", "writev", "on", "emit",
    };
    for (method_names) |name| {
        try testing.expect(object.is_callable(try property(rt, handle, name)));
    }
    // Writing a string gives the count and the string, and writeFile and
    // appendFile write at the position the handle has reached.
    const written = switch (try await_promise(
        rt,
        try call(rt, handle, "write", &.{text(rt, "hello")}),
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_keys(rt, written, &.{ "bytesWritten", "buffer" });
    try expect_number(try property(rt, written, "bytesWritten"), 5);
    try expect_text(rt, try property(rt, written, "buffer"), "hello");
    try expect_resolved(rt, try call(rt, handle, "writeFile", &.{text(rt, "abc")}));
    try expect_resolved(rt, try call(rt, handle, "appendFile", &.{text(rt, "def")}));
    const stats = switch (try await_promise(rt, try call(rt, handle, "stat", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_instance(rt, stats, try property(rt, fs, "Stats"));
    try expect_number(try property(rt, stats, "size"), 11);
    // Reading at positions, through the options object, and with readv.
    const into = try buffer_alloc(rt, buffer, 3);
    const read_result = switch (try await_promise(rt, try call(rt, handle, "read", &.{
        into,
        number(0),
        number(3),
        number(0),
    }))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_keys(rt, read_result, &.{ "bytesRead", "buffer" });
    try expect_number(try property(rt, read_result, "bytesRead"), 3);
    try testing.expectEqual(into, try property(rt, read_result, "buffer"));
    try expect_buffer_text(rt, buffer, into, "hel");
    const options_into = try buffer_alloc(rt, buffer, 2);
    const options_read = switch (try await_promise(rt, try call(rt, handle, "read", &.{
        make_options(rt, &.{
            .{ .name = "buffer", .value = options_into },
            .{ .name = "position", .value = number(1) },
        }),
    }))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_number(try property(rt, options_read, "bytesRead"), 2);
    try expect_buffer_text(rt, buffer, options_into, "el");
    const read_buffers = array_of(rt, &.{
        try buffer_alloc(rt, buffer, 2),
        try buffer_alloc(rt, buffer, 2),
    });
    const readv_result = switch (try await_promise(
        rt,
        try call(rt, handle, "readv", &.{ read_buffers, number(0) }),
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_keys(rt, readv_result, &.{ "bytesRead", "buffers" });
    try expect_number(try property(rt, readv_result, "bytesRead"), 4);
    try testing.expectEqual(read_buffers, try property(rt, readv_result, "buffers"));
    const write_buffers = array_of(rt, &.{
        try buffer_of(rt, buffer, "X"),
        try buffer_of(rt, buffer, "Y"),
    });
    const writev_result = switch (try await_promise(
        rt,
        try call(rt, handle, "writev", &.{ write_buffers, number(0) }),
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_keys(rt, writev_result, &.{ "bytesWritten", "buffers" });
    try expect_number(try property(rt, writev_result, "bytesWritten"), 2);
    // Syncing, mode, owner, times and truncating through the handle.
    try expect_resolved(rt, try call(rt, handle, "sync", &.{}));
    try expect_resolved(rt, try call(rt, handle, "datasync", &.{}));
    if (rt.platform.os != .windows) {
        try expect_resolved(rt, try call(rt, handle, "chmod", &.{number(0o640)}));
        const mode_stats = switch (try await_promise(
            rt,
            try call(rt, handle, "stat", &.{}),
        )) {
            .value => |value| value,
            .thrown => return error.TestUnexpectedThrow,
        };
        const mode = try property(rt, mode_stats, "mode");
        const bits = @as(i64, @intFromFloat(value_module.to_number_unchecked(mode))) & 0o777;
        try testing.expectEqual(@as(i64, 0o640), bits);
        const uid = try property(rt, mode_stats, "uid");
        const gid = try property(rt, mode_stats, "gid");
        try testing.expect(value_module.is_number(gid));
        try expect_resolved(rt, try call(rt, handle, "chown", &.{ uid, number(-1) }));
    }
    try expect_resolved(rt, try call(rt, handle, "utimes", &.{
        number(1000),
        number(2000),
    }));
    const timed = switch (try await_promise(rt, try call(rt, handle, "stat", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_number(try property(rt, timed, "mtimeMs"), 2000000);
    try expect_resolved(rt, try call(rt, handle, "truncate", &.{number(3)}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "XYl",
    );
    // The handle's own streams read and write the file without closing the
    // descriptor when they end.
    const read_stream = try call(rt, handle, "createReadStream", &.{
        make_options(rt, &.{
            .{ .name = "encoding", .value = text(rt, "utf8") },
            .{ .name = "start", .value = number(0) },
        }),
    });
    try expect_instance(rt, read_stream, try property(rt, fs, "ReadStream"));
    const data_held = make_held(rt);
    const end_held = make_held(rt);
    _ = try call(rt, read_stream, "on", &.{ text(rt, "data"), recorder(rt, data_held) });
    _ = try call(rt, read_stream, "on", &.{ text(rt, "end"), recorder(rt, end_held) });
    try run_loop(rt);
    try expect_text(rt, try held_value(rt, data_held, "text"), "XYl");
    try expect_number(try held_value(rt, end_held, "calls"), 1);
    const web_stream = try call(rt, handle, "readableWebStream", &.{});
    try testing.expect(value_module.is_object(web_stream));
    try testing.expect(object.is_callable(try property(rt, web_stream, "getReader")));
    try expect_resolved(rt, try call(rt, handle, "close", &.{}));
    // A closed handle rejects its operations with EBADF, and closing again
    // still gives a promise.
    const closed_stat = try track_promise(rt, try call(rt, handle, "stat", &.{}));
    try run_loop(rt);
    _ = try expect_rejected(rt, closed_stat, "EBADF");
    try expect_resolved(rt, try call(rt, handle, "close", &.{}));
    // readFile and readLines on a fresh handle read from the start.
    const lines_file = path_in(rt, base, "lines.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ lines_file, text(rt, "one\ntwo\r\nthree") });
    const lines_opened = try track_call(rt, promises, "open", &.{
        lines_file,
        text(rt, "r"),
    });
    try run_loop(rt);
    const lines_handle = try expect_fulfilled(rt, lines_opened);
    const whole = switch (try await_promise(
        rt,
        try call(rt, lines_handle, "readFile", &.{text(rt, "utf8")}),
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try expect_text(rt, whole, "one\ntwo\r\nthree");
    try expect_resolved(rt, try call(rt, lines_handle, "close", &.{}));
    const lines_opened_two = try track_call(rt, promises, "open", &.{
        lines_file,
        text(rt, "r"),
    });
    try run_loop(rt);
    const lines_handle_two = try expect_fulfilled(rt, lines_opened_two);
    const lines = try call(rt, lines_handle_two, "readLines", &.{});
    const async_iterator = runtime_state.well_known_symbol(rt, .async_iterator);
    const self_method = try object.get_property(rt, lines, async_iterator);
    try testing.expect(object.is_callable(self_method));
    const collected = node_shared.make_array(rt);
    while (true) {
        const step = switch (try await_promise(rt, try call(rt, lines, "next", &.{}))) {
            .value => |value| value,
            .thrown => return error.TestUnexpectedThrow,
        };
        if ((try property(rt, step, "done")) == true_value) {
            break;
        }
        _ = try node_shared.array_push(rt, collected, try property(rt, step, "value"));
        try testing.expect(array.length_of(collected) <= 3);
    }
    try expect_text(rt, try element(rt, collected, 0), "one");
    try expect_text(rt, try element(rt, collected, 1), "two");
    try expect_text(rt, try element(rt, collected, 2), "three");
    try expect_resolved(rt, try call(rt, lines_handle_two, "close", &.{}));
    // A write stream from a handle writes through its descriptor.
    const write_opened = try track_call(rt, promises, "open", &.{
        path_in(rt, base, "handle-write.txt"),
        text(rt, "w"),
    });
    try run_loop(rt);
    const write_handle = try expect_fulfilled(rt, write_opened);
    const write_stream = try call(rt, write_handle, "createWriteStream", &.{});
    try expect_instance(rt, write_stream, try property(rt, fs, "WriteStream"));
    const finish_held = make_held(rt);
    _ = try call(rt, write_stream, "on", &.{ text(rt, "finish"), recorder(rt, finish_held) });
    _ = try call(rt, write_stream, "end", &.{text(rt, "streamed")});
    try run_loop(rt);
    try expect_number(try held_value(rt, finish_held, "calls"), 1);
    try expect_resolved(rt, try call(rt, write_handle, "close", &.{}));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{
            path_in(rt, base, "handle-write.txt"),
            text(rt, "utf8"),
        }),
        "streamed",
    );
}

//
// Checks createReadStream and createWriteStream: their properties, open,
// data, end, finish and close events, start and end options, descriptor
// options, the constructors, and a missing file's error event.
//
test "file streams write, read and report their state" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const buffer = modules.export_of("node:buffer", "Buffer");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "stream.txt");
    // A write stream holds its path, flags and mode, is pending before it
    // opens, and writes the chunks it is given.
    const output = try call(rt, fs, "createWriteStream", &.{
        file,
        make_options(rt, &.{.{ .name = "mode", .value = number(0o640) }}),
    });
    try expect_instance(rt, output, try property(rt, fs, "WriteStream"));
    try expect_instance(rt, output, modules.export_of("node:stream", "Writable"));
    try testing.expectEqual(file, try property(rt, output, "path"));
    try expect_text(rt, try property(rt, output, "flags"), "w");
    try expect_number(try property(rt, output, "mode"), 0o640);
    try testing.expectEqual(true_value, try property(rt, output, "pending"));
    try expect_number(try property(rt, output, "bytesWritten"), 0);
    try testing.expectEqual(null_value, try property(rt, output, "fd"));
    try testing.expect(object.is_callable(try property(rt, output, "write")));
    try testing.expect(object.is_callable(try property(rt, output, "end")));
    try testing.expect(object.is_callable(try property(rt, output, "close")));
    const open_held = make_held(rt);
    const ready_held = make_held(rt);
    const finish_held = make_held(rt);
    const close_held = make_held(rt);
    const error_held = make_held(rt);
    _ = try call(rt, output, "on", &.{ text(rt, "open"), recorder(rt, open_held) });
    _ = try call(rt, output, "on", &.{ text(rt, "ready"), recorder(rt, ready_held) });
    _ = try call(rt, output, "on", &.{ text(rt, "finish"), recorder(rt, finish_held) });
    _ = try call(rt, output, "on", &.{ text(rt, "close"), recorder(rt, close_held) });
    _ = try call(rt, output, "on", &.{ text(rt, "error"), recorder(rt, error_held) });
    _ = try call(rt, output, "write", &.{text(rt, "line one\n")});
    _ = try call(rt, output, "write", &.{try buffer_of(rt, buffer, "line two\n")});
    const end_held = make_held(rt);
    _ = try call(rt, output, "end", &.{ text(rt, "line three\n"), recorder(rt, end_held) });
    try run_loop(rt);
    try expect_number(try held_value(rt, open_held, "calls"), 1);
    try testing.expect(value_module.is_number(try held_value(rt, open_held, "arg0")));
    try expect_number(try held_value(rt, ready_held, "calls"), 1);
    try expect_number(try held_value(rt, finish_held, "calls"), 1);
    try expect_number(try held_value(rt, close_held, "calls"), 1);
    try expect_number(try held_value(rt, error_held, "calls"), 0);
    try expect_number(try held_value(rt, end_held, "calls"), 1);
    try expect_number(try property(rt, output, "bytesWritten"), 29);
    try testing.expectEqual(false_value, try property(rt, output, "pending"));
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "line one\nline two\nline three\n",
    );
    // A read stream in small chunks gives the file in pieces, counts its
    // bytes, and ends.
    const input = try call(rt, fs, "createReadStream", &.{
        file,
        make_options(rt, &.{
            .{ .name = "encoding", .value = text(rt, "utf8") },
            .{ .name = "highWaterMark", .value = number(4) },
        }),
    });
    try expect_instance(rt, input, try property(rt, fs, "ReadStream"));
    try expect_instance(rt, input, modules.export_of("node:stream", "Readable"));
    try testing.expectEqual(file, try property(rt, input, "path"));
    try expect_text(rt, try property(rt, input, "flags"), "r");
    try expect_number(try property(rt, input, "mode"), 0o666);
    try testing.expectEqual(true_value, try property(rt, input, "pending"));
    try expect_number(try property(rt, input, "bytesRead"), 0);
    try testing.expectEqual(undefined_value, try property(rt, input, "start"));
    try testing.expectEqual(undefined_value, try property(rt, input, "end"));
    const data_held = make_held(rt);
    const end_read_held = make_held(rt);
    const close_read_held = make_held(rt);
    _ = try call(rt, input, "on", &.{ text(rt, "data"), recorder(rt, data_held) });
    _ = try call(rt, input, "on", &.{ text(rt, "end"), recorder(rt, end_read_held) });
    _ = try call(rt, input, "on", &.{ text(rt, "close"), recorder(rt, close_read_held) });
    try run_loop(rt);
    const data_calls = value_module.to_number_unchecked(try held_value(rt, data_held, "calls"));
    try testing.expect(data_calls > 1);
    try expect_text(rt, try held_value(rt, data_held, "text"), "line one\nline two\nline three\n");
    try expect_number(try held_value(rt, end_read_held, "calls"), 1);
    try expect_number(try held_value(rt, close_read_held, "calls"), 1);
    try expect_number(try property(rt, input, "bytesRead"), 29);
    try testing.expectEqual(false_value, try property(rt, input, "pending"));
    // Start and end options read a slice of the file.
    const slice = try call(rt, fs, "createReadStream", &.{
        file,
        make_options(rt, &.{
            .{ .name = "encoding", .value = text(rt, "utf8") },
            .{ .name = "start", .value = number(5) },
            .{ .name = "end", .value = number(7) },
        }),
    });
    try expect_number(try property(rt, slice, "start"), 5);
    try expect_number(try property(rt, slice, "end"), 7);
    try expect_number(try property(rt, slice, "pos"), 5);
    const slice_held = make_held(rt);
    _ = try call(rt, slice, "on", &.{ text(rt, "data"), recorder(rt, slice_held) });
    try run_loop(rt);
    try expect_text(rt, try held_value(rt, slice_held, "text"), "one");
    try expect_number(try property(rt, slice, "bytesRead"), 3);
    try expect_number(try property(rt, slice, "pos"), 8);
    // Without an encoding the chunks are Buffers.
    const raw_input = try call(rt, fs, "createReadStream", &.{file});
    const raw_held = make_held(rt);
    _ = try call(rt, raw_input, "on", &.{ text(rt, "data"), recorder(rt, raw_held) });
    try run_loop(rt);
    const raw_chunk = try held_value(rt, raw_held, "arg0");
    try testing.expectEqual(true_value, try call(rt, buffer, "isBuffer", &.{raw_chunk}));
    // The constructors make the same streams, and a descriptor option
    // streams through a descriptor the stream does not close.
    const read_class = try property(rt, fs, "ReadStream");
    const made_read = try function.construct(rt, read_class, &.{
        file,
        make_options(rt, &.{.{ .name = "encoding", .value = text(rt, "utf8") }}),
    }, read_class);
    try expect_instance(rt, made_read, read_class);
    const made_held = make_held(rt);
    _ = try call(rt, made_read, "on", &.{ text(rt, "data"), recorder(rt, made_held) });
    try run_loop(rt);
    try expect_text(
        rt,
        try held_value(rt, made_held, "text"),
        "line one\nline two\nline three\n",
    );
    const fd = try call(rt, fs, "openSync", &.{ file, text(rt, "r") });
    const fd_stream = try call(rt, fs, "createReadStream", &.{
        null_value,
        make_options(rt, &.{
            .{ .name = "fd", .value = fd },
            .{ .name = "encoding", .value = text(rt, "utf8") },
            .{ .name = "autoClose", .value = false_value },
        }),
    });
    try testing.expectEqual(fd, try property(rt, fd_stream, "fd"));
    const fd_held = make_held(rt);
    _ = try call(rt, fd_stream, "on", &.{ text(rt, "data"), recorder(rt, fd_held) });
    try run_loop(rt);
    try expect_text(
        rt,
        try held_value(rt, fd_held, "text"),
        "line one\nline two\nline three\n",
    );
    const still_open = try call(rt, fs, "fstatSync", &.{fd});
    try expect_number(try property(rt, still_open, "size"), 29);
    _ = try call(rt, fs, "closeSync", &.{fd});
    const write_class = try property(rt, fs, "WriteStream");
    const made_write_file = path_in(rt, base, "made-write.txt");
    const made_write = try function.construct(rt, write_class, &.{made_write_file}, write_class);
    try expect_instance(rt, made_write, write_class);
    const made_finish = make_held(rt);
    _ = try call(rt, made_write, "on", &.{ text(rt, "finish"), recorder(rt, made_finish) });
    _ = try call(rt, made_write, "end", &.{text(rt, "made")});
    try run_loop(rt);
    try expect_number(try held_value(rt, made_finish, "calls"), 1);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ made_write_file, text(rt, "utf8") }),
        "made",
    );
    // Append flags add to a file instead of replacing it.
    const appending = try call(rt, fs, "createWriteStream", &.{
        made_write_file,
        make_options(rt, &.{.{ .name = "flags", .value = text(rt, "a") }}),
    });
    try expect_text(rt, try property(rt, appending, "flags"), "a");
    _ = try call(rt, appending, "end", &.{text(rt, "!")});
    try run_loop(rt);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ made_write_file, text(rt, "utf8") }),
        "made!",
    );
    // A missing file gives an error event with node's error, then close.
    const missing = path_in(rt, base, "missing.txt");
    const bad_input = try call(rt, fs, "createReadStream", &.{missing});
    const bad_error_held = make_held(rt);
    const bad_close_held = make_held(rt);
    _ = try call(rt, bad_input, "on", &.{ text(rt, "error"), recorder(rt, bad_error_held) });
    _ = try call(rt, bad_input, "on", &.{ text(rt, "close"), recorder(rt, bad_close_held) });
    try run_loop(rt);
    try expect_number(try held_value(rt, bad_error_held, "calls"), 1);
    const stream_error = try held_value(rt, bad_error_held, "arg0");
    try expect_text(rt, try property(rt, stream_error, "code"), "ENOENT");
    try expect_text(rt, try property(rt, stream_error, "syscall"), "open");
    try testing.expectEqual(missing, try property(rt, stream_error, "path"));
    try expect_number(try held_value(rt, bad_close_held, "calls"), 1);
    // Bad stream options throw at the call.
    const bad_flags = call_outcome(rt, fs, "createReadStream", &.{
        file,
        make_options(rt, &.{.{ .name = "flags", .value = text(rt, "bogus") }}),
    });
    _ = try expect_error(rt, bad_flags, "TypeError", "ERR_INVALID_ARG_VALUE");
    const bad_path = call_outcome(rt, fs, "createWriteStream", &.{number(123)});
    _ = try expect_error(rt, bad_path, "TypeError", "ERR_INVALID_ARG_TYPE");
    // Closing a read stream calls back.
    const closing = try call(rt, fs, "createReadStream", &.{file});
    const closing_held = make_held(rt);
    _ = try call(rt, closing, "close", &.{recorder(rt, closing_held)});
    try run_loop(rt);
    try expect_number(try held_value(rt, closing_held, "calls"), 1);
}

//
// Checks Utf8Stream: writing buffered text to its destination, flush and
// flushSync, reopen, the append and mkdir options, and ending the stream.
//
test "Utf8Stream buffers text to a file" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "log.txt");
    const utf8_class = try property(rt, fs, "Utf8Stream");
    const stream = try function.construct(rt, utf8_class, &.{
        make_options(rt, &.{
            .{ .name = "dest", .value = file },
            .{ .name = "minLength", .value = number(4) },
        }),
    }, utf8_class);
    try expect_instance(rt, stream, utf8_class);
    try expect_instance(rt, stream, modules.export_of("node:stream", "Writable"));
    for ([_][]const u8{ "write", "end", "flush", "flushSync", "reopen", "on" }) |name| {
        try testing.expect(object.is_callable(try property(rt, stream, name)));
    }
    _ = try call(rt, stream, "write", &.{text(rt, "ab")});
    _ = try call(rt, stream, "flushSync", &.{});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "ab",
    );
    _ = try call(rt, stream, "write", &.{text(rt, "cd")});
    const flush_held = make_held(rt);
    _ = try call(rt, stream, "flush", &.{recorder(rt, flush_held)});
    try run_loop(rt);
    try expect_number(try held_value(rt, flush_held, "calls"), 1);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
        "abcd",
    );
    const ready_held = make_held(rt);
    _ = try call(rt, stream, "on", &.{ text(rt, "ready"), recorder(rt, ready_held) });
    _ = try call(rt, stream, "reopen", &.{});
    try expect_number(try held_value(rt, ready_held, "calls"), 1);
    _ = try call(rt, stream, "write", &.{text(rt, "ef")});
    _ = try call(rt, stream, "flushSync", &.{});
    const after_reopen = try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") });
    const after_text = try text_of(rt, after_reopen);
    try testing.expect(std.mem.endsWith(u8, after_text, "ef"));
    const end_held = make_held(rt);
    _ = try call(rt, stream, "end", &.{ text(rt, "gh"), recorder(rt, end_held) });
    try run_loop(rt);
    try expect_number(try held_value(rt, end_held, "calls"), 1);
    const final_text = try text_of(
        rt,
        try call(rt, fs, "readFileSync", &.{ file, text(rt, "utf8") }),
    );
    try testing.expect(std.mem.endsWith(u8, final_text, "efgh"));
    // The append option adds to an existing file, and mkdir makes the
    // destination folder.
    const nested_file = path_in(rt, base, "made/deep/log.txt");
    const appending = try function.construct(rt, utf8_class, &.{
        make_options(rt, &.{
            .{ .name = "dest", .value = nested_file },
            .{ .name = "mkdir", .value = true_value },
            .{ .name = "append", .value = true_value },
        }),
    }, utf8_class);
    _ = try call(rt, appending, "write", &.{text(rt, "first")});
    _ = try call(rt, appending, "flushSync", &.{});
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ nested_file, text(rt, "utf8") }),
        "first",
    );
    _ = try call(rt, appending, "end", &.{});
    try run_loop(rt);
    const appending_two = try function.construct(rt, utf8_class, &.{
        make_options(rt, &.{
            .{ .name = "dest", .value = nested_file },
            .{ .name = "append", .value = true_value },
        }),
    }, utf8_class);
    _ = try call(rt, appending_two, "end", &.{text(rt, " second")});
    try run_loop(rt);
    try expect_text(
        rt,
        try call(rt, fs, "readFileSync", &.{ nested_file, text(rt, "utf8") }),
        "first second",
    );
    // A flush method on an object the class did not make throws node's
    // invalid-this error.
    const prototype = try property(rt, utf8_class, "prototype");
    const flush = try property(rt, prototype, "flushSync");
    const wrong_this = test_runtime.outcome_of(
        rt,
        function.call(rt, flush, object.create_plain_object(rt), &.{}),
    );
    _ = try expect_error(rt, wrong_this, "TypeError", "ERR_INVALID_THIS");
}

//
// Records a watch event and closes the watcher held in the state, so the
// polling timer stops and the test loop can finish.
//
fn watch_listener_body(
    rt: *Runtime,
    native: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = try record_body(rt, native);
    const held = node_shared.state_of(native);
    const watcher = try node_shared.state_get(rt, held, "watcher");
    if (value_module.is_object(watcher)) {
        _ = try node_shared.call_method(rt, watcher, "close", &.{});
    }
    return undefined_value;
}

//
// Records a watchFile event and unwatches the file held in the state, so
// the polling timer stops and the test loop can finish.
//
fn watch_file_listener_body(
    rt: *Runtime,
    native: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = try record_body(rt, native);
    const held = node_shared.state_of(native);
    const fs = try node_shared.state_get(rt, held, "fs");
    const path = try node_shared.state_get(rt, held, "path");
    const self = try node_shared.state_get(rt, held, "self");
    _ = try node_shared.call_method(rt, fs, "unwatchFile", &.{ path, self });
    return undefined_value;
}

//
// Pumps the loop until a recorder has been called, giving up after a
// bounded number of turns so a watcher that never fires fails the test
// instead of waiting for good.
//
fn pump_until_called(rt: *Runtime, held: Value) !void {
    var rounds: u32 = 0;
    while (rounds < 250) : (rounds += 1) {
        const calls = try held_value(rt, held, "calls");
        if (value_module.to_number_unchecked(calls) > 0) {
            return;
        }
        try pump_once(rt);
    }
    return error.TestUnexpectedResult;
}

//
// Checks watch, watchFile, unwatchFile and the fs/promises watch iterator
// on a temporary file changed while it is watched.
//
test "watchers report changes to a file" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const fs = modules.export_of("node:fs", "default");
    const promises = modules.export_of("node:fs/promises", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var base_buffer: [256]u8 = undefined;
    const base = try base_path(&temporary, &base_buffer);
    const file = path_in(rt, base, "watched.txt");
    _ = try call(rt, fs, "writeFileSync", &.{ file, text(rt, "one") });
    // fs.watch gives a watcher with close, ref and unref, and calls its
    // listener and its change listeners with the event and file name.
    const watch_held = make_held(rt);
    const watch_listener = node_shared.make_plain_function(
        rt,
        watch_listener_body,
        "listener",
        2,
        watch_held,
    );
    const watcher = try call(rt, fs, "watch", &.{
        file,
        make_options(rt, &.{.{ .name = "interval", .value = number(5) }}),
        watch_listener,
    });
    node_shared.state_set(rt, watch_held, "watcher", watcher);
    for ([_][]const u8{ "close", "ref", "unref", "on", "emit" }) |name| {
        try testing.expect(object.is_callable(try property(rt, watcher, name)));
    }
    try testing.expectEqual(watcher, try call(rt, watcher, "unref", &.{}));
    try testing.expectEqual(watcher, try call(rt, watcher, "ref", &.{}));
    const change_held = make_held(rt);
    const close_held = make_held(rt);
    _ = try call(rt, watcher, "on", &.{ text(rt, "change"), recorder(rt, change_held) });
    _ = try call(rt, watcher, "on", &.{ text(rt, "close"), recorder(rt, close_held) });
    _ = try call(rt, fs, "appendFileSync", &.{ file, text(rt, "!") });
    try pump_until_called(rt, watch_held);
    try expect_number(try held_value(rt, watch_held, "calls"), 1);
    try expect_text(rt, try held_value(rt, watch_held, "arg0"), "change");
    try expect_text(rt, try held_value(rt, watch_held, "arg1"), "watched.txt");
    try expect_number(try held_value(rt, change_held, "calls"), 1);
    try expect_text(rt, try held_value(rt, change_held, "arg0"), "change");
    try expect_number(try held_value(rt, close_held, "calls"), 1);
    // Closing again is left alone.
    _ = try call(rt, watcher, "close", &.{});
    try expect_number(try held_value(rt, close_held, "calls"), 1);
    // watchFile calls its listener with current and previous Stats.
    const watch_file_held = make_held(rt);
    node_shared.state_set(rt, watch_file_held, "fs", fs);
    node_shared.state_set(rt, watch_file_held, "path", file);
    const watch_file_listener = node_shared.make_plain_function(
        rt,
        watch_file_listener_body,
        "listener",
        2,
        watch_file_held,
    );
    node_shared.state_set(rt, watch_file_held, "self", watch_file_listener);
    const stat_watcher = try call(rt, fs, "watchFile", &.{
        file,
        make_options(rt, &.{.{ .name = "interval", .value = number(5) }}),
        watch_file_listener,
    });
    for ([_][]const u8{ "ref", "unref", "on" }) |name| {
        try testing.expect(object.is_callable(try property(rt, stat_watcher, name)));
    }
    try testing.expectEqual(stat_watcher, try call(rt, stat_watcher, "ref", &.{}));
    _ = try call(rt, fs, "appendFileSync", &.{ file, text(rt, "?") });
    try pump_until_called(rt, watch_file_held);
    const current = try held_value(rt, watch_file_held, "arg0");
    const previous = try held_value(rt, watch_file_held, "arg1");
    try expect_instance(rt, current, try property(rt, fs, "Stats"));
    try expect_instance(rt, previous, try property(rt, fs, "Stats"));
    try expect_number(try property(rt, current, "size"), 5);
    try expect_number(try property(rt, previous, "size"), 4);
    try testing.expectEqual(true_value, try call(rt, current, "isFile", &.{}));
    // unwatchFile without a listener stops the watcher for the path, and
    // unwatching a path nobody watches is left alone.
    const stopped_held = make_held(rt);
    _ = try call(rt, fs, "watchFile", &.{
        file,
        make_options(rt, &.{.{ .name = "interval", .value = number(5) }}),
        recorder(rt, stopped_held),
    });
    try testing.expectEqual(undefined_value, try call(rt, fs, "unwatchFile", &.{file}));
    _ = try call(rt, fs, "appendFileSync", &.{ file, text(rt, ".") });
    var rounds: u32 = 0;
    while (rounds < 5) : (rounds += 1) {
        try pump_once(rt);
    }
    try expect_number(try held_value(rt, stopped_held, "calls"), 0);
    try testing.expectEqual(
        undefined_value,
        try call(rt, fs, "unwatchFile", &.{path_in(rt, base, "never.txt")}),
    );
    const unwatch_bad = call_outcome(rt, fs, "unwatchFile", &.{number(123)});
    _ = try expect_error(rt, unwatch_bad, "TypeError", "ERR_INVALID_ARG_TYPE");
    const watch_file_no_listener = call_outcome(rt, fs, "watchFile", &.{file});
    const listener_thrown = try expect_error(
        rt,
        watch_file_no_listener,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const listener_message = try text_of(rt, try property(rt, listener_thrown, "message"));
    try testing.expect(std.mem.indexOf(u8, listener_message, "\"listener\"") != null);
    // The fs/promises watch iterator gives the next event as a promise.
    const iterator = try call(rt, promises, "watch", &.{
        file,
        make_options(rt, &.{.{ .name = "interval", .value = number(5) }}),
    });
    const async_iterator = runtime_state.well_known_symbol(rt, .async_iterator);
    const self_method = try object.get_property(rt, iterator, async_iterator);
    try testing.expect(object.is_callable(self_method));
    try testing.expectEqual(iterator, try function.call(rt, self_method, iterator, &.{}));
    const next_held = try track_promise(rt, try call(rt, iterator, "next", &.{}));
    _ = try call(rt, fs, "appendFileSync", &.{ file, text(rt, "x") });
    rounds = 0;
    while (rounds < 250) : (rounds += 1) {
        const settled = try held_value(rt, next_held, "settled");
        if (!string.equals_latin1(rt, settled, "pending")) {
            break;
        }
        try pump_once(rt);
    }
    const step = try expect_fulfilled(rt, next_held);
    try testing.expectEqual(false_value, try property(rt, step, "done"));
    const event = try property(rt, step, "value");
    try expect_text(rt, try property(rt, event, "eventType"), "change");
    try expect_text(rt, try property(rt, event, "filename"), "watched.txt");
    const returned = switch (try await_promise(rt, try call(rt, iterator, "return", &.{}))) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expectEqual(true_value, try property(rt, returned, "done"));
    // A path of the wrong kind throws for watch and for promises watch.
    const watch_bad = call_outcome(rt, fs, "watch", &.{number(123)});
    _ = try expect_error(rt, watch_bad, "TypeError", "ERR_INVALID_ARG_TYPE");
    const promises_watch_bad = call_outcome(rt, promises, "watch", &.{number(123)});
    _ = try expect_error(rt, promises_watch_bad, "TypeError", "ERR_INVALID_ARG_TYPE");
}

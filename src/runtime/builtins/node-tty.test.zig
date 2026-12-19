//
// Tests node-tty.zig: the tty object's properties, function names, lengths
// and descriptors, the escape sequences, the colour depth an environment
// gives, descriptor validation, and the ReadStream and WriteStream classes
// over a Duplex the tests make, against a full runtime. The streams sit
// over a pipe the tests make, so no answer depends on what the test
// runner's own standard streams are. The platform layer facts themselves
// are the platform layer's to test.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const node_tty = @import("node-tty.zig");
const object = @import("../object.zig");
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
// The two ends of a pipe a test makes for its streams: the descriptor
// numbers the constructors take, and on Windows the pipe handles behind
// the standard stream descriptors, which close_pipe closes.
//
const PipeEnds = struct {
    //
    // The descriptor of the pipe's reading end.
    //
    read: f64,

    //
    // The descriptor of the pipe's writing end.
    //
    write: f64,

    //
    // The Windows handle of the reading end, or zero elsewhere.
    //
    read_handle: u64,

    //
    // The Windows handle of the writing end, or zero elsewhere.
    //
    write_handle: u64,
};

//
// Makes a pipe and returns its ends. On Windows the pipe handles become
// the runtime's standard input, output and error handles, so descriptors
// 0, 1 and 2 name the pipe, as they are the only descriptors the platform
// layer holds handles for there.
//
fn make_pipe(rt: *Runtime) !PipeEnds {
    if (builtin.os.tag == .windows) {
        const create_pipe = struct {
            extern "kernel32" fn CreatePipe(
                *u64,
                *u64,
                ?*anyopaque,
                u32,
            ) callconv(.winapi) i32;
        }.CreatePipe;
        var read_handle: u64 = 0;
        var write_handle: u64 = 0;
        const made = create_pipe(&read_handle, &write_handle, null, 0);
        try testing.expect(made != 0);
        try testing.expect(read_handle != 0);
        try testing.expect(write_handle != 0);
        rt.platform.standard_input = read_handle;
        rt.platform.standard_output = write_handle;
        rt.platform.standard_error = write_handle;
        return .{
            .read = 0,
            .write = 1,
            .read_handle = read_handle,
            .write_handle = write_handle,
        };
    }
    var descriptors: [2]std.posix.fd_t = undefined;
    const made = std.posix.system.pipe(&descriptors);
    try testing.expectEqual(@as(@TypeOf(made), 0), made);
    try testing.expect(descriptors[0] >= 0);
    try testing.expect(descriptors[1] >= 0);
    return .{
        .read = @floatFromInt(descriptors[0]),
        .write = @floatFromInt(descriptors[1]),
        .read_handle = 0,
        .write_handle = 0,
    };
}

//
// Closes both ends of a pipe make_pipe made.
//
fn close_pipe(pipe: PipeEnds) void {
    if (builtin.os.tag == .windows) {
        const close_handle = struct {
            extern "kernel32" fn CloseHandle(u64) callconv(.winapi) i32;
        }.CloseHandle;
        _ = close_handle(pipe.read_handle);
        _ = close_handle(pipe.write_handle);
        return;
    }
    _ = std.posix.system.close(@intFromFloat(pipe.read));
    _ = std.posix.system.close(@intFromFloat(pipe.write));
}

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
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
// Returns the own enumerable string keys of `target` in Object.keys order, as
// an array value.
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
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Checks a function's name and length.
//
fn expect_name_length(rt: *Runtime, target: Value, name: []const u8, length: f64) !void {
    try expect_text(rt, try property(rt, target, "name"), name);
    try expect_number(try property(rt, target, "length"), length);
}


//
// Returns the error a throwing call left pending, clearing it for the next
// call.
//
fn take_thrown(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return thrown;
}

//
// Checks that the error a throwing call left pending holds `code`.
//
fn expect_thrown_code(rt: *Runtime, code: []const u8) !void {
    const thrown = take_thrown(rt);
    try expect_text(rt, try property(rt, thrown, "code"), code);
}

//
// One name and value pair of an environment object the tests make.
//
const EnvPair = struct { name: []const u8, value: Value };

//
// Makes an environment object from name and value pairs, as getColorDepth
// and hasColors take one.
//
fn make_env(rt: *Runtime, pairs: []const EnvPair) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        node_shared.define_data(rt, made, pair.name, pair.value, 7);
    }
    return made;
}

//
// Makes a process global for the tests, with nextTick queueing its callback
// and argument in the state and emitWarning recording its message there, and
// gives the state back.
//
fn install_process(rt: *Runtime, state: Value) Value {
    node_shared.state_set(rt, state, "tickQueue", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "warnings", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "callbackArgs", node_shared.make_array(rt));
    const process = object.create_plain_object(rt);
    const tick = node_shared.make_plain_function(rt, next_tick_body, "nextTick", 1, state);
    node_shared.define_data(rt, process, "nextTick", tick, 7);
    const warn = node_shared.make_plain_function(rt, emit_warning_body, "emitWarning", 1, state);
    node_shared.define_data(rt, process, "emitWarning", warn, 7);
    const env = object.create_plain_object(rt);
    node_shared.define_data(rt, process, "env", env, 7);
    node_shared.define_global(rt, "process", process, false);
    return process;
}

//
// process.nextTick for the tests: queues the callback and its argument in
// the state for drain_ticks.
//
fn next_tick_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, define.argument(call, 0));
    _ = try node_shared.array_push(rt, entry, define.argument(call, 1));
    _ = try node_shared.array_push(rt, queue, entry);
    return undefined_value;
}

//
// process.emitWarning for the tests: records the message in the state.
//
fn emit_warning_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const warnings = try node_shared.state_get(rt, state, "warnings");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, define.argument(call, 0));
    _ = try node_shared.array_push(rt, entry, define.argument(call, 1));
    _ = try node_shared.array_push(rt, warnings, entry);
    return undefined_value;
}

//
// A callback for the tests: records its argument in the state.
//
fn record_callback_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const args = try node_shared.state_get(rt, state, "callbackArgs");
    _ = try node_shared.array_push(rt, args, define.argument(call, 0));
    return undefined_value;
}

//
// Runs every queued tick turn, including turns queued while draining.
//
fn drain_ticks(rt: *Runtime, state: Value) !void {
    const queue = try node_shared.state_get(rt, state, "tickQueue");
    var rounds: u64 = 0;
    while (try node_shared.array_length(rt, queue) > 0 and rounds < 1000) : (rounds += 1) {
        const entry = try node_shared.array_at(rt, queue, 0);
        _ = try node_shared.array_remove_at(rt, queue, 0);
        const callback = try node_shared.array_at(rt, entry, 0);
        const argument = try node_shared.array_at(rt, entry, 1);
        _ = try function.call(rt, callback, undefined_value, &.{argument});
    }
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, queue));
}

//
// Returns the entry at `index` of an array value.
//
fn entry_at(rt: *Runtime, list: Value, index: u64) !Value {
    return node_shared.array_at(rt, list, index);
}

//
// Makes the shared state the module's functions hold, with the real error
// constructors from node:internal/errors and a Duplex and Buffer the tests
// make in place of node:stream's and node:buffer's.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_OUT_OF_RANGE",
    };
    for (names) |name| {
        const value = try node_shared.state_get(rt, errors_state, name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(rt, state, "Duplex", make_duplex(rt, state));
    node_shared.state_set(rt, state, "Buffer", make_buffer(rt, state));
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    return state;
}

//
// Makes a Duplex class for the tests: its constructor gives an object with
// the options it was given, a written array its write method records chunks
// in, and push, destroy, on and emit methods that record their calls.
//
fn make_duplex(rt: *Runtime, state: Value) Value {
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        duplex_constructor_body,
        "Duplex",
        1,
        prototype,
        0,
        state,
    );
    return constructor;
}

//
// The Duplex constructor for the tests: an object holding its options and a
// written array, with write, push, destroy, on and emit methods.
//
fn duplex_constructor_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Duplex");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const data = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "options", define.argument(call, 0), data);
    node_shared.define_data(rt, made, "written", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "writeCalls", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "emitted", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "pushed", node_shared.make_array(rt), data);
    node_shared.define_data(rt, made, "destroyedWith", node_shared.make_array(rt), data);
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "write", .body = duplex_write_body, .length = 3 },
        .{ .name = "push", .body = duplex_push_body, .length = 1 },
        .{ .name = "destroy", .body = duplex_destroy_body, .length = 1 },
        .{ .name = "on", .body = duplex_record_body, .length = 2 },
        .{ .name = "emit", .body = duplex_emit_body, .length = 1 },
    };
    inline for (methods) |method| {
        const made_method = node_shared.make_plain_function(
            rt,
            method.body,
            method.name,
            method.length,
            state,
        );
        node_shared.define_data(rt, made, method.name, made_method, data);
    }
    return made;
}

//
// The write method of a Duplex the tests made: records the chunk in its
// written array, calls the callback where one is given and gives true.
//
fn duplex_write_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const written = try property(rt, call.this, "written");
    _ = try node_shared.array_push(rt, written, define.argument(call, 0));
    const calls = try property(rt, call.this, "writeCalls");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, define.argument(call, 0));
    _ = try node_shared.array_push(rt, entry, define.argument(call, 1));
    _ = try node_shared.array_push(rt, calls, entry);
    const callback = define.argument(call, 1);
    if (object.is_callable(callback)) {
        _ = try function.call(rt, callback, call.this, &.{});
    }
    return value_module.true_value;
}

//
// The emit method of a Duplex the tests made: records the event and its
// argument in its emitted array and gives true.
//
fn duplex_emit_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const emitted = try property(rt, call.this, "emitted");
    const entry = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, entry, define.argument(call, 0));
    _ = try node_shared.array_push(rt, entry, define.argument(call, 1));
    _ = try node_shared.array_push(rt, emitted, entry);
    return value_module.true_value;
}

//
// A _handle setRawMode for the tests: records the mode in the handle's modes
// array and gives its errorValue back, or zero where it holds none.
//
fn handle_set_raw_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const modes = try property(rt, call.this, "modes");
    _ = try node_shared.array_push(rt, modes, define.argument(call, 0));
    const failed = try property(rt, call.this, "errorValue");
    if (failed == undefined_value) {
        return value_module.from_number(0);
    }
    return failed;
}

//
// A _handle getWindowSize for the tests: fills the size array from the
// handle's columns and rows and gives its errorValue back, or zero where it
// holds none.
//
fn handle_size_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const failed = try property(rt, call.this, "errorValue");
    if (failed != undefined_value) {
        return failed;
    }
    const size = define.argument(call, 0);
    try node_shared.array_set(rt, size, 0, try property(rt, call.this, "columns"));
    try node_shared.array_set(rt, size, 1, try property(rt, call.this, "rows"));
    return value_module.from_number(0);
}

//
// Makes a _handle object for the tests, with setRawMode and getWindowSize
// methods and a modes array.
//
fn make_handle(rt: *Runtime, state: Value) Value {
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "modes", node_shared.make_array(rt), 7);
    const set_raw = node_shared.make_plain_function(
        rt,
        handle_set_raw_body,
        "setRawMode",
        1,
        state,
    );
    node_shared.define_data(rt, made, "setRawMode", set_raw, 7);
    const size = node_shared.make_plain_function(rt, handle_size_body, "getWindowSize", 1, state);
    node_shared.define_data(rt, made, "getWindowSize", size, 7);
    return made;
}

//
// A recording method of a Duplex the tests made: gives the stream back.
//
fn duplex_record_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return call.this;
}

//
// The push method of a Duplex the tests made: records the chunk in its
// pushed array and gives true.
//
fn duplex_push_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const pushed = try property(rt, call.this, "pushed");
    _ = try node_shared.array_push(rt, pushed, define.argument(call, 0));
    return value_module.true_value;
}

//
// The destroy method of a Duplex the tests made: records its argument in
// its destroyedWith array and gives the stream back.
//
fn duplex_destroy_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const destroyed = try property(rt, call.this, "destroyedWith");
    _ = try node_shared.array_push(rt, destroyed, define.argument(call, 0));
    return call.this;
}

//
// Makes a Buffer value for the tests: an object whose from function gives
// the text it was given back for a string, and for a backing store gives
// an object whose toString gives the bytes as Latin-1 text, so a test
// reads what conversion asked it.
//
fn make_buffer(rt: *Runtime, state: Value) Value {
    const made = object.create_plain_object(rt);
    const from = node_shared.make_plain_function(rt, buffer_from_body, "from", 2, state);
    const data = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "from", from, data);
    return made;
}

//
// Buffer.from for the tests: gives a string argument back, and for a
// backing store, offset and length gives an object holding the bytes as
// Latin-1 text in its text property, with a toString giving that text.
//
fn buffer_from_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const given = define.argument(call, 0);
    if (value_module.is_string(given)) {
        return given;
    }
    const state = node_shared.state_of(call);
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const view = try function.construct(
        rt,
        uint8_array,
        &.{ given, define.argument(call, 1), define.argument(call, 2) },
        uint8_array,
    );
    const length_value = try property(rt, view, "length");
    const length: u64 = @intFromFloat(value_module.to_number_unchecked(length_value));
    const gpa = std.testing.allocator;
    const bytes = gpa.alloc(u8, length) catch unreachable;
    defer gpa.free(bytes);
    var index: u64 = 0;
    while (index < length) {
        const byte = try object.get_property(rt, view, object.index_key(@intCast(index)));
        bytes[index] = @intCast(@as(u64, @intFromFloat(value_module.to_number_unchecked(byte))));
        index += 1;
    }
    const made = object.create_plain_object(rt);
    const data = property_table.attribute.default_data;
    node_shared.define_data(rt, made, "text", string.string_from_latin1(rt, bytes), data);
    const to_string = node_shared.make_plain_function(
        rt,
        buffer_to_string_body,
        "toString",
        1,
        state,
    );
    node_shared.define_data(rt, made, "toString", to_string, data);
    return made;
}

//
// toString for a Buffer the tests made: gives its text property back.
//
fn buffer_to_string_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    return property(rt, call.this, "text");
}

//
// Checks the tty object's keys, function names and lengths, and the classes'
// prototype methods in node's order with node's names, lengths and
// enumerable descriptors.
//
test "the tty object holds node's properties in node's order" {
    //
    // The object is ordinary, its keys are node's order, isatty is a plain
    // function of length one, ReadStream takes two arguments and WriteStream
    // one, and each prototype holds node's methods in node's order.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_tty.create_tty_object(rt, state);
    try testing.expectEqual(
        runtime_state.intrinsic(rt, .object_prototype),
        try object.get_prototype_of(rt, made),
    );
    try expect_keys(rt, made, &node_tty.export_names);
    const isatty = try property(rt, made, "isatty");
    try expect_name_length(rt, isatty, "isatty", 1);
    const read_stream = try property(rt, made, "ReadStream");
    try expect_name_length(rt, read_stream, "ReadStream", 2);
    const write_stream = try property(rt, made, "WriteStream");
    try expect_name_length(rt, write_stream, "WriteStream", 1);
    const read_prototype = try property(rt, read_stream, "prototype");
    try expect_keys(rt, read_prototype, &.{"setRawMode"});
    const set_raw = try property(rt, read_prototype, "setRawMode");
    try expect_name_length(rt, set_raw, "", 1);
    const write_prototype = try property(rt, write_stream, "prototype");
    try expect_keys(rt, write_prototype, &.{
        "isTTY",
        "getColorDepth",
        "hasColors",
        "_refreshSize",
        "cursorTo",
        "moveCursor",
        "clearLine",
        "clearScreenDown",
        "getWindowSize",
    });
    const cases = [_]struct { []const u8, []const u8, f64 }{
        .{ "getColorDepth", "getColorDepth", 0 },
        .{ "hasColors", "hasColors", 2 },
        .{ "_refreshSize", "", 0 },
        .{ "cursorTo", "", 3 },
        .{ "moveCursor", "", 3 },
        .{ "clearLine", "", 2 },
        .{ "clearScreenDown", "", 1 },
        .{ "getWindowSize", "", 0 },
    };
    for (cases) |case| {
        const method = try property(rt, write_prototype, case[0]);
        try expect_name_length(rt, method, case[1], case[2]);
    }
    try testing.expectEqual(value_module.true_value, try property(rt, write_prototype, "isTTY"));
    const object_global = try node_shared.read_global(rt, "Object");
    const descriptor = try node_shared.call_method(
        rt,
        object_global,
        "getOwnPropertyDescriptor",
        &.{ read_stream, text(rt, "prototype") },
    );
    try testing.expectEqual(value_module.true_value, try property(rt, descriptor, "writable"));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, descriptor, "enumerable"),
    );
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, descriptor, "configurable"),
    );
}

//
// Checks the escape sequences the builders write, for the coordinates and
// directions node's cursor functions take.
//
test "escape sequences match node's cursor functions" {
    //
    // cursorTo writes a row and column sequence, a column sequence alone and
    // no bytes with neither, and clearScreenDown is fixed.
    //
    var buffer: [128]u8 = undefined;
    var length = node_tty.cursor_to_sequence(&buffer, 2, 3);
    try testing.expectEqualStrings("\x1b[4;3H", buffer[0..length]);
    length = node_tty.cursor_to_sequence(&buffer, 2, null);
    try testing.expectEqualStrings("\x1b[3G", buffer[0..length]);
    length = node_tty.cursor_to_sequence(&buffer, null, null);
    try testing.expectEqual(@as(u32, 0), length);
    length = node_tty.cursor_to_sequence(&buffer, 0, 0);
    try testing.expectEqualStrings("\x1b[1;1H", buffer[0..length]);
    length = node_tty.clear_screen_down_sequence(&buffer);
    try testing.expectEqualStrings("\x1b[0J", buffer[0..length]);
}

//
// Checks the colour depth an environment gives and the counts a depth
// covers, for the values node's getColorDepth reads, through a WriteStream
// prototype method called with a plain receiver and an environment object.
//
//
// The error number a handle gives for ENOTTY: libuv's Windows code there, and the
// negated errno elsewhere.
//
const enotty: f64 = if (builtin.os.tag == .windows) -4029 else -25;

//
// Whether getColorDepth gives its depth from the environment pairs before
// it checks the platform: where FORCE_COLOR is set, NODE_DISABLE_COLORS or
// NO_COLOR is set and not empty, or TERM is dumb.
//
fn decided_before_platform(rt: *Runtime, pairs: []const EnvPair) bool {
    for (pairs) |pair| {
        if (std.mem.eql(u8, pair.name, "FORCE_COLOR")) {
            return true;
        }
        const is_text = value_module.is_string(pair.value);
        if (std.mem.eql(u8, pair.name, "TERM") and is_text and string.equals_latin1(rt, pair.value, "dumb")) {
            return true;
        }
        const disables = std.mem.eql(u8, pair.name, "NODE_DISABLE_COLORS") or std.mem.eql(u8, pair.name, "NO_COLOR");
        if (disables and !(is_text and string.equals_latin1(rt, pair.value, ""))) {
            return true;
        }
    }
    return false;
}

test "colour depth follows the environment" {
    //
    // FORCE_COLOR forces each depth and other values give one bit, the
    // disabling variables and a dumb TERM give one bit, TMUX, the CI names,
    // TeamCity, the terminal programs, COLORTERM and TERM give theirs in
    // node's order, a null environment throws reading FORCE_COLOR, and a
    // primitive environment throws at the TeamCity in check.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_tty.create_tty_object(rt, state);
    const write_stream = try property(rt, made, "WriteStream");
    const prototype = try property(rt, write_stream, "prototype");
    const get_depth = try property(rt, prototype, "getColorDepth");
    const receiver = object.create_plain_object(rt);
    const Case = struct { pairs: []const EnvPair, depth: f64 };
    const cases = [_]Case{
        .{ .pairs = &.{}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "1") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "true") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "2") }}, .depth = 8 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "3") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "0") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "false") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = text(rt, "4") }}, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "FORCE_COLOR", .value = value_module.from_number(1) },
        }, .depth = 1 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = value_module.true_value }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "FORCE_COLOR", .value = value_module.null_value }}, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "NODE_DISABLE_COLORS", .value = text(rt, "") },
            .{ .name = "TERM", .value = text(rt, "xterm") },
        }, .depth = 4 },
        .{ .pairs = &.{
            .{ .name = "NODE_DISABLE_COLORS", .value = text(rt, "1") },
            .{ .name = "TERM", .value = text(rt, "xterm") },
        }, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "NO_COLOR", .value = text(rt, "") },
            .{ .name = "TERM", .value = text(rt, "xterm") },
        }, .depth = 4 },
        .{ .pairs = &.{
            .{ .name = "NO_COLOR", .value = text(rt, "0") },
            .{ .name = "TERM", .value = text(rt, "xterm") },
        }, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "TERM", .value = text(rt, "dumb") },
            .{ .name = "COLORTERM", .value = text(rt, "truecolor") },
            .{ .name = "TMUX", .value = text(rt, "x") },
        }, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TMUX", .value = text(rt, "x") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TMUX", .value = text(rt, "") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TF_BUILD", .value = text(rt, "1") }}, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "TF_BUILD", .value = text(rt, "1") },
            .{ .name = "AGENT_NAME", .value = text(rt, "a") },
        }, .depth = 4 },
        .{ .pairs = &.{.{ .name = "CI", .value = text(rt, "true") }}, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "CI", .value = text(rt, "true") },
            .{ .name = "GITHUB_ACTIONS", .value = text(rt, "true") },
        }, .depth = 24 },
        .{ .pairs = &.{
            .{ .name = "CI", .value = text(rt, "true") },
            .{ .name = "TRAVIS", .value = text(rt, "true") },
        }, .depth = 8 },
        .{ .pairs = &.{
            .{ .name = "CI", .value = text(rt, "true") },
            .{ .name = "CI_NAME", .value = text(rt, "codeship") },
        }, .depth = 8 },
        .{ .pairs = &.{.{ .name = "CI_NAME", .value = text(rt, "codeship") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TEAMCITY_VERSION", .value = text(rt, "10.0") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TEAMCITY_VERSION", .value = text(rt, "9.1") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TEAMCITY_VERSION", .value = text(rt, "9.0") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM_PROGRAM", .value = text(rt, "iTerm.app") }}, .depth = 8 },
        .{ .pairs = &.{
            .{ .name = "TERM_PROGRAM", .value = text(rt, "iTerm.app") },
            .{ .name = "TERM_PROGRAM_VERSION", .value = text(rt, "2.9") },
        }, .depth = 8 },
        .{ .pairs = &.{
            .{ .name = "TERM_PROGRAM", .value = text(rt, "iTerm.app") },
            .{ .name = "TERM_PROGRAM_VERSION", .value = text(rt, "3.0") },
        }, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TERM_PROGRAM", .value = text(rt, "HyperTerm") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TERM_PROGRAM", .value = text(rt, "MacTerm") }}, .depth = 24 },
        .{ .pairs = &.{
            .{ .name = "TERM_PROGRAM", .value = text(rt, "Apple_Terminal") },
        }, .depth = 8 },
        .{ .pairs = &.{.{ .name = "COLORTERM", .value = text(rt, "truecolor") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "COLORTERM", .value = text(rt, "24bit") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "COLORTERM", .value = text(rt, "yes") }}, .depth = 4 },
        .{ .pairs = &.{
            .{ .name = "COLORTERM", .value = text(rt, "yes") },
            .{ .name = "TERM", .value = text(rt, "xterm-256color") },
        }, .depth = 8 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "xterm-truecolor") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "xterm-256") }}, .depth = 8 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "XTERM-256COLOR") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "xterm-kitty") }}, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "kitty") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "screen") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "linux") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "tmux") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "tmux-256color") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "unknown") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM", .value = value_module.from_number(123) }}, .depth = 1 },
        .{ .pairs = &.{
            .{ .name = "CI", .value = text(rt, "true") },
            .{ .name = "APPVEYOR", .value = text(rt, "true") },
            .{ .name = "CIRCLECI", .value = text(rt, "true") },
        }, .depth = 8 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "cons25") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "console") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "jfbterm") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "mosh") }}, .depth = 24 },
        .{ .pairs = &.{
            .{ .name = "TERM", .value = text(rt, "rxvt-unicode-24bit") },
        }, .depth = 24 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "con80x25") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "conx") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "cygwin-foo") }}, .depth = 1 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "vt220") }}, .depth = 4 },
        .{ .pairs = &.{.{ .name = "TERM", .value = text(rt, "rxvt") }}, .depth = 4 },
    };
    for (cases) |case| {
        const env = make_env(rt, case.pairs);
        const depth = try function.call(rt, get_depth, receiver, &.{env});
        // On Windows node gives the Windows depth once FORCE_COLOR and the
        // disabling variables have had their say, before the variables
        // after them, and the Windows releases the tests run on take 16m
        // colours.
        var expected = case.depth;
        if (builtin.os.tag == .windows and !decided_before_platform(rt, case.pairs)) {
            expected = 24;
        }
        try expect_number(depth, expected);
    }
    const null_env = function.call(rt, get_depth, receiver, &.{value_module.null_value});
    try testing.expectError(error.Thrown, null_env);
    const null_thrown = take_thrown(rt);
    try expect_text(
        rt,
        try property(rt, null_thrown, "message"),
        "Cannot read properties of null (reading 'FORCE_COLOR')",
    );
    const primitive_env = function.call(rt, get_depth, receiver, &.{text(rt, "x")});
    if (builtin.os.tag == .windows) {
        // Windows gives its depth before the TeamCity check, as node's does there.
        try expect_number(try primitive_env, 24);
    } else {
        try testing.expectError(error.Thrown, primitive_env);
        const primitive_thrown = take_thrown(rt);
        try expect_text(
            rt,
            try property(rt, primitive_thrown, "message"),
            "Cannot use 'in' operator to search for 'TEAMCITY_VERSION' in x",
        );
    }
    const warned = make_env(rt, &.{
        .{ .name = "FORCE_COLOR", .value = text(rt, "3") },
        .{ .name = "NO_COLOR", .value = text(rt, "1") },
        .{ .name = "NODE_DISABLE_COLORS", .value = text(rt, "1") },
    });
    _ = try function.call(rt, get_depth, receiver, &.{warned});
    _ = try function.call(rt, get_depth, receiver, &.{warned});
    const warnings = try node_shared.state_get(rt, state, "warnings");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, warnings));
    const warning = try entry_at(rt, warnings, 0);
    try expect_text(
        rt,
        try entry_at(rt, warning, 0),
        "The 'NODE_DISABLE_COLORS' and 'NO_COLOR' env is ignored due to " ++
            "the 'FORCE_COLOR' env being set.",
    );
    try expect_text(rt, try entry_at(rt, warning, 1), "Warning");
    try testing.expect(node_tty.depth_covers_count(1, 2));
    try testing.expect(!node_tty.depth_covers_count(1, 16));
    try testing.expect(node_tty.depth_covers_count(4, 16));
    try testing.expect(!node_tty.depth_covers_count(4, 256));
    try testing.expect(node_tty.depth_covers_count(8, 256));
    try testing.expect(node_tty.depth_covers_count(24, 16777216));
    try testing.expect(!node_tty.depth_covers_count(24, 16777217));
}

//
// Checks descriptor validation and isatty for values that are no descriptor
// and for a descriptor past the standard streams.
//
test "isatty gives false where no terminal is named" {
    //
    // A negative, fractional, oversized or non-number value is no descriptor
    // node accepts, and isatty gives false for each and for descriptor 99.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_tty.create_tty_object(rt, state);
    const isatty = try property(rt, made, "isatty");
    const values = [_]Value{
        value_module.from_number(-1),
        value_module.from_number(1.5),
        value_module.from_number(2147483648),
        value_module.from_number(99),
        text(rt, "0"),
        value_module.null_value,
        undefined_value,
    };
    for (values) |value| {
        const result = try function.call(rt, isatty, undefined_value, &.{value});
        try testing.expectEqual(value_module.false_value, result);
    }
    try testing.expect(node_tty.is_valid_fd_number(0));
    try testing.expect(node_tty.is_valid_fd_number(2147483647));
    try testing.expect(!node_tty.is_valid_fd_number(-0.5));
}

//
// Checks a ReadStream over the tests' Duplex: its properties, plain call,
// options spread, setRawMode modes, the error event a non-terminal
// descriptor gives, a plain receiver and a _handle, and bad descriptors.
//
test "a read stream holds isRaw and rawMode" {
    //
    // The stream holds isRaw false, rawMode false and isTTY true and no fd
    // property; a plain call gives a stream; caller options spread over
    // readableHighWaterMark 0 and manualStart true; setRawMode(false) gives
    // it back; an unknown string mode throws ERR_INVALID_ARG_VALUE naming
    // the modes node takes; a _handle failure emits an ENOTTY error and
    // leaves isRaw and rawMode false; a plain receiver takes the
    // properties; a _handle is given node's mode numbers; a bad descriptor
    // throws ERR_INVALID_FD; and descriptor 99 throws
    // ERR_TTY_INIT_FAILED.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const pipe = try make_pipe(rt);
    defer close_pipe(pipe);
    const made = try node_tty.create_tty_object(rt, state);
    const read_stream = try property(rt, made, "ReadStream");
    const stream = try function.construct(
        rt,
        read_stream,
        &.{value_module.from_number(pipe.read)},
        read_stream,
    );
    try testing.expectEqual(undefined_value, try property(rt, stream, "fd"));
    try testing.expectEqual(value_module.false_value, try property(rt, stream, "isRaw"));
    try testing.expectEqual(value_module.false_value, try property(rt, stream, "rawMode"));
    try testing.expectEqual(value_module.true_value, try property(rt, stream, "isTTY"));
    const plain = try function.call(
        rt,
        read_stream,
        undefined_value,
        &.{value_module.from_number(pipe.read)},
    );
    try testing.expectEqual(value_module.false_value, try property(rt, plain, "isRaw"));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "highWaterMark", value_module.from_number(123));
    try node_shared.set_property(rt, options, "encoding", text(rt, "utf8"));
    try node_shared.set_property(
        rt,
        options,
        "readableHighWaterMark",
        value_module.from_number(456),
    );
    const with_options = try function.construct(
        rt,
        read_stream,
        &.{ value_module.from_number(pipe.read), options },
        read_stream,
    );
    const held_options = try property(rt, with_options, "options");
    try expect_number(try property(rt, held_options, "highWaterMark"), 123);
    try expect_text(rt, try property(rt, held_options, "encoding"), "utf8");
    try expect_number(try property(rt, held_options, "readableHighWaterMark"), 456);
    try testing.expectEqual(value_module.true_value, try property(rt, held_options, "manualStart"));
    const off = try node_shared.call_method(
        rt,
        stream,
        "setRawMode",
        &.{value_module.false_value},
    );
    try testing.expectEqual(stream, off);
    const bad_mode = node_shared.call_method(rt, stream, "setRawMode", &.{text(rt, "x")});
    try testing.expectError(error.Thrown, bad_mode);
    const bad_thrown = take_thrown(rt);
    try expect_text(rt, try property(rt, bad_thrown, "code"), "ERR_INVALID_ARG_VALUE");
    try expect_text(
        rt,
        try property(rt, bad_thrown, "message"),
        "The argument 'mode' must be true, false, 'raw', or 'io'. Received 'x'",
    );
    const failing = make_handle(rt, state);
    try node_shared.set_property(rt, failing, "errorValue", value_module.from_number(enotty));
    try node_shared.set_property(rt, stream, "_handle", failing);
    const raw = try node_shared.call_method(
        rt,
        stream,
        "setRawMode",
        &.{value_module.true_value},
    );
    try testing.expectEqual(stream, raw);
    try testing.expectEqual(value_module.false_value, try property(rt, stream, "isRaw"));
    try testing.expectEqual(value_module.false_value, try property(rt, stream, "rawMode"));
    const emitted = try property(rt, stream, "emitted");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, emitted));
    const event = try entry_at(rt, emitted, 0);
    try expect_text(rt, try entry_at(rt, event, 0), "error");
    const failure = try entry_at(rt, event, 1);
    try expect_text(rt, try property(rt, failure, "code"), "ENOTTY");
    try expect_text(rt, try property(rt, failure, "message"), "setRawMode ENOTTY");
    try expect_text(rt, try property(rt, failure, "syscall"), "setRawMode");
    const prototype = try property(rt, read_stream, "prototype");
    const set_raw = try property(rt, prototype, "setRawMode");
    const receiver = object.create_plain_object(rt);
    const given = try function.call(rt, set_raw, receiver, &.{value_module.true_value});
    try testing.expectEqual(receiver, given);
    try testing.expectEqual(value_module.true_value, try property(rt, receiver, "isRaw"));
    try expect_text(rt, try property(rt, receiver, "rawMode"), "raw");
    _ = try function.call(rt, set_raw, receiver, &.{text(rt, "io")});
    try expect_text(rt, try property(rt, receiver, "rawMode"), "io");
    const constructed = try function.construct(
        rt,
        set_raw,
        &.{value_module.true_value},
        set_raw,
    );
    try testing.expect(value_module.is_object(constructed));
    try testing.expectEqual(value_module.true_value, try property(rt, constructed, "isRaw"));
    try expect_text(rt, try property(rt, constructed, "rawMode"), "raw");
    const handle = make_handle(rt, state);
    try node_shared.set_property(rt, receiver, "_handle", handle);
    _ = try function.call(rt, set_raw, receiver, &.{value_module.false_value});
    _ = try function.call(rt, set_raw, receiver, &.{text(rt, "io")});
    _ = try function.call(rt, set_raw, receiver, &.{text(rt, "raw")});
    const modes = try property(rt, handle, "modes");
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, modes));
    try expect_number(try entry_at(rt, modes, 0), 0);
    try expect_number(try entry_at(rt, modes, 1), 2);
    try expect_number(try entry_at(rt, modes, 2), 3);
    const bad_fd = function.construct(
        rt,
        read_stream,
        &.{value_module.from_number(-1)},
        read_stream,
    );
    try testing.expectError(error.Thrown, bad_fd);
    try expect_thrown_code(rt, "ERR_INVALID_FD");
    const text_fd = function.construct(rt, read_stream, &.{text(rt, "0")}, read_stream);
    try testing.expectError(error.Thrown, text_fd);
    try expect_thrown_code(rt, "ERR_INVALID_FD");
    const no_tty = function.construct(
        rt,
        read_stream,
        &.{value_module.from_number(99)},
        read_stream,
    );
    try testing.expectError(error.Thrown, no_tty);
    const no_tty_thrown = take_thrown(rt);
    try expect_text(rt, try property(rt, no_tty_thrown, "code"), "ERR_TTY_INIT_FAILED");
    try expect_text(rt, try property(rt, no_tty_thrown, "name"), "SystemError");
    const info = try property(rt, no_tty_thrown, "info");
    const init_failure = node_tty.tty_init_failure(rt.platform.os);
    try expect_text(rt, try property(rt, info, "code"), init_failure.code);
    try expect_number(try property(rt, info, "errno"), @floatFromInt(init_failure.errno));
    try expect_text(rt, try property(rt, info, "syscall"), "uv_tty_init");
}

//
// Checks a WriteStream over the tests' Duplex: its size, _refreshSize,
// colour answers and validation, and its cursor methods in node's check
// order.
//
test "a write stream gives size, colour and cursor sequences" {
    //
    // getWindowSize gives the columns and rows the constructor read, each
    // undefined over a pipe, which gives no window size; _refreshSize through
    // a _handle stores a changed size
    // and emits resize once, emits its failure as an error, and throws on a
    // plain receiver; hasColors takes an environment in the count's place
    // and validates other counts before reading the environment; and the
    // cursor methods validate the callback first, queue it on the next tick
    // with null where node does no work, throw for a NaN coordinate and a
    // row with no column, compare non-number moves and directions as
    // JavaScript compares them, and pass the callback to write even where
    // it is undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const pipe = try make_pipe(rt);
    defer close_pipe(pipe);
    const made = try node_tty.create_tty_object(rt, state);
    const write_stream = try property(rt, made, "WriteStream");
    const stream = try function.construct(
        rt,
        write_stream,
        &.{value_module.from_number(pipe.write)},
        write_stream,
    );
    var size = try node_shared.call_method(rt, stream, "getWindowSize", &.{});
    try testing.expectEqual(@as(u64, 2), array.length_of(size));
    try node_shared.set_property(rt, stream, "columns", value_module.from_number(80));
    try node_shared.set_property(rt, stream, "rows", value_module.from_number(24));
    size = try node_shared.call_method(rt, stream, "getWindowSize", &.{});
    try expect_number(try entry_at(rt, size, 0), 80);
    try expect_number(try entry_at(rt, size, 1), 24);
    const prototype = try property(rt, write_stream, "prototype");
    const get_depth = try property(rt, prototype, "getColorDepth");
    const empty_env = object.create_plain_object(rt);
    const constructed_depth = try function.construct(
        rt,
        get_depth,
        &.{empty_env},
        get_depth,
    );
    try testing.expect(value_module.is_object(constructed_depth));
    const has_colors = try property(rt, prototype, "hasColors");
    const constructed_colors = try function.construct(
        rt,
        has_colors,
        &.{ value_module.from_number(2), empty_env },
        has_colors,
    );
    try testing.expect(value_module.is_object(constructed_colors));
    const get_size = try property(rt, prototype, "getWindowSize");
    const receiver = object.create_plain_object(rt);
    try node_shared.set_property(rt, receiver, "columns", value_module.from_number(3));
    try node_shared.set_property(rt, receiver, "rows", value_module.from_number(4));
    size = try function.call(rt, get_size, receiver, &.{});
    try expect_number(try entry_at(rt, size, 0), 3);
    try expect_number(try entry_at(rt, size, 1), 4);
    const null_size = function.call(rt, get_size, value_module.null_value, &.{});
    try testing.expectError(error.Thrown, null_size);
    _ = take_thrown(rt);
    const handle = make_handle(rt, state);
    try node_shared.set_property(rt, handle, "columns", value_module.from_number(100));
    try node_shared.set_property(rt, handle, "rows", value_module.from_number(40));
    try node_shared.set_property(rt, stream, "_handle", handle);
    _ = try node_shared.call_method(rt, stream, "_refreshSize", &.{});
    try expect_number(try property(rt, stream, "columns"), 100);
    try expect_number(try property(rt, stream, "rows"), 40);
    _ = try node_shared.call_method(rt, stream, "_refreshSize", &.{});
    var emitted = try property(rt, stream, "emitted");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, emitted));
    try expect_text(rt, try entry_at(rt, try entry_at(rt, emitted, 0), 0), "resize");
    try node_shared.set_property(rt, handle, "errorValue", value_module.from_number(enotty));
    _ = try node_shared.call_method(rt, stream, "_refreshSize", &.{});
    emitted = try property(rt, stream, "emitted");
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, emitted));
    const failure = try entry_at(rt, try entry_at(rt, emitted, 1), 1);
    try expect_text(rt, try property(rt, failure, "code"), "ENOTTY");
    try expect_text(rt, try property(rt, failure, "message"), "getWindowSize ENOTTY");
    const refresh = try property(rt, prototype, "_refreshSize");
    const plain_refresh = function.call(rt, refresh, receiver, &.{});
    try testing.expectError(error.Thrown, plain_refresh);
    const refresh_thrown = take_thrown(rt);
    try expect_text(
        rt,
        try property(rt, refresh_thrown, "message"),
        "Cannot read properties of undefined (reading 'getWindowSize')",
    );
    const env = make_env(rt, &.{.{ .name = "FORCE_COLOR", .value = text(rt, "3") }});
    const depth = try node_shared.call_method(rt, stream, "getColorDepth", &.{env});
    try expect_number(depth, 24);
    const covers = try node_shared.call_method(rt, stream, "hasColors", &.{
        value_module.from_number(256),
        env,
    });
    try testing.expectEqual(value_module.true_value, covers);
    const env_count = try node_shared.call_method(rt, stream, "hasColors", &.{env});
    try testing.expectEqual(value_module.true_value, env_count);
    const bad_counts = [_]struct { count: Value, code: []const u8 }{
        .{ .count = value_module.from_number(1), .code = "ERR_OUT_OF_RANGE" },
        .{ .count = value_module.from_number(2.5), .code = "ERR_OUT_OF_RANGE" },
        .{ .count = text(rt, "16"), .code = "ERR_INVALID_ARG_TYPE" },
        .{ .count = value_module.null_value, .code = "ERR_INVALID_ARG_TYPE" },
        .{ .count = undefined_value, .code = "ERR_INVALID_ARG_TYPE" },
    };
    for (bad_counts) |case| {
        const bad = node_shared.call_method(rt, stream, "hasColors", &.{ case.count, env });
        try testing.expectError(error.Thrown, bad);
        try expect_thrown_code(rt, case.code);
    }
    const null_env = node_shared.call_method(rt, stream, "hasColors", &.{
        value_module.from_number(16),
        value_module.null_value,
    });
    try testing.expectError(error.Thrown, null_env);
    _ = take_thrown(rt);
    _ = try node_shared.call_method(rt, stream, "cursorTo", &.{
        value_module.from_number(2),
        value_module.from_number(3),
    });
    _ = try node_shared.call_method(rt, stream, "moveCursor", &.{
        value_module.from_number(-1),
        value_module.from_number(1),
    });
    _ = try node_shared.call_method(rt, stream, "clearLine", &.{value_module.from_number(0)});
    _ = try node_shared.call_method(rt, stream, "clearScreenDown", &.{});
    const written = try property(rt, stream, "written");
    try testing.expectEqual(@as(u64, 4), array.length_of(written));
    const expected = [_][]const u8{ "\x1b[4;3H", "\x1b[1D\x1b[1B", "\x1b[2K", "\x1b[0J" };
    for (expected, 0..) |held, index| {
        try expect_text(rt, try entry_at(rt, written, index), held);
    }
    const calls = try property(rt, stream, "writeCalls");
    try testing.expectEqual(
        undefined_value,
        try entry_at(rt, try entry_at(rt, calls, 0), 1),
    );
    const callback = node_shared.make_plain_function(
        rt,
        record_callback_body,
        "callback",
        1,
        state,
    );
    const bad_callback = node_shared.call_method(rt, stream, "cursorTo", &.{
        value_module.from_number(1),
        value_module.from_number(1),
        text(rt, "x"),
    });
    try testing.expectError(error.Thrown, bad_callback);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const nan = value_module.from_number(std.math.nan(f64));
    const nan_column = node_shared.call_method(rt, stream, "cursorTo", &.{nan});
    try testing.expectError(error.Thrown, nan_column);
    try expect_thrown_code(rt, "ERR_INVALID_ARG_VALUE");
    const row_only = node_shared.call_method(rt, stream, "cursorTo", &.{
        value_module.null_value,
        value_module.from_number(2),
    });
    try testing.expectError(error.Thrown, row_only);
    try expect_thrown_code(rt, "ERR_INVALID_CURSOR_POS");
    var result = try node_shared.call_method(rt, stream, "cursorTo", &.{
        text(rt, "1"),
        callback,
    });
    try testing.expectEqual(value_module.true_value, result);
    try testing.expectEqual(@as(u64, 4), array.length_of(written));
    try drain_ticks(rt, state);
    const callback_args = try node_shared.state_get(rt, state, "callbackArgs");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, callback_args));
    try testing.expectEqual(value_module.null_value, try entry_at(rt, callback_args, 0));
    result = try node_shared.call_method(rt, stream, "moveCursor", &.{
        value_module.from_number(0),
        value_module.from_number(0),
        callback,
    });
    try testing.expectEqual(value_module.true_value, result);
    try testing.expectEqual(@as(u64, 4), array.length_of(written));
    try drain_ticks(rt, state);
    _ = try node_shared.call_method(rt, stream, "moveCursor", &.{
        text(rt, "1"),
        value_module.from_number(0),
    });
    _ = try node_shared.call_method(rt, stream, "moveCursor", &.{
        value_module.true_value,
        value_module.false_value,
    });
    _ = try node_shared.call_method(rt, stream, "clearLine", &.{text(rt, "-1")});
    _ = try node_shared.call_method(rt, stream, "clearLine", &.{value_module.true_value});
    _ = try node_shared.call_method(rt, stream, "clearLine", &.{value_module.null_value});
    try testing.expectEqual(@as(u64, 9), array.length_of(written));
    try expect_text(rt, try entry_at(rt, written, 4), "\x1b[1C");
    try expect_text(rt, try entry_at(rt, written, 5), "\x1b[trueC");
    try expect_text(rt, try entry_at(rt, written, 6), "\x1b[1K");
    try expect_text(rt, try entry_at(rt, written, 7), "\x1b[0K");
    try expect_text(rt, try entry_at(rt, written, 8), "\x1b[2K");
    const cursor_to = try property(rt, prototype, "cursorTo");
    result = try function.call(
        rt,
        cursor_to,
        value_module.null_value,
        &.{ value_module.from_number(1), callback },
    );
    try testing.expectEqual(value_module.true_value, result);
    try drain_ticks(rt, state);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, callback_args));
}


//
// Checks the tty handle a stream holds: its readings, getWindowSize,
// setRawMode, setBlocking and hasPendingRead, the TTY constructor behind
// it, and the TypeError a receiver that is no handle gives.
//
test "a stream holds a tty handle" {
    //
    // The handle's fd is the stream's descriptor, its byte counts start at
    // zero, getWindowSize over a pipe gives ENOTTY, a non-array
    // argument throws, setRawMode(0) gives zero, setBlocking gives zero,
    // hasPendingRead is false, a new TTY handle can be made for a pipe
    // descriptor and refuses descriptor 99 filling its context, and a
    // plain receiver gives Illegal invocation.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const pipe = try make_pipe(rt);
    defer close_pipe(pipe);
    try testing.expect(node_tty.fd_can_be_tty(rt, pipe.read));
    try testing.expect(node_tty.fd_can_be_tty(rt, pipe.write));
    try testing.expect(!node_tty.fd_can_be_tty(rt, 99));
    const made = try node_tty.create_tty_object(rt, state);
    const write_stream = try property(rt, made, "WriteStream");
    const stream = try function.construct(
        rt,
        write_stream,
        &.{value_module.from_number(pipe.write)},
        write_stream,
    );
    const handle = try property(rt, stream, "_handle");
    try testing.expect(value_module.is_object(handle));
    try expect_number(try property(rt, handle, "fd"), pipe.write);
    try expect_number(try property(rt, handle, "bytesRead"), 0);
    try expect_number(try property(rt, handle, "bytesWritten"), 0);
    try expect_number(try property(rt, handle, "writeQueueSize"), 0);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, handle, "isStreamBase"),
    );
    const win_size = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, win_size, value_module.from_number(9));
    _ = try node_shared.array_push(rt, win_size, value_module.from_number(9));
    const size_result = try node_shared.call_method(rt, handle, "getWindowSize", &.{win_size});
    try expect_number(size_result, -25);
    const bad_size = node_shared.call_method(rt, handle, "getWindowSize", &.{text(rt, "x")});
    try testing.expectError(error.Thrown, bad_size);
    _ = take_thrown(rt);
    try expect_number(
        try node_shared.call_method(rt, handle, "setRawMode", &.{value_module.from_number(0)}),
        0,
    );
    const raw_result = try node_shared.call_method(
        rt,
        handle,
        "setRawMode",
        &.{value_module.from_number(4)},
    );
    try expect_number(raw_result, -25);
    try expect_number(
        try node_shared.call_method(rt, handle, "setBlocking", &.{value_module.true_value}),
        0,
    );
    try testing.expectEqual(
        value_module.false_value,
        try node_shared.call_method(rt, handle, "hasPendingRead", &.{}),
    );
    const handle_prototype = try object.get_prototype_of(rt, handle);
    const tty_constructor = try property(rt, handle_prototype, "constructor");
    try expect_name_length(rt, tty_constructor, "TTY", 0);
    const second = try function.construct(
        rt,
        tty_constructor,
        &.{value_module.from_number(pipe.read)},
        tty_constructor,
    );
    try expect_number(try property(rt, second, "fd"), pipe.read);
    const context = object.create_plain_object(rt);
    const refused = function.construct(
        rt,
        tty_constructor,
        &.{ value_module.from_number(99), context },
        tty_constructor,
    );
    try testing.expectError(error.Thrown, refused);
    try expect_thrown_code(rt, "ERR_TTY_INIT_FAILED");
    try expect_text(
        rt,
        try property(rt, context, "code"),
        node_tty.tty_init_failure(rt.platform.os).code,
    );
    const get_size = try property(rt, handle_prototype, "getWindowSize");
    const plain = object.create_plain_object(rt);
    const illegal = function.call(rt, get_size, plain, &.{win_size});
    try testing.expectError(error.Thrown, illegal);
    const illegal_thrown = take_thrown(rt);
    try expect_text(rt, try property(rt, illegal_thrown, "message"), "Illegal invocation");
}

//
// Checks the read, write and destroy workings a stream's options hold: a
// write of bytes and of an empty view calls back with null, a write of no
// view calls back with ERR_INVALID_ARG_TYPE, a read queues one step and a
// second read while it waits does no work, and destroy calls back with
// the error it was given.
//
test "the stream workings move bytes and call back" {
    //
    // The options hold read, write and destroy functions. Writing a
    // Uint8Array of no bytes and one of two bytes to the pipe calls
    // back with null and counts the bytes on the handle; writing a number
    // calls back with the type error; reading queues a step through
    // setImmediate, which the test holds back so no descriptor read runs;
    // and destroying calls back with its error.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    node_shared.state_set(rt, state, "immediateQueue", node_shared.make_array(rt));
    const immediate = node_shared.make_plain_function(
        rt,
        next_immediate_body,
        "setImmediate",
        1,
        state,
    );
    const global_object = try node_shared.read_global(rt, "globalThis");
    try node_shared.set_property(rt, global_object, "setImmediate", immediate);
    const pipe = try make_pipe(rt);
    defer close_pipe(pipe);
    const made = try node_tty.create_tty_object(rt, state);
    const write_stream = try property(rt, made, "WriteStream");
    const stream = try function.construct(
        rt,
        write_stream,
        &.{value_module.from_number(pipe.write)},
        write_stream,
    );
    const options = try property(rt, stream, "options");
    const write = try property(rt, options, "write");
    const callback = node_shared.make_plain_function(
        rt,
        record_callback_body,
        "callback",
        1,
        state,
    );
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const empty = try function.construct(
        rt,
        uint8_array,
        &.{value_module.from_number(0)},
        uint8_array,
    );
    _ = try function.call(
        rt,
        write,
        stream,
        &.{ empty, text(rt, "buffer"), callback },
    );
    const bytes = try function.construct(
        rt,
        uint8_array,
        &.{value_module.from_number(2)},
        uint8_array,
    );
    try object.set_property(rt, bytes, object.index_key(0), value_module.from_number(104));
    try object.set_property(rt, bytes, object.index_key(1), value_module.from_number(10));
    _ = try function.call(
        rt,
        write,
        stream,
        &.{ bytes, text(rt, "buffer"), callback },
    );
    _ = try function.call(
        rt,
        write,
        stream,
        &.{ value_module.from_number(7), text(rt, "buffer"), callback },
    );
    const callback_args = try node_shared.state_get(rt, state, "callbackArgs");
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, callback_args));
    try testing.expectEqual(value_module.null_value, try entry_at(rt, callback_args, 0));
    try testing.expectEqual(value_module.null_value, try entry_at(rt, callback_args, 1));
    const write_failure = try entry_at(rt, callback_args, 2);
    try expect_text(rt, try property(rt, write_failure, "code"), "ERR_INVALID_ARG_TYPE");
    const handle = try property(rt, stream, "_handle");
    try expect_number(try property(rt, handle, "bytesWritten"), 2);
    const read = try property(rt, options, "read");
    _ = try function.call(rt, read, stream, &.{value_module.from_number(65536)});
    _ = try function.call(rt, read, stream, &.{value_module.from_number(65536)});
    const immediate_queue = try node_shared.state_get(rt, state, "immediateQueue");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, immediate_queue));
    const destroy = try property(rt, options, "destroy");
    const failure = object.create_plain_object(rt);
    _ = try function.call(rt, destroy, stream, &.{ failure, callback });
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, callback_args));
    try testing.expectEqual(failure, try entry_at(rt, callback_args, 3));
}

//
// setImmediate for the tests: queues its callback in the state without
// running it, so a queued descriptor read does not run.
//
fn next_immediate_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const queue = try node_shared.state_get(rt, state, "immediateQueue");
    _ = try node_shared.array_push(rt, queue, define.argument(call, 0));
    return undefined_value;
}

//
// Checks the error names and release parts the colour and error workings
// read, and that a getColorDepth with no environment reads the process
// environment the tests install.
//
test "error names, release parts and the process environment" {
    //
    // Each error number the module names gives node's code, an unnamed one
    // gives EIO, a dotted release gives its parts as numbers with NaN for
    // a part that is no number, and an empty process environment gives a
    // depth of one where the platform environment would give its own.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    _ = install_process(rt, state);
    const made = try node_tty.create_tty_object(rt, state);
    const write_stream = try property(rt, made, "WriteStream");
    const prototype = try property(rt, write_stream, "prototype");
    const get_depth = try property(rt, prototype, "getColorDepth");
    const receiver = object.create_plain_object(rt);
    const depth = try function.call(rt, get_depth, receiver, &.{});
    // Windows gives its own depth for an empty environment, as node's does.
    try expect_number(depth, if (builtin.os.tag == .windows) 24 else 1);
    const cases = [_]struct { errno: i32, code: []const u8 }{
        .{ .errno = 1, .code = "EPERM" },
        .{ .errno = 2, .code = "ENOENT" },
        .{ .errno = 4, .code = "EINTR" },
        .{ .errno = 5, .code = "EIO" },
        .{ .errno = 9, .code = "EBADF" },
        .{ .errno = 11, .code = "EAGAIN" },
        .{ .errno = 13, .code = "EACCES" },
        .{ .errno = 22, .code = "EINVAL" },
        .{ .errno = 25, .code = "ENOTTY" },
        .{ .errno = 28, .code = "ENOSPC" },
        .{ .errno = 32, .code = "EPIPE" },
        .{ .errno = 999, .code = "EIO" },
    };
    for (cases) |case| {
        try testing.expectEqualStrings(
            case.code,
            node_tty.error_code_name(.linux, case.errno),
        );
    }
    try testing.expectEqual(@as(f64, 10), node_tty.release_part("10.0.26100", 0));
    try testing.expectEqual(@as(f64, 26100), node_tty.release_part("10.0.26100", 2));
    try testing.expect(std.math.isNan(node_tty.release_part("10.0", 2)));
    try testing.expect(std.math.isNan(node_tty.release_part("x.0.1", 0)));
    try testing.expectEqual(@as(f64, 0), node_tty.release_part("10..1", 1));
    try testing.expect(node_tty.term_console_name("con1x2"));
    try testing.expect(!node_tty.term_console_name("console"));
}

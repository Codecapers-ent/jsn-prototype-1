//
// Implements node:tty in Zig: isatty, ReadStream and WriteStream, following
// lib/tty.js, internal/tty.js and internal/readline/callbacks.js from
// v26.15.0. The streams sit over node:stream's Duplex, where node puts them
// over net.Socket, because jsn has no node:net yet, and each stream holds
// its tty handle as an own _handle property where node holds it behind
// net.Socket's accessor. Descriptor reads, writes, window size and raw mode
// go through the platform layer in src/runtime/platform.zig.
// The module's dependencies are node:internal/errors, node:stream and
// node:buffer, in that order. node-modules.zig evaluates the module by calling
// evaluate_tty here. docs/node-modules.md explains how built-in modules work.
// The escape sequence builders and record helpers here also serve
// node-readline.zig, which imports this file directly.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const descriptor_reads = @import("../descriptor-reads.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_uv_errors = @import("node-uv-errors.zig");
const node_shared = @import("node-shared.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The names node:tty exports besides the default export, in the order the
// default export object holds them, which is the order evaluate_tty fills
// their cells in.
//
pub const export_names = [_][]const u8{
    "isatty",
    "ReadStream",
    "WriteStream",
};

//
// The largest descriptor node accepts for a tty stream, 2^31 - 1.
//
pub const fd_max: f64 = 2147483647;

//
// Fills node:tty's exports: the tty object as the default export and each of
// its properties as a named export with the same value. The module's
// dependencies, in the order its description in the module table lists them,
// are node:internal/errors, node:stream and node:buffer.
//
pub fn evaluate_tty(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_ARG_VALUE",
        "ERR_OUT_OF_RANGE",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        assert(object.is_callable(value));
        node_shared.state_set(rt, state, name, value);
    }
    const duplex = try node_modules.dependency_export(rt, index, 1, "Duplex");
    assert(object.is_callable(duplex));
    node_shared.state_set(rt, state, "Duplex", duplex);
    const buffer = try node_modules.dependency_export(rt, index, 2, "Buffer");
    assert(object.is_callable(buffer));
    node_shared.state_set(rt, state, "Buffer", buffer);
    const holders = try node_shared.make_weak_map(rt);
    node_shared.state_set(rt, state, "holders", holders);
    const made = try create_tty_object(rt, state);
    assert(value_module.is_object(made));
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Makes the object node:tty gives as its default export: isatty, ReadStream
// and WriteStream in node's order, each holding the shared state in its first
// slot. The classes also sit in the shared state, where their constructors
// find the prototype a stream they make gets.
//
pub fn create_tty_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    const isatty = node_shared.make_plain_function(rt, isatty_body, "isatty", 1, state);
    node_shared.define_data(rt, made, "isatty", isatty, attribute.default_data);
    const read_stream = try create_read_stream_class(rt, state);
    node_shared.state_set(rt, state, "ReadStream", read_stream);
    node_shared.define_data(rt, made, "ReadStream", read_stream, attribute.default_data);
    const write_stream = try create_write_stream_class(rt, state);
    node_shared.state_set(rt, state, "WriteStream", write_stream);
    node_shared.define_data(rt, made, "WriteStream", write_stream, attribute.default_data);
    assert(object.is_callable(isatty));
    return made;
}

//
// Makes a record: a null-prototype object holding named fields, which is how
// this module and node-readline.zig keep the working state of a stream or an
// interface where JavaScript code cannot reach it.
//
pub fn make_record(rt: *Runtime) Value {
    const record = object.create_object(rt, null_value);
    assert(value_module.is_object(record));
    assert(object.get_prototype_of(rt, record) catch unreachable == null_value);
    return record;
}

//
// Returns field `name` of record `record`, or undefined when the record holds
// no field of that name.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    const value = object.get_property(rt, record, define.key_of(rt, name)) catch unreachable;
    assert(value != value_module.empty_value);
    return value;
}

//
// Stores `value` in field `name` of record `record`, replacing any value held
// there.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
    assert(field(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds true.
//
pub fn field_bool(rt: *Runtime, record: Value, name: []const u8) bool {
    assert(name.len > 0);
    const value = field(rt, record, name);
    assert(value == true_value or value == false_value);
    return value == true_value;
}

//
// Stores `held` in field `name` of record `record` as true or false.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, held: bool) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    if (held) {
        set_field(rt, record, name, true_value);
    } else {
        set_field(rt, record, name, false_value);
    }
    assert(field_bool(rt, record, name) == held);
}

//
// Returns field `name` of record `record` as a number, or zero when the field
// holds no number.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    assert(name.len > 0);
    const value = field(rt, record, name);
    if (value_module.is_number(value)) {
        return value_module.to_number_unchecked(value);
    }
    return 0;
}

//
// Stores `held` in field `name` of record `record` as a number.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, held: f64) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    set_field(rt, record, name, value_module.from_number(held));
    assert(field_number(rt, record, name) == held);
}

//
// Returns property `name` of `target`, or undefined when `target` is not an
// object, as reading an option from a value that may not be an options object
// does.
//
pub fn optional_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    return node_shared.property(rt, target, name);
}

//
// Returns whether `value` is a function.
//
pub fn is_function(value: Value) bool {
    return object.is_callable(value);
}

//
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(is_function(callee));
    const result = try function.call(rt, callee, this, arguments);
    assert(result != value_module.empty_value);
    return result;
}

//
// Calls method `name` of `target` with `arguments` and returns what it
// returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Makes a plain function holding `state` in its first slot and `held` in its
// second, for a callback that works on one stream or interface.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
    held: Value,
) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(held));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    define.slots_of(made)[1] = held;
    assert(define.slots_of(made)[1] == held);
    return made;
}

//
// Returns the record a closure made by make_closure holds in its second slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_object(held));
    return held;
}

//
// Makes an error of the kind `kind` names, such as Error or TypeError, with
// node's `code` and `message`, and returns it without throwing, for the error
// codes node:internal/errors does not export, such as ERR_INVALID_FD.
//
pub fn make_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    assert(code.len > 0);
    const constructor = try node_shared.read_global(rt, kind);
    const made = try function.construct(
        rt,
        constructor,
        &.{node_shared.text_value(rt, message)},
        constructor,
    );
    assert(value_module.is_object(made));
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, code));
    return made;
}

//
// Throws an error of the kind `kind` names, with node's `code` and `message`.
//
pub fn throw_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(kind.len > 0);
    assert(code.len > 0);
    const made = try make_coded_error(rt, kind, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, through the constructor node:internal/errors
// gives, which the shared state holds.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, received });
}

//
// Makes an array of the strings in `names`, for an error constructor's
// expected-types argument.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Thrown!Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        assert(name.len > 0);
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether `value` is a descriptor node accepts: an integer from zero
// to fd_max.
//
pub fn is_valid_fd_value(value: Value) bool {
    if (!value_module.is_number(value)) {
        return false;
    }
    const number = value_module.to_number_unchecked(value);
    return is_valid_fd_number(number);
}

//
// Returns whether `number` is a descriptor node accepts: an integer from zero
// to fd_max.
//
pub fn is_valid_fd_number(number: f64) bool {
    if (number < 0) {
        return false;
    }
    if (number > fd_max) {
        return false;
    }
    return number == @floor(number);
}

//
// Returns whether descriptor `fd` is a terminal, through the platform
// layer, which answers for every descriptor on Linux and macOS and for the
// three standard streams on Windows.
//
pub fn fd_is_tty(rt: *Runtime, fd: f64) bool {
    assert(is_valid_fd_number(fd));
    return platform_module.fd_is_tty(&rt.platform, @intFromFloat(fd));
}

//
// isatty(fd): whether `fd` is a terminal, false for a value that is not a
// descriptor node accepts, as node's isatty gives.
//
pub fn isatty_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const given = argument(call, 0);
    var result = false;
    if (is_valid_fd_value(given)) {
        result = fd_is_tty(rt, value_module.to_number_unchecked(given));
    }
    assert(result == true or result == false);
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// Writes the decimal text of `number` into `buffer` at `length` and returns
// the new length, as a template substitution writes a number into an escape
// sequence. The buffer must hold the text; callers size it for the longest
// number text JavaScript gives.
//
pub fn append_number_text(buffer: []u8, length: u32, number: f64) u32 {
    assert(length < buffer.len);
    var digits: [number_format.decimal_buffer_length]u8 = undefined;
    const text = number_format.format_number(&digits, number);
    assert(length + text.len <= buffer.len);
    @memcpy(buffer[length .. length + text.len], text);
    return length + @as(u32, @intCast(text.len));
}

//
// Writes `text` into `buffer` at `length` and returns the new length.
//
pub fn append_text(buffer: []u8, length: u32, text: []const u8) u32 {
    assert(text.len > 0);
    assert(length + text.len <= buffer.len);
    @memcpy(buffer[length .. length + text.len], text);
    return length + @as(u32, @intCast(text.len));
}

//
// Writes the cursorTo sequence for column `x` and row `y` into `buffer` and
// returns its length: ESC [ y+1 ; x+1 H when `y` is given, ESC [ x+1 G when
// only `x` is given, and an empty sequence when neither is given. A null
// coordinate counts as not given, as node's cursorTo treats it.
//
pub fn cursor_to_sequence(buffer: []u8, x: ?f64, y: ?f64) u32 {
    assert(buffer.len >= 64);
    var length: u32 = 0;
    if (x) |column| {
        if (y) |row| {
            length = append_text(buffer, length, "\x1b[");
            length = append_number_text(buffer, length, row + 1);
            length = append_text(buffer, length, ";");
            length = append_number_text(buffer, length, column + 1);
            length = append_text(buffer, length, "H");
            return length;
        }
        length = append_text(buffer, length, "\x1b[");
        length = append_number_text(buffer, length, column + 1);
        length = append_text(buffer, length, "G");
        return length;
    }
    assert(y == null);
    return 0;
}

//
// Writes the clearScreenDown sequence into `buffer` and returns its length.
//
pub fn clear_screen_down_sequence(buffer: []u8) u32 {
    assert(buffer.len >= 8);
    return append_text(buffer, 0, "\x1b[0J");
}

//
// Writes `bytes` to `stream` through its write method, with `callback` as the
// second argument even where no callback is given, and returns what write
// returns, as node's cursor functions give by writing the sequence and the
// callback to the stream.
//
pub fn write_to_stream(
    rt: *Runtime,
    stream: Value,
    bytes: []const u8,
    callback: Value,
) Thrown!Value {
    assert(bytes.len <= 4096);
    const text = string.string_from_latin1(rt, bytes);
    return call_method(rt, stream, "write", &.{ text, callback });
}

//
// Writes text `text` to `stream` through its write method, with `callback` as
// the second argument, and returns what write returns.
//
pub fn write_text_to_stream(
    rt: *Runtime,
    stream: Value,
    text: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_string(text));
    return call_method(rt, stream, "write", &.{ text, callback });
}

//
// Throws the ERR_INVALID_ARG_TYPE error node's validateFunction throws where
// `callback` is given and is no function, as the cursor functions check their
// callback before anything else. An undefined callback is no callback and
// passes.
//
pub fn validate_callback(rt: *Runtime, state: Value, callback: Value) Thrown!void {
    assert(value_module.is_object(state));
    if (callback == undefined_value) {
        return;
    }
    if (is_function(callback)) {
        return;
    }
    const expected = node_shared.text_value(rt, "function");
    return throw_invalid_arg_type(rt, state, "callback", expected, callback);
}

//
// Queues `callback` on the next tick with a null argument, as node's cursor
// functions do where there is no stream to write to or nothing to write, and
// gives true. Where no callback is given nothing is queued.
//
pub fn callback_next_tick(rt: *Runtime, callback: Value) Thrown!Value {
    if (is_function(callback)) {
        const process = try node_shared.read_global(rt, "process");
        _ = try call_method(rt, process, "nextTick", &.{ callback, null_value });
    }
    return true_value;
}

//
// The names of the CI environments node's getColorDepth knows, with the
// colour depth each gives, in the order node checks them.
//
pub const ci_environments = [_]struct {
    //
    // The environment name.
    //
    name: []const u8,

    //
    // The colour depth the environment gives.
    //
    depth: u32,
}{
    .{ .name = "APPVEYOR", .depth = 8 },
    .{ .name = "BUILDKITE", .depth = 8 },
    .{ .name = "CIRCLECI", .depth = 24 },
    .{ .name = "DRONE", .depth = 8 },
    .{ .name = "GITEA_ACTIONS", .depth = 24 },
    .{ .name = "GITHUB_ACTIONS", .depth = 24 },
    .{ .name = "GITLAB_CI", .depth = 8 },
    .{ .name = "TRAVIS", .depth = 8 },
};
//
// Returns property `name` of an environment value `env`, as node's
// getColorDepth reads it: a null environment throws the TypeError reading a
// property of null throws, naming `name`, and a primitive environment gives
// undefined for the names getColorDepth reads, as boxing it does.
//
pub fn environment_read(rt: *Runtime, env: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (env == null_value) {
        var buffer: [128]u8 = undefined;
        var length = append_text(&buffer, 0, "Cannot read properties of null (reading '");
        length = append_text(&buffer, length, name);
        length = append_text(&buffer, length, "')");
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    if (!value_module.is_object(env)) {
        return undefined_value;
    }
    return node_shared.property(rt, env, name);
}

//
// Returns whether environment value `env` holds an own property `name`, as
// node's hasOwn check in getColorDepth gives. A primitive environment holds
// none of the names checked.
//
pub fn environment_has_own(rt: *Runtime, env: Value, name: []const u8) Thrown!bool {
    assert(name.len > 0);
    if (!value_module.is_object(env)) {
        return false;
    }
    var descriptor: object.PropertyDescriptor = undefined;
    return object.get_own_property(rt, env, define.key_of(rt, name), &descriptor);
}

//
// Returns whether `value` is the text `text`, by strict equality as node's
// switch and comparisons on environment values give. A value that is no
// string is never the text.
//
pub fn value_is_text(rt: *Runtime, value: Value, text: []const u8) bool {
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, text);
}

//
// Returns the text of `value` in a list the caller frees, converting it as a
// regular expression test or a toLowerCase call on it converts it. A symbol
// throws as that conversion throws.
//
pub fn value_text_list(rt: *Runtime, value: Value) Thrown!std.ArrayList(u8) {
    const text = try conversions.to_string(rt, value);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    string.append_utf8(rt, &bytes, gpa, text, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    assert(value_module.is_string(text));
    return bytes;
}

//
// Warns once that a colour-disabling environment value is ignored because
// FORCE_COLOR is set, as node's warnOnDeactivatedColors does the first time
// getColorDepth meets it, naming both values where both are set. The shared
// state holds whether the warning went out, under colorWarningShown, and
// it is recorded only after process.emitWarning takes the warning, as
// node's warned flag is set after its call. Where the process global or
// its emitWarning is not there, no warning goes out and none is recorded.
//
pub fn warn_on_deactivated_colors(rt: *Runtime, state: Value, env: Value) Thrown!void {
    assert(value_module.is_object(state));
    const shown = try node_shared.state_get(rt, state, "colorWarningShown");
    if (shown == true_value) {
        return;
    }
    return warn_color_check(rt, state, env);
}

//
// Reads the colour-disabling values of `env` and warns where one is set,
// as warn_on_deactivated_colors describes.
//
pub fn warn_color_check(rt: *Runtime, state: Value, env: Value) Thrown!void {
    assert(value_module.is_object(state));
    const node_disable = try environment_read(rt, env, "NODE_DISABLE_COLORS");
    const no_color = try environment_read(rt, env, "NO_COLOR");
    var name: []const u8 = "";
    if (node_disable != undefined_value and !value_is_text(rt, node_disable, "")) {
        name = "NODE_DISABLE_COLORS";
    }
    if (no_color != undefined_value and !value_is_text(rt, no_color, "")) {
        if (name.len == 0) {
            name = "NO_COLOR";
        } else {
            name = "NODE_DISABLE_COLORS' and 'NO_COLOR";
        }
    }
    if (name.len == 0) {
        return;
    }
    return warn_color_once(rt, state, name);
}

//
// Emits the deactivated-colours warning for environment name `name` through
// process.emitWarning with the Warning name node gives, and records it in
// the shared state after the call, so it goes out once.
//
pub fn warn_color_once(rt: *Runtime, state: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    const process = node_shared.read_global(rt, "process") catch {
        _ = take_exception(rt);
        return;
    };
    const emit_warning = try optional_property(rt, process, "emitWarning");
    if (!is_function(emit_warning)) {
        return;
    }
    var buffer: [160]u8 = undefined;
    var length = append_text(&buffer, 0, "The '");
    length = append_text(&buffer, length, name);
    length = append_text(&buffer, length, "' env is ignored due to the 'FORCE_COLOR' env ");
    length = append_text(&buffer, length, "being set.");
    const message = node_shared.text_value(rt, buffer[0..length]);
    const warning_name = node_shared.text_value(rt, "Warning");
    _ = try call_value(rt, emit_warning, process, &.{ message, warning_name });
    node_shared.state_set(rt, state, "colorWarningShown", true_value);
    assert(value_module.is_object(state));
}

//
// Returns the colour depth a FORCE_COLOR value forces, warning first where
// the value is one node recognises, as node's getColorDepth switch gives: 4
// for the empty value, "1" and "true", 8 for "2", 24 for "3", and 1 for any
// other value, a value that is no string among them.
//
pub fn forced_color_depth_value(
    rt: *Runtime,
    state: Value,
    env: Value,
    force: Value,
) Thrown!u32 {
    assert(value_module.is_object(state));
    if (value_module.is_string(force) and string.length_of(force) == 0) {
        try warn_on_deactivated_colors(rt, state, env);
        return 4;
    }
    if (value_is_text(rt, force, "1") or value_is_text(rt, force, "true")) {
        try warn_on_deactivated_colors(rt, state, env);
        return 4;
    }
    if (value_is_text(rt, force, "2")) {
        try warn_on_deactivated_colors(rt, state, env);
        return 8;
    }
    if (value_is_text(rt, force, "3")) {
        try warn_on_deactivated_colors(rt, state, env);
        return 24;
    }
    return 1;
}

//
// Returns whether a TEAMCITY_VERSION value names a version with colour, by
// node's regular expression ^(9\.(0*[1-9]\d*)\.|\d{2,}\.) on its text.
//
pub fn teamcity_has_color(text: []const u8) bool {
    if (text.len >= 4 and text[0] == '9' and text[1] == '.') {
        var index: u32 = 2;
        while (index < text.len and text[index] == '0') {
            index += 1;
        }
        if (index < text.len and text[index] >= '1' and text[index] <= '9') {
            index += 1;
            while (index < text.len and text[index] >= '0' and text[index] <= '9') {
                index += 1;
            }
            if (index < text.len and text[index] == '.') {
                return true;
            }
        }
    }
    var digits: u32 = 0;
    while (digits < text.len and text[digits] >= '0' and text[digits] <= '9') {
        digits += 1;
    }
    if (digits >= 2 and digits < text.len and text[digits] == '.') {
        return true;
    }
    return false;
}

//
// Returns the colour depth an exact TERM value gives where node's table
// holds one, or null where it holds none. The value is already lower case.
//
pub fn term_exact_depth(term: []const u8) ?u32 {
    assert(term.len > 0);
    const true_color = [_][]const u8{
        "mosh",
        "rxvt-unicode-24bit",
        "terminator",
        "xterm-kitty",
    };
    for (true_color) |name| {
        if (std.mem.eql(u8, term, name)) {
            return 24;
        }
    }
    const sixteen = [_][]const u8{
        "cons25",
        "console",
        "cygwin",
        "dtterm",
        "eterm",
        "gnome",
        "hurd",
        "jfbterm",
        "konsole",
        "kterm",
        "mlterm",
        "putty",
        "st",
    };
    for (sixteen) |name| {
        if (std.mem.eql(u8, term, name)) {
            return 4;
        }
    }
    return null;
}

//
// Returns whether a lower-case TERM value names a terminal with colour, by
// the parts and prefixes node's getColorDepth looks for, in node's order:
// ansi, color, linux and direct anywhere, then a console name of the form
// con, digits, x and a digit, and the rxvt, screen, xterm, vt100 and vt220
// prefixes.
//
pub fn term_carries_color(term: []const u8) bool {
    assert(term.len > 0);
    const parts = [_][]const u8{ "ansi", "color", "linux", "direct" };
    for (parts) |part| {
        if (std.mem.indexOf(u8, term, part) != null) {
            return true;
        }
    }
    if (term_console_name(term)) {
        return true;
    }
    const prefixes = [_][]const u8{ "rxvt", "screen", "xterm", "vt100", "vt220" };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, term, prefix)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether a lower-case TERM value matches node's console pattern:
// con, zero or more digits, x and a digit, at its start.
//
pub fn term_console_name(term: []const u8) bool {
    assert(term.len > 0);
    if (!std.mem.startsWith(u8, term, "con")) {
        return false;
    }
    var index: u32 = 3;
    while (index < term.len and term[index] >= '0' and term[index] <= '9') {
        index += 1;
    }
    if (index >= term.len or term[index] != 'x') {
        return false;
    }
    index += 1;
    if (index >= term.len) {
        return false;
    }
    return term[index] >= '0' and term[index] <= '9';
}

//
// Returns the colour depth the Windows release gives, as node's
// getColorDepth reads os.release split on dots: 24 from Windows 10 build
// 14931, 8 from build 10586, and 4 below that or where the release cannot
// be read. Node caches the split release; the release does not change
// while a program runs, so reading it each time gives the same depth.
//
pub fn windows_color_depth(rt: *Runtime) u32 {
    var buffer: [128]u8 = undefined;
    const release = platform_module.system_release(&rt.platform, &buffer);
    if (release == null) {
        return 4;
    }
    const major = release_part(release.?, 0);
    if (major < 10) {
        return 4;
    }
    const build = release_part(release.?, 2);
    if (build >= 14931) {
        return 24;
    }
    if (build >= 10586) {
        return 8;
    }
    return 4;
}

//
// Returns part `wanted` of a dotted release text as a number, converting
// it as node's unary plus converts the part: a part that is no number, or
// a part the text does not hold, gives NaN, which compares below every
// depth threshold.
//
pub fn release_part(release: []const u8, wanted: u32) f64 {
    assert(release.len > 0);
    var part: u32 = 0;
    var start: u32 = 0;
    var index: u32 = 0;
    while (index <= release.len) {
        if (index == release.len or release[index] == '.') {
            if (part == wanted) {
                return release_number(release[start..index]);
            }
            part += 1;
            start = index + 1;
        }
        index += 1;
    }
    return std.math.nan(f64);
}

//
// Returns the number a release part holds, or NaN where it holds no
// digits, as node's unary plus gives for such a part. A part of digits
// alone is the number they name; anything else is NaN here, where node's
// conversion of a part with other characters is also NaN unless the part
// is empty, which gives zero, or carries a sign or spaces, which a system
// release does not.
//
pub fn release_number(part: []const u8) f64 {
    if (part.len == 0) {
        return 0;
    }
    var value: f64 = 0;
    for (part) |byte| {
        if (byte < '0' or byte > '9') {
            return std.math.nan(f64);
        }
        value = value * 10 + @as(f64, @floatFromInt(byte - '0'));
    }
    assert(value >= 0);
    return value;
}

//
// Returns the colour depth environment value `env` gives, following node's
// getColorDepth check by check in its order: FORCE_COLOR, the
// colour-disabling values and a dumb TERM, the Windows release, TMUX, Azure
// DevOps, the CI environments, TeamCity, the terminal programs node knows,
// COLORTERM and TERM.
//
pub fn color_depth_of_environment(rt: *Runtime, state: Value, env: Value) Thrown!u32 {
    assert(value_module.is_object(state));
    const force = try environment_read(rt, env, "FORCE_COLOR");
    if (force != undefined_value) {
        const reread = try environment_read(rt, env, "FORCE_COLOR");
        return forced_color_depth_value(rt, state, env, reread);
    }
    const node_disable = try environment_read(rt, env, "NODE_DISABLE_COLORS");
    if (node_disable != undefined_value and !value_is_text(rt, node_disable, "")) {
        return 1;
    }
    const no_color = try environment_read(rt, env, "NO_COLOR");
    if (no_color != undefined_value and !value_is_text(rt, no_color, "")) {
        return 1;
    }
    const term_first = try environment_read(rt, env, "TERM");
    if (value_is_text(rt, term_first, "dumb")) {
        return 1;
    }
    if (rt.platform.os == .windows) {
        return windows_color_depth(rt);
    }
    const tmux = try environment_read(rt, env, "TMUX");
    if (conversions.to_boolean(tmux)) {
        return 24;
    }
    if (try environment_has_own(rt, env, "TF_BUILD")) {
        if (try environment_has_own(rt, env, "AGENT_NAME")) {
            return 4;
        }
    }
    if (try environment_has_own(rt, env, "CI")) {
        for (ci_environments) |held| {
            if (try environment_has_own(rt, env, held.name)) {
                return held.depth;
            }
        }
        const ci_name = try environment_read(rt, env, "CI_NAME");
        if (value_is_text(rt, ci_name, "codeship")) {
            return 8;
        }
        return 1;
    }
    if (!value_module.is_object(env)) {
        var buffer: [160]u8 = undefined;
        var length = append_text(&buffer, 0, "Cannot use 'in' operator to search for ");
        length = append_text(&buffer, length, "'TEAMCITY_VERSION' in ");
        var text = undefined_value;
        if (value_module.is_symbol(env)) {
            const description = try node_shared.property(rt, env, "description");
            var symbol_text = node_shared.text_value(rt, "Symbol(");
            if (description != undefined_value) {
                symbol_text = try string.concat(rt, symbol_text, description);
            }
            text = try string.concat(rt, symbol_text, node_shared.text_value(rt, ")"));
        } else {
            text = try conversions.to_string(rt, env);
        }
        const gpa = runtime_state.system_allocator(rt);
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(gpa);
        string.append_utf8(rt, &bytes, gpa, text, true) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
        length = append_text(&buffer, length, bytes.items);
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    const teamcity_in = try object.has_property(rt, env, define.key_of(rt, "TEAMCITY_VERSION"));
    if (teamcity_in) {
        const version = try environment_read(rt, env, "TEAMCITY_VERSION");
        var text = try value_text_list(rt, version);
        defer text.deinit(runtime_state.system_allocator(rt));
        if (teamcity_has_color(text.items)) {
            return 4;
        }
        return 1;
    }
    const program = try environment_read(rt, env, "TERM_PROGRAM");
    if (value_is_text(rt, program, "iTerm.app")) {
        const version = try environment_read(rt, env, "TERM_PROGRAM_VERSION");
        if (!conversions.to_boolean(version)) {
            return 8;
        }
        var text = try value_text_list(rt, version);
        defer text.deinit(runtime_state.system_allocator(rt));
        if (text.items.len >= 2 and text.items[0] >= '0' and text.items[0] <= '2') {
            if (text.items[1] == '.') {
                return 8;
            }
        }
        return 24;
    }
    if (value_is_text(rt, program, "HyperTerm") or value_is_text(rt, program, "MacTerm")) {
        return 24;
    }
    if (value_is_text(rt, program, "Apple_Terminal")) {
        return 8;
    }
    const color_term = try environment_read(rt, env, "COLORTERM");
    if (value_is_text(rt, color_term, "truecolor")) {
        return 24;
    }
    const color_term_again = try environment_read(rt, env, "COLORTERM");
    if (value_is_text(rt, color_term_again, "24bit")) {
        return 24;
    }
    const term = try environment_read(rt, env, "TERM");
    if (conversions.to_boolean(term)) {
        const term_true = try environment_read(rt, env, "TERM");
        var true_text = try value_text_list(rt, term_true);
        defer true_text.deinit(runtime_state.system_allocator(rt));
        if (std.mem.indexOf(u8, true_text.items, "truecolor") != null) {
            return 24;
        }
        const term_256 = try environment_read(rt, env, "TERM");
        var text_256 = try value_text_list(rt, term_256);
        defer text_256.deinit(runtime_state.system_allocator(rt));
        if (std.mem.startsWith(u8, text_256.items, "xterm-256")) {
            return 8;
        }
        const term_lower = try environment_read(rt, env, "TERM");
        var lower = try value_text_list(rt, term_lower);
        defer lower.deinit(runtime_state.system_allocator(rt));
        for (lower.items) |*byte| {
            byte.* = std.ascii.toLower(byte.*);
        }
        if (term_exact_depth(lower.items)) |depth| {
            return depth;
        }
        if (term_carries_color(lower.items)) {
            return 4;
        }
    }
    const color_term_last = try environment_read(rt, env, "COLORTERM");
    if (conversions.to_boolean(color_term_last)) {
        return 4;
    }
    return 1;
}

//
// Returns whether a colour depth of `depth` bits covers `count` colours, as
// hasColors works it out from the depth: count is no more than two to the
// power of the depth.
//
pub fn depth_covers_count(depth: u32, count: f64) bool {
    assert(depth == 1 or depth == 4 or depth == 8 or depth == 24);
    assert(count >= 2);
    if (depth == 1) {
        return count <= 2;
    }
    if (depth == 4) {
        return count <= 16;
    }
    if (depth == 8) {
        return count <= 256;
    }
    return count <= 16777216;
}

//
// Returns an environment object holding the process environment's values for
// the names getColorDepth reads, from the platform layer, for where the
// process global or its env object is not there to read. A value longer than
// the buffer the platform layer is given is cut to that buffer.
//
pub fn platform_environment(rt: *Runtime) Value {
    const made = object.create_plain_object(rt);
    const names = [_][]const u8{
        "FORCE_COLOR",
        "NODE_DISABLE_COLORS",
        "NO_COLOR",
        "TERM",
        "TMUX",
        "TF_BUILD",
        "AGENT_NAME",
        "CI",
        "GITHUB_ACTIONS",
        "GITEA_ACTIONS",
        "CIRCLECI",
        "TRAVIS",
        "APPVEYOR",
        "GITLAB_CI",
        "BUILDKITE",
        "DRONE",
        "CI_NAME",
        "TEAMCITY_VERSION",
        "TERM_PROGRAM",
        "TERM_PROGRAM_VERSION",
        "COLORTERM",
    };
    for (names) |name| {
        var buffer: [256]u8 = undefined;
        const held = platform_module.environment_variable(&rt.platform, name, &buffer);
        if (held) |text| {
            node_shared.define_data(
                rt,
                made,
                name,
                node_shared.text_value(rt, text),
                attribute.default_data,
            );
        }
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the colour depth for an environment argument: the depth `env`
// gives where an argument is given, and the process environment's depth
// where it is undefined, as getColorDepth's default argument gives. The
// process environment is read through the process global's env object where
// it is there, so assignments to process.env are seen, and through the
// platform layer where it is not.
//
pub fn color_depth_for_argument(rt: *Runtime, state: Value, env: Value) Thrown!u32 {
    assert(value_module.is_object(state));
    if (env != undefined_value) {
        return color_depth_of_environment(rt, state, env);
    }
    const process = node_shared.read_global(rt, "process") catch {
        _ = take_exception(rt);
        return color_depth_of_environment(rt, state, platform_environment(rt));
    };
    const process_env = try optional_property(rt, process, "env");
    if (!value_module.is_object(process_env)) {
        return color_depth_of_environment(rt, state, platform_environment(rt));
    }
    return color_depth_of_environment(rt, state, process_env);
}

//
// Defines a method named `name` on a tty prototype, writable, enumerable and
// configurable as node defines tty methods, with the function name node gives
// it, which for several methods is the empty name. The function is a plain
// function with a prototype, as node's function expressions and declarations
// are. Returns the function.
//
pub fn define_tty_method(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, body, function_name, length, state);
    node_shared.define_data(rt, prototype, name, made, attribute.default_data);
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes a tty constructor: a plain function declaration's constructor, as
// node's ReadStream, WriteStream and handle constructor are, with a
// writable, non-enumerable, non-configurable prototype property holding
// `prototype`, whose constructor property points back, the constructor
// itself sitting under `parent`, and the shared state in its first slot.
//
pub fn create_tty_constructor(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    prototype: Value,
    parent: Value,
    state: Value,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    assert(value_module.is_object(state));
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        length,
        .{
            .constructor = true,
            .prototype = parent,
        },
    );
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    object.define_builtin_property(
        rt,
        prototype,
        runtime_state.name_value(rt, .constructor),
        made,
    );
    define.slots_of(made)[0] = state;
    assert(define.slots_of(made)[0] == state);
    return made;
}

//
// Makes the ReadStream class over Duplex, as node gives it over net.Socket,
// with setRawMode on its prototype.
//
pub fn create_read_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const duplex_prototype = try node_shared.property(rt, duplex, "prototype");
    const prototype = object.create_object(rt, duplex_prototype);
    const constructor = create_tty_constructor(
        rt,
        read_stream_constructor_body,
        "ReadStream",
        2,
        prototype,
        duplex,
        state,
    );
    _ = define_tty_method(rt, prototype, state, "setRawMode", set_raw_mode_body, "", 1);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the WriteStream class over Duplex, as node gives it over net.Socket,
// with isTTY true and the cursor, colour and size methods on its prototype in
// node's order.
//
pub fn create_write_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const duplex_prototype = try node_shared.property(rt, duplex, "prototype");
    const prototype = object.create_object(rt, duplex_prototype);
    const constructor = create_tty_constructor(
        rt,
        write_stream_constructor_body,
        "WriteStream",
        1,
        prototype,
        duplex,
        state,
    );
    node_shared.define_data(rt, prototype, "isTTY", true_value, attribute.default_data);
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "getColorDepth",
        get_color_depth_body,
        "getColorDepth",
        0,
    );
    _ = define_tty_method(rt, prototype, state, "hasColors", has_colors_body, "hasColors", 2);
    _ = define_tty_method(rt, prototype, state, "_refreshSize", refresh_size_body, "", 0);
    _ = define_tty_method(rt, prototype, state, "cursorTo", write_cursor_to_body, "", 3);
    _ = define_tty_method(rt, prototype, state, "moveCursor", write_move_cursor_body, "", 3);
    _ = define_tty_method(rt, prototype, state, "clearLine", write_clear_line_body, "", 2);
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "clearScreenDown",
        write_clear_screen_down_body,
        "",
        1,
    );
    _ = define_tty_method(rt, prototype, state, "getWindowSize", get_window_size_body, "", 0);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The ReadStream constructor: a Duplex stream reading descriptor `fd`, with
// isRaw and rawMode false and isTTY true, as node's constructor gives. An
// options object may carry highWaterMark and encoding for the readable side.
//
pub fn read_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const stream = try make_tty_stream(
        rt,
        state,
        call,
        argument(call, 0),
        argument(call, 1),
        false,
    );
    assert(value_module.is_object(stream));
    return stream;
}

//
// The WriteStream constructor: a Duplex stream writing descriptor `fd`, with
// columns and rows from _refreshSize, as node's constructor gives.
//
pub fn write_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const stream = try make_tty_stream(rt, state, call, argument(call, 0), undefined_value, true);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Throws node's ERR_INVALID_FD error for a descriptor value node does not
// accept, with the value's text in the message as node puts it.
//
pub fn throw_invalid_fd(rt: *Runtime, given: Value) Thrown {
    const text = try conversions.to_string(rt, given);
    const prefix = node_shared.text_value(rt, "\"fd\" must be a positive integer: ");
    const message = try string.concat(rt, prefix, text);
    const constructor = try node_shared.read_global(rt, "RangeError");
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_FD"));
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the tty handle prototype the shared state holds, making it and
// its TTY constructor first where the state holds none: getWindowSize,
// setRawMode and setBlocking as node gives them on the handle prototype,
// with the fd, bytesRead, bytesWritten and writeQueueSize readings and
// hasPendingRead and isStreamBase that node's handle prototype chain
// gives.
//
pub fn tty_handle_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = try node_shared.state_get(rt, state, "TTYPrototype");
    if (!value_module.is_object(held)) {
        return make_tty_handle_prototype(rt, state);
    }
    return held;
}

//
// Makes the tty handle prototype and its TTY constructor and holds both in
// the shared state, returning the prototype.
//
pub fn make_tty_handle_prototype(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = create_tty_constructor(
        rt,
        tty_handle_constructor_body,
        "TTY",
        0,
        prototype,
        0,
        state,
    );
    node_shared.state_set(rt, state, "TTY", constructor);
    node_shared.state_set(rt, state, "TTYPrototype", prototype);
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "getWindowSize",
        handle_get_window_size_body,
        "getWindowSize",
        0,
    );
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "setRawMode",
        handle_set_raw_mode_body,
        "setRawMode",
        0,
    );
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "setBlocking",
        handle_set_blocking_body,
        "setBlocking",
        0,
    );
    _ = define_tty_method(
        rt,
        prototype,
        state,
        "hasPendingRead",
        handle_has_pending_read_body,
        "hasPendingRead",
        0,
    );
    _ = define_tty_method(rt, prototype, state, "readStart", handle_read_start_body, "readStart", 0);
    _ = define_tty_method(rt, prototype, state, "readStop", handle_read_stop_body, "readStop", 0);
    node_shared.define_data(rt, prototype, "isStreamBase", true_value, attribute.default_data);
    define_handle_reading(rt, prototype, state, "fd", handle_fd_body);
    define_handle_reading(rt, prototype, state, "bytesRead", handle_bytes_read_body);
    define_handle_reading(rt, prototype, state, "bytesWritten", handle_bytes_written_body);
    define_handle_reading(rt, prototype, state, "writeQueueSize", handle_write_queue_body);
    assert(value_module.is_object(prototype));
    return prototype;
}

//
// Defines a reading named `name` on the tty handle prototype: a getter
// with no setter, neither enumerable nor configurable, as node's handle
// readings are defined.
//
pub fn define_handle_reading(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    const key = define.key_of(rt, name);
    const getter = define.create_function(rt, body, define.accessor_name(rt, key, "get "), 0);
    define.slots_of(getter)[0] = state;
    object.define_accessor_with_attributes(rt, prototype, key, getter, undefined_value, 0);
    assert(define.slots_of(getter)[0] == state);
}

//
// Makes a tty handle for the stream `holder` describes, under the handle
// prototype, and records it in the shared state's WeakMap where the handle
// methods find the holder. The caller also records the stream there.
//
pub fn make_tty_handle(rt: *Runtime, state: Value, holder: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const prototype = try tty_handle_prototype(rt, state);
    const made = object.create_object(rt, prototype);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    assert(value_module.is_object(made));
    return made;
}

//
// The TTY constructor behind a handle's constructor property: a handle for
// descriptor `fd`, as node's handle creation gives, throwing
// ERR_TTY_INIT_FAILED where the descriptor cannot be a tty handle and
// filling the context object's code, message, errno and syscall fields
// where a context object is given, as node's does before it throws in the
// stream constructors. A plain call gives a handle too, where node's
// constructor also gives one.
//
pub fn tty_handle_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const given = argument(call, 0);
    var fd: f64 = -1;
    if (value_module.is_number(given)) {
        fd = value_module.to_number_unchecked(given);
    }
    if (!is_valid_fd_number(fd) or !fd_can_be_tty(rt, fd)) {
        const context = argument(call, 1);
        if (value_module.is_object(context)) {
            const data = attribute.default_data;
            const failure = tty_init_failure(rt.platform.os);
            const errno_value = value_module.from_number(@floatFromInt(failure.errno));
            node_shared.define_data(rt, context, "errno", errno_value, data);
            const code = node_shared.text_value(rt, failure.code);
            node_shared.define_data(rt, context, "code", code, data);
            const message = node_shared.text_value(rt, failure.message);
            node_shared.define_data(rt, context, "message", message, data);
            const syscall = node_shared.text_value(rt, "uv_tty_init");
            node_shared.define_data(rt, context, "syscall", syscall, data);
        }
        return throw_tty_init_failed(rt);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "fd", fd);
    set_field_bool(rt, holder, "writing", false);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "reading", false);
    set_field_number(rt, holder, "bytesRead", 0);
    set_field_number(rt, holder, "bytesWritten", 0);
    const saved = string.string_from_latin1(rt, &([_]u8{0} ** 128));
    set_field(rt, holder, "saved", saved);
    set_field_bool(rt, holder, "savedValid", false);
    const made = try make_tty_handle(rt, state, holder);
    set_field(rt, holder, "handle", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder of the tty handle `this` is, or throws the TypeError
// node's handle methods throw for a receiver that is no handle.
//
pub fn holder_of_handle(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = try holder_if_stream(rt, state, this);
    if (!value_module.is_object(holder)) {
        return errors.throw_type_error(rt, "Illegal invocation");
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// getWindowSize(winSize) on a tty handle: fills the array with the
// terminal's columns and rows and gives zero, or gives the negative error
// number, ENOTTY where the descriptor is no terminal, leaving the array as
// it was. An argument that is no array throws a TypeError, where node's
// handle stops the process on its own check.
//
pub fn handle_get_window_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_handle(rt, state, call.this);
    const win_size = argument(call, 0);
    const array_global = try node_shared.read_global(rt, "Array");
    const is_array = try call_method(rt, array_global, "isArray", &.{win_size});
    if (is_array != true_value) {
        return errors.throw_type_error(rt, "The \"winSize\" argument must be an array");
    }
    var columns: u32 = 0;
    var rows: u32 = 0;
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    const failed = platform_module.terminal_size(&rt.platform, fd, &columns, &rows);
    if (failed != 0) {
        return value_module.from_number(@floatFromInt(failed));
    }
    try node_shared.array_set(rt, win_size, 0, value_module.from_number(@floatFromInt(columns)));
    try node_shared.array_set(rt, win_size, 1, value_module.from_number(@floatFromInt(rows)));
    assert(columns <= 65535);
    return value_module.from_number(0);
}

//
// setRawMode(mode) on a tty handle: puts the terminal in the mode node's
// numbers name, zero for normal, two for io and three for raw, and gives
// zero, or gives the negative error number where the descriptor is no
// terminal or the mode is no mode node knows. The settings the terminal
// had are kept in the holder, so normal mode restores them, and normal
// mode with no settings kept does no work and gives zero, as node's
// handle gives on a pipe.
//
pub fn handle_set_raw_mode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_handle(rt, state, call.this);
    const given = argument(call, 0);
    var mode: u32 = 0;
    if (value_module.is_number(given)) {
        const held = value_module.to_number_unchecked(given);
        if (held == 0 or held == 2 or held == 3) {
            mode = @intFromFloat(held);
        } else {
            if (field_bool(rt, holder, "savedValid") or
                fd_is_tty(rt, field_number(rt, holder, "fd")))
            {
                return value_module.from_number(-22);
            }
            return value_module.from_number(-25);
        }
    } else {
        return value_module.from_number(-25);
    }
    var saved: [128]u8 = std.mem.zeroes([128]u8);
    const saved_text = field(rt, holder, "saved");
    const units = string.units_of(rt, saved_text);
    if (units.latin1) |held| {
        @memcpy(saved[0..held.len], held);
    }
    var saved_valid = field_bool(rt, holder, "savedValid");
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    const failed = platform_module.terminal_set_mode(
        &rt.platform,
        fd,
        mode,
        &saved,
        &saved_valid,
    );
    set_field(rt, holder, "saved", string.string_from_latin1(rt, &saved));
    set_field_bool(rt, holder, "savedValid", saved_valid);
    assert(mode <= 3);
    return value_module.from_number(@floatFromInt(failed));
}

//
// setBlocking(blocking) on a tty handle: gives zero. Descriptor writes in
// jsn wait for the descriptor in every case, so the handle is blocking
// whatever this is given, as a terminal handle node sets blocking is.
//
pub fn handle_set_blocking_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try holder_of_handle(rt, state, call.this);
    assert(value_module.is_object(state));
    return value_module.from_number(0);
}

//
// hasPendingRead() on a tty handle: false, because a read that waits is the
// event loop's (descriptor-reads.zig), and the handle holds none.
//
pub fn handle_has_pending_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try holder_of_handle(rt, state, call.this);
    assert(value_module.is_object(state));
    return false_value;
}

//
// The fd reading of a tty handle: the descriptor it was made for.
//
pub fn handle_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_handle(rt, state, call.this);
    const fd = field_number(rt, holder, "fd");
    assert(fd >= 0);
    return value_module.from_number(fd);
}

//
// The bytesRead reading of a tty handle: the bytes its stream has read.
//
pub fn handle_bytes_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_handle(rt, state, call.this);
    const count = field_number(rt, holder, "bytesRead");
    assert(count >= 0);
    return value_module.from_number(count);
}

//
// The bytesWritten reading of a tty handle: the bytes its stream has
// written.
//
pub fn handle_bytes_written_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_handle(rt, state, call.this);
    const count = field_number(rt, holder, "bytesWritten");
    assert(count >= 0);
    return value_module.from_number(count);
}

//
// The writeQueueSize reading of a tty handle: zero, because a descriptor
// write in jsn finishes before its callback runs, queueing no bytes in
// the handle.
//
pub fn handle_write_queue_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try holder_of_handle(rt, state, call.this);
    assert(value_module.is_object(state));
    return value_module.from_number(0);
}

//
// The error uv_tty_init gives for a descriptor that cannot be a tty handle: EINVAL on
// POSIX, and EBADF on Windows, where libuv refuses any handle that is no console.
//
pub const TtyInitFailure = struct {
    errno: i32,
    code: []const u8,
    message: []const u8,
};

//
// Returns the error uv_tty_init gives on `os` for a descriptor that cannot be a tty handle.
//
pub fn tty_init_failure(os: platform_module.Os) TtyInitFailure {
    return switch (os) {
        .windows => .{ .errno = -4083, .code = "EBADF", .message = "bad file descriptor" },
        .linux, .macos => .{ .errno = -22, .code = "EINVAL", .message = "invalid argument" },
    };
}

//
// Throws node's ERR_TTY_INIT_FAILED error, a SystemError holding the info
// node's tty handle creation gives where the descriptor cannot be a tty
// handle: errno -22, code EINVAL, message invalid argument and syscall
// uv_tty_init (EBADF on Windows), with errno and syscall also on the error itself.
//
pub fn throw_tty_init_failed(rt: *Runtime) Thrown {
    const failure = tty_init_failure(rt.platform.os);
    var message_buffer: [128]u8 = undefined;
    const message = std.fmt.bufPrint(
        &message_buffer,
        "TTY initialization failed: uv_tty_init returned {s} ({s})",
        .{ failure.code, failure.message },
    ) catch unreachable;
    const errno_value = value_module.from_number(@floatFromInt(failure.errno));
    const made = try make_coded_error(rt, "Error", "ERR_TTY_INIT_FAILED", message);
    const data = attribute.default_data;
    node_shared.define_data(
        rt,
        made,
        "name",
        node_shared.text_value(rt, "SystemError"),
        attribute.writable | attribute.configurable,
    );
    const info = object.create_plain_object(rt);
    node_shared.define_data(rt, info, "errno", errno_value, data);
    node_shared.define_data(rt, info, "code", node_shared.text_value(rt, failure.code), data);
    const info_message = node_shared.text_value(rt, failure.message);
    node_shared.define_data(rt, info, "message", info_message, data);
    node_shared.define_data(rt, info, "syscall", node_shared.text_value(rt, "uv_tty_init"), data);
    node_shared.define_data(rt, made, "info", info, attribute.enumerable | attribute.configurable);
    node_shared.define_data(rt, made, "errno", errno_value, data);
    node_shared.define_data(rt, made, "syscall", node_shared.text_value(rt, "uv_tty_init"), data);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns whether descriptor `fd` can be a tty handle, as node's handle
// creation decides: a terminal descriptor can, and so can a pipe or a
// socket descriptor, standard or not. Any other descriptor cannot: a
// regular file, a directory, a character device that is no terminal such
// as /dev/null, and a closed descriptor among them. On Windows a
// descriptor past the standard streams cannot, because the platform layer
// holds no handle for it.
//
pub fn fd_can_be_tty(rt: *Runtime, fd: f64) bool {
    assert(fd >= 0);
    assert(fd <= fd_max);
    if (fd_is_tty(rt, fd)) {
        return true;
    }
    var status: platform_module.FileStat = undefined;
    const failed = platform_module.fd_stat(&rt.platform, @intFromFloat(fd), &status);
    if (failed != 0) {
        return false;
    }
    const kind = status.mode & 0o170000;
    if (kind == 0o010000) {
        return true;
    }
    if (kind == 0o140000) {
        return true;
    }
    return false;
}

//
// Spreads the own enumerable properties of `options` over `target`, as
// node's constructor spreads the caller's options into the socket options:
// each value is read once, a getter among them running, and defined on the
// target, and a null or undefined options spreads nothing. A string
// options spreads its indexes.
//
pub fn spread_options(rt: *Runtime, target: Value, options: Value) Thrown!void {
    assert(value_module.is_object(target));
    if (options == null_value or options == undefined_value) {
        return;
    }
    if (value_module.is_string(options)) {
        const length = string.length_of(options);
        var index: u64 = 0;
        while (index < length) {
            const key = object.index_key(@intCast(index));
            const value = try conversions.get_value_property(rt, options, key);
            try object.create_data_property_or_throw(rt, target, key, value);
            index += 1;
        }
        return;
    }
    if (!value_module.is_object(options)) {
        return;
    }
    const keys = try object.own_property_keys(rt, options);
    for (object.keys_of(keys)) |key| {
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(rt, options, key, &descriptor);
        if (!found) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const value = try conversions.get_value_property(rt, options, key);
        try object.create_data_property_or_throw(rt, target, key, value);
    }
}

//
// Makes one tty stream over Duplex for descriptor `fd_value`, following
// node's constructors: the descriptor is checked as fd >> 0 !== fd or fd < 0
// checks it, so a symbol or bigint descriptor throws the conversion error
// and any other value node does not accept throws ERR_INVALID_FD, and a
// descriptor that cannot be a tty handle throws ERR_TTY_INIT_FAILED. The
// stream options hold readableHighWaterMark 0, the tty handle and
// manualStart true with the caller's options spread over them for a read
// stream, as node spreads them into the socket options, and the read, write
// and destroy workings that move bytes through the platform layer. Those
// workings replace any the options carry, where node's socket would work
// through the options' handle for its reading and writing too; the handle
// the options carry is still the stream's _handle, so setRawMode and
// _refreshSize work through it as node's do. The stream sits under the
// prototype new.target names, or the class prototype for a plain call,
// which node answers with a new stream. A read stream then holds isRaw and
// rawMode false and isTTY true. A write stream sets its handle blocking,
// as node does to keep terminal output from interleaving, and holds
// columns and rows where the handle gives a window size.
//
pub fn make_tty_stream(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    fd_value: Value,
    options: Value,
    writing: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (value_module.is_bigint(fd_value)) {
        const message = "Cannot mix BigInt and other types, use explicit conversions";
        return errors.throw_type_error(rt, message);
    }
    const shifted = try conversions.to_int32(rt, fd_value);
    var valid = false;
    if (value_module.is_number(fd_value)) {
        const held = value_module.to_number_unchecked(fd_value);
        if (held >= 0 and held == @as(f64, @floatFromInt(shifted))) {
            valid = true;
        }
    }
    if (!valid) {
        return throw_invalid_fd(rt, fd_value);
    }
    const fd = value_module.to_number_unchecked(fd_value);
    if (!fd_can_be_tty(rt, fd)) {
        return throw_tty_init_failed(rt);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field_number(rt, holder, "fd", fd);
    set_field_bool(rt, holder, "writing", writing);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "reading", false);
    set_field_number(rt, holder, "bytesRead", 0);
    set_field_number(rt, holder, "bytesWritten", 0);
    const saved = string.string_from_latin1(rt, &([_]u8{0} ** 128));
    set_field(rt, holder, "saved", saved);
    set_field_bool(rt, holder, "savedValid", false);
    const handle = try make_tty_handle(rt, state, holder);
    set_field(rt, holder, "handle", handle);
    const stream_options = object.create_plain_object(rt);
    try node_shared.set_property(
        rt,
        stream_options,
        "readableHighWaterMark",
        value_module.from_number(0),
    );
    try node_shared.set_property(rt, stream_options, "handle", handle);
    try node_shared.set_property(rt, stream_options, "manualStart", true_value);
    if (!writing) {
        try spread_options(rt, stream_options, options);
    }
    const read = make_closure(rt, tty_read_body, "read", 1, state, holder);
    try node_shared.set_property(rt, stream_options, "read", read);
    const write = make_closure(rt, tty_write_body, "write", 3, state, holder);
    try node_shared.set_property(rt, stream_options, "write", write);
    const destroy = make_closure(rt, tty_destroy_body, "destroy", 2, state, holder);
    try node_shared.set_property(rt, stream_options, "destroy", destroy);
    const duplex = try node_shared.state_get(rt, state, "Duplex");
    const stream = try function.construct(rt, duplex, &.{stream_options}, duplex);
    var class_name: []const u8 = "ReadStream";
    if (writing) {
        class_name = "WriteStream";
    }
    const constructor = try node_shared.state_get(rt, state, class_name);
    const class_prototype = try node_shared.property(rt, constructor, "prototype");
    var prototype = class_prototype;
    if (call.new_target != undefined_value) {
        prototype = try node_shared.prototype_from_new_target(rt, call, class_prototype);
    }
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = take_exception(rt);
        return stream;
    };
    set_field(rt, holder, "stream", stream);
    const held_handle = try node_shared.property(rt, stream_options, "handle");
    node_shared.define_data(rt, stream, "_handle", held_handle, attribute.default_data);
    const holders = try node_shared.state_get(rt, state, "holders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ handle, holder });
    if (!writing) {
        node_shared.define_data(rt, stream, "isRaw", false_value, attribute.default_data);
        node_shared.define_data(rt, stream, "rawMode", false_value, attribute.default_data);
        node_shared.define_data(rt, stream, "isTTY", true_value, attribute.default_data);
    } else {
        _ = try call_method(rt, held_handle, "setBlocking", &.{true_value});
        const win_size = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, win_size, value_module.from_number(0));
        _ = try node_shared.array_push(rt, win_size, value_module.from_number(0));
        const failed = try call_method(rt, held_handle, "getWindowSize", &.{win_size});
        if (!conversions.to_boolean(failed)) {
            const columns = try node_shared.array_at(rt, win_size, 0);
            const rows = try node_shared.array_at(rt, win_size, 1);
            node_shared.define_data(rt, stream, "columns", columns, attribute.default_data);
            node_shared.define_data(rt, stream, "rows", rows, attribute.default_data);
        }
    }
    assert(value_module.is_object(stream));
    return stream;
}

//
// Takes the pending exception value and clears it, for a step whose failure
// the caller handles by giving what it already made.
//
pub fn take_exception(rt: *Runtime) Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    assert(thrown != value_module.empty_value);
    return thrown;
}

//
// The read working of a tty stream: starts reading when the handle doesn't read yet, as
// net.Socket's _read does.
//
pub fn tty_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const handle = field(rt, holder, "handle");
    if (!conversions.to_boolean(try node_shared.property(rt, handle, "reading"))) {
        try node_shared.set_property(rt, handle, "reading", true_value);
        start_reading(rt, holder);
    }
    return undefined_value;
}

//
// Starts a read of the stream's descriptor in the event loop, unless the stream is closed.
//
fn start_reading(rt: *Runtime, holder: Value) void {
    if (field_bool(rt, holder, "closed")) {
        return;
    }
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    descriptor_reads.start(rt, fd, holder, on_stream_read);
}

//
// readStart() and readStop() on a tty handle.
//
pub fn handle_read_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    start_reading(rt, try holder_of_handle(rt, node_shared.state_of(call), call.this));
    return value_module.from_number(0);
}

pub fn handle_read_stop_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try holder_of_handle(rt, node_shared.state_of(call), call.this);
    descriptor_reads.stop(rt, @intFromFloat(field_number(rt, holder, "fd")));
    return value_module.from_number(0);
}

//
// What a read of a terminal gives the stream, as net.Socket's onStreamRead does: the bytes as a
// Buffer, null at the end of the input, and the error that destroys the stream when the read
// failed. It reads on until the stream has enough.
//
fn on_stream_read(rt: *Runtime, holder: Value, failed: i32, bytes: []const u8) Thrown!void {
    const stream = field(rt, holder, "stream");
    const handle = field(rt, holder, "handle");
    const state = field(rt, holder, "state");
    if (failed != 0) {
        _ = try call_method(rt, stream, "destroy", &.{try make_system_error(rt, state, failed, "read")});
        return;
    }
    if (bytes.len == 0) {
        _ = try call_method(rt, stream, "push", &.{null_value});
        _ = try call_method(rt, stream, "read", &.{value_module.from_number(0)});
        return;
    }
    set_field_number(rt, holder, "bytesRead", field_number(rt, holder, "bytesRead") + @as(f64, @floatFromInt(bytes.len)));
    const pushed = try call_method(rt, stream, "push", &.{try buffer_from_bytes(rt, state, bytes)});
    if (!conversions.to_boolean(pushed)) {
        try node_shared.set_property(rt, handle, "reading", false_value);
    } else if (conversions.to_boolean(try node_shared.property(rt, handle, "reading"))) {
        start_reading(rt, holder);
    }
}

//
// The write working of a tty stream: writes the chunk's bytes to the
// descriptor through the platform layer and calls back with null, or with
// the error the write gives.
//
pub fn tty_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 2);
    var bytes = view_bytes(rt, state, argument(call, 0)) catch {
        const thrown = take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    if (bytes == null) {
        const expected = try text_array(rt, &.{ "string", "Buffer", "TypedArray", "DataView" });
        const made = node_shared.make_node_error(
            rt,
            try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE"),
            &.{ node_shared.text_value(rt, "chunk"), expected, argument(call, 0) },
        ) catch {
            const thrown = take_exception(rt);
            if (is_function(callback)) {
                _ = try call_value(rt, callback, call.this, &.{thrown});
            }
            return undefined_value;
        };
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{made});
        }
        return undefined_value;
    }
    const gpa = runtime_state.system_allocator(rt);
    defer bytes.?.deinit(gpa);
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    var written: u32 = 0;
    while (written < bytes.?.items.len) {
        var count: u32 = 0;
        const rest = bytes.?.items[written..];
        const failed = platform_module.fd_write(&rt.platform, fd, rest, &count);
        if (failed != 0) {
            const made = try make_system_error(rt, state, failed, "write");
            if (is_function(callback)) {
                _ = try call_value(rt, callback, call.this, &.{made});
            }
            return undefined_value;
        }
        if (count == 0) {
            break;
        }
        written += count;
    }
    const written_count = field_number(rt, holder, "bytesWritten") +
        @as(f64, @floatFromInt(written));
    set_field_number(rt, holder, "bytesWritten", written_count);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{null_value});
    }
    assert(written <= bytes.?.items.len);
    return undefined_value;
}

//
// The destroy working of a tty stream: closes the descriptor when it is not
// one of the three standard streams, which the process keeps, and calls back
// with the error it was given.
//
pub fn tty_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "closed")) {
        set_field_bool(rt, holder, "closed", true);
        const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
        descriptor_reads.stop(rt, fd);
        if (fd > 2) {
            _ = platform_module.file_close(&rt.platform, fd);
        }
    }
    const callback = argument(call, 1);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    }
    assert(field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// Returns the bytes of a Buffer or other view in a list the caller frees, or
// null when `value` is no view, through Buffer.from over the view's backing
// store as node:fs reads a chunk.
//
pub fn view_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!?std.ArrayList(u8) {
    assert(value_module.is_object(state));
    if (!value_module.is_object(value)) {
        return null;
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try call_method(rt, array_buffer, "isView", &.{value});
    if (is_view != true_value) {
        return null;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const backing = try node_shared.property(rt, value, "buffer");
    const offset = try node_shared.property(rt, value, "byteOffset");
    const length = try node_shared.property(rt, value, "byteLength");
    const made = try call_method(rt, buffer, "from", &.{ backing, offset, length });
    const latin1 = node_shared.text_value(rt, "latin1");
    const text = try call_method(rt, made, "toString", &.{latin1});
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    if (units.latin1) |held| {
        bytes.appendSlice(gpa, held) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    } else {
        for (units.utf16.?) |unit| {
            assert(unit < 256);
            bytes.append(gpa, @intCast(unit)) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
    assert(bytes.items.len == string.length_of(text));
    return bytes;
}

//
// Returns a Buffer holding `bytes`, through Buffer.from of their latin1 text.
//
pub fn buffer_from_bytes(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const text = string.string_from_latin1(rt, bytes);
    const latin1 = node_shared.text_value(rt, "latin1");
    const made = try call_method(rt, buffer, "from", &.{ text, latin1 });
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a system error for a failed descriptor operation: an Error with the
// code, syscall and errno properties node gives, the code from the error
// number where this module knows its name.
//
pub fn make_system_error(
    rt: *Runtime,
    state: Value,
    errno: i32,
    syscall: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(syscall.len > 0);
    const code = error_code_name(rt.platform.os, errno);
    var message_buffer: [128]u8 = undefined;
    var length = append_text(&message_buffer, 0, code);
    length = append_text(&message_buffer, length, ": ");
    length = append_text(&message_buffer, length, syscall);
    const made = try make_coded_error(rt, "Error", code, message_buffer[0..length]);
    try node_shared.set_property(rt, made, "syscall", node_shared.text_value(rt, syscall));
    const errno_value = value_module.from_number(@floatFromInt(-errno));
    try node_shared.set_property(rt, made, "errno", errno_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the error name for a system error number on a system, for the
// numbers a descriptor read or write gives, or EIO for one this module does
// not name.
//
pub fn error_code_name(os: platform_module.Os, errno: i32) []const u8 {
    assert(errno != 0);
    if (os == .windows) {
        // The handle gives libuv's Windows codes, such as -4029 for ENOTTY.
        const entry = node_uv_errors.find_by_code(-@as(i64, errno), .windows) orelse return "EIO";
        return entry.name;
    }
    switch (errno) {
        1 => return "EPERM",
        2 => return "ENOENT",
        4 => return "EINTR",
        5 => return "EIO",
        9 => return "EBADF",
        11 => return "EAGAIN",
        13 => return "EACCES",
        22 => return "EINVAL",
        25 => return "ENOTTY",
        28 => return "ENOSPC",
        32 => return "EPIPE",
        else => return "EIO",
    }
}

//
// Makes the error node's ErrnoException gives for a failed terminal working:
// an Error with the code the error number names, the message "<syscall>
// <code>", and errno and syscall properties, as setRawMode and _refreshSize
// emit it.
//
pub fn make_errno_error(rt: *Runtime, errno: i32, syscall: []const u8) Thrown!Value {
    assert(errno != 0);
    assert(syscall.len > 0);
    const code = error_code_name(rt.platform.os, @intCast(-errno));
    var buffer: [128]u8 = undefined;
    var length = append_text(&buffer, 0, syscall);
    length = append_text(&buffer, length, " ");
    length = append_text(&buffer, length, code);
    const made = try make_coded_error(rt, "Error", code, buffer[0..length]);
    try node_shared.set_property(rt, made, "syscall", node_shared.text_value(rt, syscall));
    try node_shared.set_property(rt, made, "errno", value_module.from_number(@floatFromInt(errno)));
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder of the tty stream `this` is where the shared state's
// WeakMap holds one, or undefined where it holds none, for the methods node
// gives no brand check, such as setRawMode on a plain object.
//
pub fn holder_if_stream(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return undefined_value;
    }
    const holders = try node_shared.state_get(rt, state, "holders");
    const held = try node_shared.call_weak_map(rt, holders, "get", &.{this});
    if (value_module.is_object(held)) {
        return held;
    }
    return undefined_value;
}

//
// Returns the receiver a plain method body works on: the object a `new`
// call made, where the method was constructed, and the call's receiver
// otherwise, as a plain function's `this` gives.
//
pub fn receiver_of(call: *const NativeCall, made: Value) Value {
    assert(made == undefined_value or value_module.is_object(made));
    if (made != undefined_value) {
        return made;
    }
    return call.this;
}

//
// setRawMode(mode): puts the terminal in raw mode for true or "raw", in
// the mode node calls "io" for "io", and back to normal mode for a falsy
// mode, recording isRaw and rawMode and giving the receiver back, as
// node's does. A string mode node does not know throws
// ERR_INVALID_ARG_VALUE. The receiver's _handle is given node's mode
// number where it holds one, and a failure it gives is emitted as an error
// event, leaving isRaw and rawMode as they were; a receiver with no
// _handle, or a null one, records the mode with no failure, as node's
// optional call on the handle gives.
//
pub fn set_raw_mode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    const mode = argument(call, 0);
    var raw_mode: Value = false_value;
    var tty_mode: f64 = 0;
    if (value_module.is_string(mode)) {
        if (string.equals_latin1(rt, mode, "io")) {
            raw_mode = mode;
            tty_mode = 2;
        } else {
            if (string.equals_latin1(rt, mode, "raw")) {
                raw_mode = mode;
                tty_mode = 3;
            } else {
                const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
                const name = node_shared.text_value(rt, "mode");
                const reason = node_shared.text_value(rt, "must be true, false, 'raw', or 'io'");
                return node_shared.throw_node_error(rt, constructor, &.{ name, mode, reason });
            }
        }
    } else {
        if (conversions.to_boolean(mode)) {
            raw_mode = node_shared.text_value(rt, "raw");
            tty_mode = 3;
        }
    }
    if (receiver == null_value or receiver == undefined_value) {
        var buffer: [80]u8 = undefined;
        var length = append_text(&buffer, 0, "Cannot read properties of ");
        if (receiver == null_value) {
            length = append_text(&buffer, length, "null");
        } else {
            length = append_text(&buffer, length, "undefined");
        }
        length = append_text(&buffer, length, " (reading '_handle')");
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    const handle = try optional_property(rt, receiver, "_handle");
    if (handle != undefined_value and handle != null_value) {
        const failed = try call_method(rt, handle, "setRawMode", &.{
            value_module.from_number(tty_mode),
        });
        if (conversions.to_boolean(failed)) {
            var errno: i32 = -25;
            if (value_module.is_number(failed)) {
                errno = @intFromFloat(value_module.to_number_unchecked(failed));
            }
            const failure = try make_errno_error(rt, errno, "setRawMode");
            _ = try call_method(rt, receiver, "emit", &.{ define.key_of(rt, "error"), failure });
            return node_shared.finish_construct(made, receiver);
        }
    }
    var is_raw = false_value;
    if (raw_mode != false_value) {
        is_raw = true_value;
    }
    try node_shared.set_property(rt, receiver, "isRaw", is_raw);
    try node_shared.set_property(rt, receiver, "rawMode", raw_mode);
    assert(raw_mode == false_value or value_module.is_string(raw_mode));
    return node_shared.finish_construct(made, receiver);
}

//
// getColorDepth(env): the colour depth of the terminal, from `env` where an
// argument is given and from the process environment where it is not, as
// node's default argument gives.
//
pub fn get_color_depth_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const depth = try color_depth_for_argument(rt, state, argument(call, 0));
    assert(depth == 1 or depth == 4 or depth == 8 or depth == 24);
    const result = value_module.from_number(@floatFromInt(depth));
    return node_shared.finish_construct(made, result);
}

//
// Throws the error node's validateInteger throws for argument `name` with
// value `given`, an integer from `low` to `high`: ERR_INVALID_ARG_TYPE where
// the value is no number, ERR_OUT_OF_RANGE naming an integer where it is no
// integer, and ERR_OUT_OF_RANGE naming the range where it lies outside it.
//
pub fn throw_invalid_integer(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    given: Value,
    low: f64,
    high: f64,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (!value_module.is_number(given)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, name, expected, given);
    }
    const held = value_module.to_number_unchecked(given);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    const name_value = node_shared.text_value(rt, name);
    if (held != @floor(held)) {
        const range = node_shared.text_value(rt, "an integer");
        return node_shared.throw_node_error(rt, constructor, &.{ name_value, range, given });
    }
    var buffer: [96]u8 = undefined;
    var length = append_text(&buffer, 0, ">= ");
    length = append_number_text(&buffer, length, low);
    length = append_text(&buffer, length, " && <= ");
    length = append_number_text(&buffer, length, high);
    const range = node_shared.text_value(rt, buffer[0..length]);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, range, given });
}

//
// Returns whether `given` is an integer from `low` to `high`, as node's
// validateInteger checks before it throws.
//
pub fn is_integer_in_range(given: Value, low: f64, high: f64) bool {
    if (!value_module.is_number(given)) {
        return false;
    }
    const held = value_module.to_number_unchecked(given);
    if (held != @floor(held)) {
        return false;
    }
    if (held < low or held > high) {
        return false;
    }
    return true;
}

//
// hasColors(count, env): whether the terminal covers `count` colours, from
// `env` where one is given. Where no env is given and the count is missing
// or an object, the count is the environment and sixteen colours are asked
// after, as node's hasColors gives. Any other count is validated as an
// integer from two up before the depth is read.
//
pub fn has_colors_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const given_count = argument(call, 0);
    const given_env = argument(call, 1);
    var count: f64 = 16;
    var env = given_env;
    if (given_env == undefined_value and
        (given_count == undefined_value or value_module.is_object(given_count)))
    {
        env = given_count;
    } else {
        if (!is_integer_in_range(given_count, 2, 9007199254740991)) {
            return throw_invalid_integer(
                rt,
                state,
                "count",
                given_count,
                2,
                9007199254740991,
            );
        }
        count = value_module.to_number_unchecked(given_count);
    }
    const depth = try color_depth_for_argument(rt, state, env);
    const result = depth_covers_count(depth, count);
    assert(result == true or result == false);
    return node_shared.finish_construct(made, value_module.from_boolean(result));
}

//
// _refreshSize(): reads the terminal size through the receiver's _handle
// into columns and rows and emits "resize" where the size changed, as
// node's does, and emits the failure as an error event where the size
// cannot be read. A receiver with no _handle throws the TypeError reading
// getWindowSize of undefined throws, as node's does.
//
pub fn refresh_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    if (receiver == null_value or receiver == undefined_value) {
        var buffer: [80]u8 = undefined;
        var length = append_text(&buffer, 0, "Cannot read properties of ");
        if (receiver == null_value) {
            length = append_text(&buffer, length, "null");
        } else {
            length = append_text(&buffer, length, "undefined");
        }
        length = append_text(&buffer, length, " (reading 'columns')");
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    const handle = try optional_property(rt, receiver, "_handle");
    if (handle == undefined_value) {
        const message = "Cannot read properties of undefined (reading 'getWindowSize')";
        return errors.throw_type_error(rt, message);
    }
    if (handle == null_value) {
        const message = "Cannot read properties of null (reading 'getWindowSize')";
        return errors.throw_type_error(rt, message);
    }
    const old_columns = try optional_property(rt, receiver, "columns");
    const old_rows = try optional_property(rt, receiver, "rows");
    const win_size = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, win_size, value_module.from_number(0));
    _ = try node_shared.array_push(rt, win_size, value_module.from_number(0));
    const failed = try call_method(rt, handle, "getWindowSize", &.{win_size});
    if (conversions.to_boolean(failed)) {
        var errno: i32 = -25;
        if (value_module.is_number(failed)) {
            errno = @intFromFloat(value_module.to_number_unchecked(failed));
        }
        const failure = try make_errno_error(rt, errno, "getWindowSize");
        _ = try call_method(rt, receiver, "emit", &.{ define.key_of(rt, "error"), failure });
        return node_shared.finish_construct(made, undefined_value);
    }
    const new_columns = try node_shared.array_at(rt, win_size, 0);
    const new_rows = try node_shared.array_at(rt, win_size, 1);
    if (!operators.strictly_equal(rt, old_columns, new_columns) or
        !operators.strictly_equal(rt, old_rows, new_rows))
    {
        try node_shared.set_property(rt, receiver, "columns", new_columns);
        try node_shared.set_property(rt, receiver, "rows", new_rows);
        _ = try call_method(rt, receiver, "emit", &.{define.key_of(rt, "resize")});
    }
    assert(value_module.is_object(state));
    return node_shared.finish_construct(made, undefined_value);
}

//
// getWindowSize(): an array of the receiver's columns and rows properties,
// undefined where the size is not known, as node gives by reading them.
//
pub fn get_window_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    if (receiver == null_value or receiver == undefined_value) {
        var buffer: [96]u8 = undefined;
        var length = append_text(&buffer, 0, "Cannot read properties of ");
        if (receiver == null_value) {
            length = append_text(&buffer, length, "null");
        } else {
            length = append_text(&buffer, length, "undefined");
        }
        length = append_text(&buffer, length, " (reading 'columns')");
        return errors.throw_type_error(rt, buffer[0..length]);
    }
    const columns = try optional_property(rt, receiver, "columns");
    const rows = try optional_property(rt, receiver, "rows");
    const made_array = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, made_array, columns);
    _ = try node_shared.array_push(rt, made_array, rows);
    assert(try node_shared.array_length(rt, made_array) == 2);
    return node_shared.finish_construct(made, made_array);
}

//
// cursorTo(x, y, callback) on a WriteStream: writes the cursorTo sequence to
// the receiver and gives what write gives, as node's method delegates to
// readline's cursorTo.
//
pub fn write_cursor_to_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    const result = try cursor_to_stream(
        rt,
        state,
        receiver,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return node_shared.finish_construct(made, result);
}

//
// moveCursor(dx, dy, callback) on a WriteStream: writes the moveCursor
// sequence to the receiver and gives what write gives.
//
pub fn write_move_cursor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    const result = try move_cursor_stream(
        rt,
        state,
        receiver,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    return node_shared.finish_construct(made, result);
}

//
// clearLine(dir, callback) on a WriteStream: writes the clearLine sequence
// to the receiver and gives what write gives.
//
pub fn write_clear_line_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    const result = try clear_line_stream(rt, state, receiver, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, result);
}

//
// clearScreenDown(callback) on a WriteStream: writes the clearScreenDown
// sequence to the receiver and gives what write gives.
//
pub fn write_clear_screen_down_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const receiver = receiver_of(call, made);
    const state = node_shared.state_of(call);
    const result = try clear_screen_down_stream(rt, state, receiver, argument(call, 0));
    return node_shared.finish_construct(made, result);
}

//
// cursorTo(stream, x, y, callback) of node:readline: validates the callback,
// takes a callback in the row's place, throws ERR_INVALID_ARG_VALUE for a
// NaN column or row, queues the callback on the next tick and gives true
// where there is no stream or neither coordinate is a number, throws
// ERR_INVALID_CURSOR_POS where the row is a number and the column is not,
// and otherwise writes the sequence and gives what write gives, in node's
// order.
//
pub fn cursor_to_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    x: Value,
    y: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    try validate_callback(rt, state, callback);
    var row = y;
    var held_callback = callback;
    if (is_function(row)) {
        held_callback = row;
        row = undefined_value;
    }
    if (value_module.is_number(x) and std.math.isNan(value_module.to_number_unchecked(x))) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const name = node_shared.text_value(rt, "x");
        return node_shared.throw_node_error(rt, constructor, &.{ name, x });
    }
    if (value_module.is_number(row) and std.math.isNan(value_module.to_number_unchecked(row))) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const name = node_shared.text_value(rt, "y");
        return node_shared.throw_node_error(rt, constructor, &.{ name, row });
    }
    const no_stream = stream == null_value or stream == undefined_value;
    if (no_stream or (!value_module.is_number(x) and !value_module.is_number(row))) {
        return callback_next_tick(rt, held_callback);
    }
    if (!value_module.is_number(x)) {
        const message = "Cannot set cursor row without setting its column";
        return throw_coded_error(rt, "TypeError", "ERR_INVALID_CURSOR_POS", message);
    }
    const column = value_module.to_number_unchecked(x);
    var row_number: ?f64 = null;
    if (value_module.is_number(row)) {
        row_number = value_module.to_number_unchecked(row);
    }
    var buffer: [128]u8 = undefined;
    const length = cursor_to_sequence(&buffer, column, row_number);
    assert(length <= buffer.len);
    return write_to_stream(rt, stream, buffer[0..length], held_callback);
}

//
// Returns the moveCursor sequence text for the values `dx` and `dy`, as
// node's template substitutions write them: the value itself where it is
// above zero and its negation where it is below, compared and converted as
// JavaScript compares and converts them.
//
pub fn move_cursor_text(rt: *Runtime, dx: Value, dy: Value) Thrown!Value {
    var text = node_shared.text_value(rt, "");
    const zero = value_module.from_number(0);
    if (try operators.compare(rt, .less, dx, zero)) {
        text = try string.concat(rt, text, node_shared.text_value(rt, "\x1b["));
        const negated = try operators.negate(rt, dx);
        text = try string.concat(rt, text, try conversions.to_string(rt, negated));
        text = try string.concat(rt, text, node_shared.text_value(rt, "D"));
    } else {
        if (try operators.compare(rt, .greater, dx, zero)) {
            text = try string.concat(rt, text, node_shared.text_value(rt, "\x1b["));
            text = try string.concat(rt, text, try conversions.to_string(rt, dx));
            text = try string.concat(rt, text, node_shared.text_value(rt, "C"));
        }
    }
    if (try operators.compare(rt, .less, dy, zero)) {
        text = try string.concat(rt, text, node_shared.text_value(rt, "\x1b["));
        const negated = try operators.negate(rt, dy);
        text = try string.concat(rt, text, try conversions.to_string(rt, negated));
        text = try string.concat(rt, text, node_shared.text_value(rt, "A"));
    } else {
        if (try operators.compare(rt, .greater, dy, zero)) {
            text = try string.concat(rt, text, node_shared.text_value(rt, "\x1b["));
            text = try string.concat(rt, text, try conversions.to_string(rt, dy));
            text = try string.concat(rt, text, node_shared.text_value(rt, "B"));
        }
    }
    assert(value_module.is_string(text));
    return text;
}

//
// moveCursor(stream, dx, dy, callback) of node:readline: validates the
// callback, queues it on the next tick and gives true where there is no
// stream or both moves are falsy, and otherwise writes the sequence, empty
// where neither move compares away from zero, and gives what write gives, in
// node's order.
//
pub fn move_cursor_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    dx: Value,
    dy: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    try validate_callback(rt, state, callback);
    const no_stream = stream == null_value or stream == undefined_value;
    if (no_stream or (!conversions.to_boolean(dx) and !conversions.to_boolean(dy))) {
        return callback_next_tick(rt, callback);
    }
    const text = try move_cursor_text(rt, dx, dy);
    return write_text_to_stream(rt, stream, text, callback);
}

//
// clearLine(stream, dir, callback) of node:readline: validates the callback,
// queues it on the next tick and gives true where there is no stream, and
// otherwise writes the sequence the sign of `dir` chooses, compared as
// JavaScript compares it, and gives what write gives.
//
pub fn clear_line_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    dir: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    try validate_callback(rt, state, callback);
    if (stream == null_value or stream == undefined_value) {
        return callback_next_tick(rt, callback);
    }
    const zero = value_module.from_number(0);
    var sequence: []const u8 = "\x1b[2K";
    if (try operators.compare(rt, .less, dir, zero)) {
        sequence = "\x1b[1K";
    } else {
        if (try operators.compare(rt, .greater, dir, zero)) {
            sequence = "\x1b[0K";
        }
    }
    return write_to_stream(rt, stream, sequence, callback);
}

//
// clearScreenDown(stream, callback) of node:readline: validates the
// callback, queues it on the next tick and gives true where there is no
// stream, and otherwise writes the sequence and gives what write gives.
//
pub fn clear_screen_down_stream(
    rt: *Runtime,
    state: Value,
    stream: Value,
    callback: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    try validate_callback(rt, state, callback);
    if (stream == null_value or stream == undefined_value) {
        return callback_next_tick(rt, callback);
    }
    var buffer: [64]u8 = undefined;
    const length = clear_screen_down_sequence(&buffer);
    assert(length > 0);
    return write_to_stream(rt, stream, buffer[0..length], callback);
}

test {
    _ = @import("node-tty.test.zig");
}

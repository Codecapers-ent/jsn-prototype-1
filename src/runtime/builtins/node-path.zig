//
// Implements node:path in Zig: the path functions of node for POSIX and Windows paths,
// following node's own lib/path.js from v26.15.0 as the JavaScript module in
// src/node/path.js wrote it, so every function gives that module's result, also for odd
// inputs such as empty strings, repeated separators, `..` above the root, UNC paths,
// drive letters and Windows reserved device names. The win32 and posix objects hold
// each other under their win32 and posix properties, and the module's default export and
// named exports are the half for the platform the program runs on. resolve reads the
// current directory from the platform layer, and the platform is the runtime's own.
// join, relative and
// toNamespacedPath read normalize or resolve from their half object at call time, as the
// JavaScript read them, and the errors are the ones the JavaScript built: a TypeError
// from the global TypeError with code ERR_INVALID_ARG_TYPE assigned to it.
// node-modules.zig evaluates the module by calling evaluate_path here.
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// A list of UTF-16 code units being built into a path string. The JavaScript worked on
// strings by code unit, with charCodeAt and slice, so this file works on units too and
// a lone surrogate in a path stays the unit it was.
//
pub const UnitList = std.ArrayList(u16);

//
// The two half objects of node:path and the state their functions share: the state
// holds the halves under win32 and posix, so a function that reads another function
// from its half at call time finds the object the program sees.
//
pub const PathObjects = struct {
    //
    // The win32 half object, holding the Windows path functions.
    //
    win32: Value,

    //
    // The posix half object, holding the POSIX path functions.
    //
    posix: Value,

    //
    // The shared state each function keeps in its first slot.
    //
    state: Value,
};

//
// Fills node:path's exports: the half for the platform the program runs on as the
// default export, resolve, normalize, isAbsolute, join, relative, toNamespacedPath,
// dirname, basename, extname, format, parse, matchesGlob, sep and delimiter read from
// that half as the destructuring in the JavaScript module read them, and the win32 and
// posix halves. The module has no dependencies.
//
pub fn evaluate_path(rt: *Runtime, index: u64) Thrown!void {
    const objects = try create_path_objects(rt);
    assert(value_module.is_object(objects.win32));
    assert(value_module.is_object(objects.posix));
    const platform_half = default_half(rt, objects);
    assert(value_module.is_object(platform_half));
    try node_modules.set_export(rt, index, "default", platform_half);
    const names = [_][]const u8{
        "resolve",        "normalize", "isAbsolute", "join",
        "relative",       "toNamespacedPath", "dirname", "basename",
        "extname",        "format",    "parse",      "matchesGlob",
        "sep",            "delimiter",
    };
    // Unrolled, so each name is a label: exporting a function names nothing, and an import of
    // it names it (docs/tree-shaking.md).
    inline for (names) |name| {
        const value = try node_modules.property_of(rt, platform_half, runtime_state.label(name));
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, runtime_state.label(name), value);
    }
    try node_modules.set_export(rt, index, "win32", objects.win32);
    try node_modules.set_export(rt, index, "posix", objects.posix);
}

//
// Makes the win32 and posix half objects and the state their functions share, and
// points each half's win32 and posix properties at the halves, as the assignments after
// the object literals in the JavaScript module did. Returns the halves and the state.
//
pub fn create_path_objects(rt: *Runtime) Thrown!PathObjects {
    const state = node_shared.make_state(rt);
    assert(value_module.is_object(state));
    const win32 = create_half(rt, state, true);
    const posix = create_half(rt, state, false);
    assert(value_module.is_object(win32));
    assert(value_module.is_object(posix));
    node_shared.state_set(rt, state, "win32", win32);
    node_shared.state_set(rt, state, "posix", posix);
    try node_modules.set_property_of(rt, win32, "win32", win32);
    try node_modules.set_property_of(rt, posix, "win32", win32);
    try node_modules.set_property_of(rt, win32, "posix", posix);
    try node_modules.set_property_of(rt, posix, "posix", posix);
    const objects: PathObjects = .{
        .win32 = win32,
        .posix = posix,
        .state = state,
    };
    return objects;
}

//
// Returns the half for the platform the program runs on: win32 on Windows and posix
// everywhere else, as the JavaScript module chose between them.
//
pub fn default_half(rt: *Runtime, objects: PathObjects) Value {
    assert(value_module.is_object(objects.win32));
    assert(value_module.is_object(objects.posix));
    if (is_windows_platform(rt)) {
        return objects.win32;
    }
    return objects.posix;
}

//
// Returns whether the program runs on Windows, from the runtime's platform.
//
pub fn is_windows_platform(rt: *Runtime) bool {
    const windows = rt.platform.os == .windows;
    if (windows) {
        assert(rt.platform.os != .linux);
        assert(rt.platform.os != .macos);
    }
    return windows;
}

//
// Makes one half object, win32 when `windows` is set and posix when it is not: its
// functions in the order the object literal in the JavaScript module held them, then
// sep, delimiter and win32 and posix holding null until create_path_objects points
// them at the halves. Every property is writable, enumerable and configurable, as an
// object literal makes them. Returns the object.
//
pub fn create_half(rt: *Runtime, state: Value, windows: bool) Value {
    assert(value_module.is_object(state));
    const half = object.create_plain_object(rt);
    assert(value_module.is_object(half));
    define_path_function(rt, half, state, "resolve", resolve_body, 0, windows);
    define_path_function(rt, half, state, "normalize", normalize_body, 1, windows);
    define_path_function(rt, half, state, "isAbsolute", is_absolute_body, 1, windows);
    define_path_function(rt, half, state, "join", join_body, 0, windows);
    define_path_function(rt, half, state, "relative", relative_body, 2, windows);
    define_path_function(
        rt,
        half,
        state,
        "toNamespacedPath",
        to_namespaced_path_body,
        1,
        windows,
    );
    define_path_function(rt, half, state, "dirname", dirname_body, 1, windows);
    define_path_function(rt, half, state, "basename", basename_body, 2, windows);
    define_path_function(rt, half, state, "extname", extname_body, 1, windows);
    define_path_function(rt, half, state, "format", format_body, 1, windows);
    define_path_function(rt, half, state, "parse", parse_body, 1, windows);
    define_path_function(rt, half, state, "matchesGlob", matches_glob_body, 2, windows);
    var separator_text: []const u8 = "/";
    var delimiter_text: []const u8 = ":";
    if (windows) {
        separator_text = "\\";
        delimiter_text = ";";
    }
    const separator = node_shared.text_value(rt, separator_text);
    const delimiter = node_shared.text_value(rt, delimiter_text);
    node_modules.define_enumerable(rt, half, "sep", separator);
    node_modules.define_enumerable(rt, half, "delimiter", delimiter);
    node_modules.define_enumerable(rt, half, "win32", value_module.null_value);
    node_modules.define_enumerable(rt, half, "posix", value_module.null_value);
    return half;
}

//
// Defines one path function on a half object under `name`, writable, enumerable and
// configurable as a method of an object literal is, holding the shared state in its
// first slot and whether it is the win32 half's function in its second. A method is not
// constructible and has no prototype property, and neither does this function.
//
pub fn define_path_function(
    rt: *Runtime,
    half: Value,
    state: Value,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    windows: bool,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(half));
    assert(value_module.is_object(state));
    // The executable keeps the function's code only when something names it, and defining it
    // names nothing, so its name is a label (docs/tree-shaking.md).
    const label = runtime_state.label(name);
    const code = define.kept_code(name, body, @src());
    const made = function.create_native_function(rt, code, define.key_of(rt, label), length, .{});
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = value_module.from_boolean(windows);
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    node_modules.define_enumerable(rt, half, label, made);
}

//
// Returns whether the called function is the win32 half's, from its second slot.
//
pub fn is_windows_call(call: *const NativeCall) bool {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_boolean(held));
    return held == value_module.true_value;
}

//
// Returns the half object for `windows` from the shared state, the object a function
// reads its sibling functions from at call time.
//
pub fn half_of(rt: *Runtime, state: Value, windows: bool) Thrown!Value {
    assert(value_module.is_object(state));
    var name: []const u8 = "posix";
    if (windows) {
        name = "win32";
    }
    const half = try node_shared.state_get(rt, state, name);
    assert(value_module.is_object(half));
    return half;
}

//
// Calls property `name` of the half object for `windows` with the half as `this` and
// `arguments`, as the JavaScript called win32.normalize or posix.resolve, reading the
// property at call time so a program that replaced it changes the caller. Returns what
// the call returns.
//
pub fn call_half_method(
    rt: *Runtime,
    state: Value,
    windows: bool,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    // Keeps the code of the path function `body` directly and reads it by a label, so its name
    // keeps no other built-in's method of that name, such as String.prototype.normalize
    // (docs/tree-shaking.md).
    std.mem.doNotOptimizeAway(define.native_code(body));
    const half = try half_of(rt, state, windows);
    const method = try node_shared.property(rt, half, runtime_state.label(name));
    assert(method != value_module.empty_value);
    return function.call(rt, method, half, arguments);
}

//
// Returns the absolute path of the current directory as a string, from the platform
// layer. When the system cannot give it, such as when the directory was removed, it
// throws node's error for that.
//
pub fn current_directory_value(rt: *Runtime) Thrown!Value {
    var buffer: [4096]u8 = undefined;
    const path = platform_module.current_directory(&rt.platform, &buffer) orelse {
        return errors.throw_error(
            rt,
            .@"error",
            "ENOENT: no such file or directory, uv_cwd",
        );
    };
    assert(path.len > 0);
    assert(path.len <= buffer.len);
    const made = string.string_from_wtf8(rt, path);
    assert(value_module.is_string(made));
    return made;
}

//
// The current directory of drive `device`, such as C:, from the environment variable `=C:`, or
// null for no device and where the variable is not set or empty.
//
fn drive_directory_value(rt: *Runtime, device: []const u16) Thrown!?Value {
    if (device.len != 2) {
        return null;
    }
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, 128 * 1024) catch return errors.throw_range_error(rt, "Out of memory.");
    defer gpa.free(buffer);
    const name = [_]u8{ '=', @intCast(device[0]), ':' };
    const path = platform_module.environment_variable(&rt.platform, &name, buffer) orelse return null;
    if (path.len == 0) {
        return null;
    }
    return string.string_from_wtf8(rt, path);
}

//
// Returns the current directory as posix.resolve reads it: on Windows the backslash
// separators become forward slashes and any drive indicator is cut off at the first
// forward slash, and everywhere else the current directory as it is.
//
pub fn posix_current_directory(rt: *Runtime) Thrown!Value {
    const cwd = try current_directory_value(rt);
    assert(value_module.is_string(cwd));
    if (!is_windows_platform(rt)) {
        return cwd;
    }
    const units = try units_of_value(rt, cwd);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);
    for (units) |*unit| {
        if (unit.* == '\\') {
            unit.* = '/';
        }
    }
    const slash = index_of_unit(units, '/', 0);
    var start: usize = 0;
    if (slash >= 0) {
        start = @intCast(slash);
    } else {
        start = units.len - 1;
    }
    assert(start < units.len);
    return value_of_units(rt, units[start..]);
}

//
// Ends the program when an allocation fails, as the runtime does when it runs out of
// memory building a string.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Copies the code units of the string `text` into memory the caller owns and frees
// with the runtime's system allocator, so the units stay put while other code runs.
//
pub fn units_of_value(rt: *Runtime, text: Value) Thrown![]u16 {
    assert(value_module.is_string(text));
    const length: usize = string.length_of(text);
    const units = string.units_of(rt, text);
    assert(string.units_length(units) == length);
    const gpa = runtime_state.system_allocator(rt);
    const copied = gpa.alloc(u16, length) catch {
        out_of_memory(rt);
    };
    for (0..length) |position| {
        copied[position] = string.unit_at(units, position);
    }
    assert(copied.len == length);
    return copied;
}

//
// Returns the string of `units`, throwing the RangeError a string concatenation past
// the longest string throws when there are more units than a string holds.
//
pub fn value_of_units(rt: *Runtime, units: []const u16) Thrown!Value {
    if (units.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    const made = string.string_from_utf16(rt, units);
    assert(value_module.is_string(made));
    assert(string.length_of(made) == units.len);
    return made;
}

//
// Returns the string of the units in `list`, as value_of_units gives it.
//
pub fn value_of_list(rt: *Runtime, list: *const UnitList) Thrown!Value {
    assert(list.items.len <= string.length_max + 1);
    return value_of_units(rt, list.items);
}

//
// Appends `unit` to `list`, throwing the RangeError a string concatenation past the
// longest string throws when the list grows past it. The list is owned by the caller.
//
pub fn append_unit(rt: *Runtime, list: *UnitList, unit: u16) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    list.append(gpa, unit) catch {
        out_of_memory(rt);
    };
    if (list.items.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    assert(list.items.len > 0);
    assert(list.items[list.items.len - 1] == unit);
}

//
// Appends `units` to `list`, throwing the RangeError a string concatenation past the
// longest string throws when the list grows past it. The list is owned by the caller.
//
pub fn append_units(rt: *Runtime, list: *UnitList, units: []const u16) Thrown!void {
    const before = list.items.len;
    const gpa = runtime_state.system_allocator(rt);
    list.appendSlice(gpa, units) catch {
        out_of_memory(rt);
    };
    if (list.items.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    assert(list.items.len == before + units.len);
}

//
// Appends the ASCII text `bytes` to `list` as units, for the separators and markers
// the path functions write. The list is owned by the caller.
//
pub fn append_ascii(rt: *Runtime, list: *UnitList, bytes: []const u8) Thrown!void {
    const before = list.items.len;
    for (bytes) |byte| {
        assert(byte < 0x80);
        try append_unit(rt, list, byte);
    }
    assert(list.items.len == before + bytes.len);
}

//
// Returns whether `left` and `right` hold the same units, as two strings compare with
// === in the JavaScript.
//
pub fn units_equal(left: []const u16, right: []const u16) bool {
    if (left.len != right.len) {
        return false;
    }
    const equal = std.mem.eql(u16, left, right);
    if (equal) {
        assert(left.len == right.len);
    }
    return equal;
}

//
// Returns whether `units` holds the ASCII text `bytes`, unit for byte.
//
pub fn units_equal_ascii(units: []const u16, bytes: []const u8) bool {
    if (units.len != bytes.len) {
        return false;
    }
    for (units, bytes) |unit, byte| {
        assert(byte < 0x80);
        if (unit != byte) {
            return false;
        }
    }
    assert(units.len == bytes.len);
    return true;
}

//
// Returns the index of the first `unit` in `units` at or after `start`, or -1 when
// there is none, as indexOf gives it for a one-character string.
//
pub fn index_of_unit(units: []const u16, unit: u16, start: usize) i64 {
    assert(start <= units.len);
    var position = start;
    while (position < units.len) : (position += 1) {
        if (units[position] == unit) {
            assert(position >= start);
            return @intCast(position);
        }
    }
    return -1;
}

//
// Returns the index of the last `unit` in `units`, or -1 when there is none, as
// lastIndexOf gives it for a one-character string.
//
pub fn last_index_of_unit(units: []const u16, unit: u16) i64 {
    var position = units.len;
    while (position > 0) {
        position -= 1;
        if (units[position] == unit) {
            assert(position < units.len);
            return @intCast(position);
        }
    }
    return -1;
}

//
// Returns whether `units` holds `unit` anywhere, as includes gives it for a
// one-character string.
//
pub fn units_include(units: []const u16, unit: u16) bool {
    const found = index_of_unit(units, unit, 0) >= 0;
    if (found) {
        assert(units.len > 0);
    }
    return found;
}

//
// Returns the units of `units` converted to lower case as String.prototype.toLowerCase
// converts them, in memory the caller owns and frees with the runtime's system
// allocator. The conversion is the full Unicode one, so the result can be longer than
// the input, as win32.relative allows for.
//
pub fn lower_units(rt: *Runtime, units: []const u16) Thrown![]u16 {
    const text = try value_of_units(rt, units);
    const lowered = string_methods.map_case(rt, text, false);
    assert(value_module.is_string(lowered));
    return units_of_value(rt, lowered);
}

//
// Returns the units of `units` converted to upper case as String.prototype.toUpperCase
// converts them, in memory the caller owns and frees with the runtime's system
// allocator.
//
pub fn upper_units(rt: *Runtime, units: []const u16) Thrown![]u16 {
    const text = try value_of_units(rt, units);
    const raised = string_methods.map_case(rt, text, true);
    assert(value_module.is_string(raised));
    return units_of_value(rt, raised);
}

//
// Returns whether `code` is a path separator on Windows, a forward slash or a
// backslash, as node's isPathSeparator checks it.
//
pub fn is_path_separator(code: u16) bool {
    const separator = code == '/' or code == '\\';
    if (separator) {
        assert(code == '/' or code == '\\');
    }
    return separator;
}

//
// Returns whether `code` is a path separator on POSIX, a forward slash, as node's
// isPosixPathSeparator checks it.
//
pub fn is_posix_path_separator(code: u16) bool {
    const separator = code == '/';
    if (separator) {
        assert(code != '\\');
    }
    return separator;
}

//
// Returns whether `code` is a separator for the half `windows` names: both slashes for
// win32 and the forward slash for posix.
//
pub fn is_separator_for(windows: bool, code: u16) bool {
    if (windows) {
        return is_path_separator(code);
    }
    const separator = is_posix_path_separator(code);
    if (code == '\\') {
        assert(!separator);
    }
    return separator;
}

//
// Returns whether `code` is a Windows drive letter, A to Z or a to z, as node's
// isWindowsDeviceRoot checks it.
//
pub fn is_windows_device_root(code: u16) bool {
    if (code >= 'A' and code <= 'Z') {
        return true;
    }
    if (code >= 'a' and code <= 'z') {
        return true;
    }
    assert(code < 'A' or code > 'Z');
    assert(code < 'a' or code > 'z');
    return false;
}

//
// The Windows reserved device names with only ASCII letters and digits, which a path
// part before a colon is compared against in upper case. The names ending in a
// superscript digit are checked in is_reserved_name_units, since they are not ASCII.
//
pub const windows_reserved_names = [_][]const u8{
    "CON",  "PRN",  "AUX",  "NUL",
    "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
    "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
};

//
// Returns whether the upper-case units `upper` are a Windows reserved device name, the
// ASCII names in windows_reserved_names and COM and LPT ending in a superscript one,
// two or three, as node's list holds them.
//
pub fn is_reserved_name_units(upper: []const u16) bool {
    for (windows_reserved_names) |name| {
        if (units_equal_ascii(upper, name)) {
            assert(upper.len == name.len);
            return true;
        }
    }
    if (upper.len == 4) {
        const prefix = upper[0..3];
        const superscript = upper[3];
        var digit = superscript == 0xB9;
        if (superscript == 0xB2) {
            digit = true;
        }
        if (superscript == 0xB3) {
            digit = true;
        }
        if (digit) {
            if (units_equal_ascii(prefix, "COM")) {
                return true;
            }
            if (units_equal_ascii(prefix, "LPT")) {
                return true;
            }
        }
    }
    return false;
}

//
// Returns whether the part of `path` before the colon at `colon_index`, converted to
// upper case, is a Windows reserved device name, as node's isWindowsReservedName
// checks it. A colon index of -1 takes the path without its last unit, as slice(0, -1)
// does in the JavaScript, which is how a name such as CONx is caught.
//
pub fn is_windows_reserved_name(
    rt: *Runtime,
    path: []const u16,
    colon_index: i64,
) Thrown!bool {
    assert(colon_index >= -1);
    assert(colon_index <= @as(i64, @intCast(path.len)));
    var end: usize = 0;
    if (colon_index >= 0) {
        end = @intCast(colon_index);
    } else {
        if (path.len > 0) {
            end = path.len - 1;
        }
    }
    assert(end <= path.len);
    const upper = try upper_units(rt, path[0..end]);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(upper);
    return is_reserved_name_units(upper);
}

//
// Returns the text of `value` as a template substitution converts it, so a symbol
// throws and an object's conversion runs, and returns the string.
//
pub fn template_text(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    return text;
}

//
// Returns what String(value) gives, reading the global String at call time as the
// JavaScript identifier read did.
//
pub fn call_global_string(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const string_global = try node_shared.read_global(rt, "String");
    assert(string_global != value_module.empty_value);
    return function.call(rt, string_global, undefined_value, &.{value});
}

//
// Assigns `value` to property `name` of `target` as an assignment in strict code does,
// throwing a TypeError when the assignment fails, for a target of any type: the error
// the JavaScript assigned code to could be a primitive when the global TypeError was
// replaced, and the assignment throws then as it did there.
//
pub fn assign_named(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    assert(value != value_module.empty_value);
    const key = define.key_of(rt, name);
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, key, value);
        return;
    }
    const wrapper = conversions.create_wrapper(rt, target);
    assert(value_module.is_object(wrapper));
    if (!try object.set(rt, wrapper, key, value, target)) {
        return errors.throw_read_only_assignment(rt, key, target);
    }
}

//
// Returns how the error messages describe the value they received, as the describe
// helper in the JavaScript module wrote it: null and undefined as their names, a
// function by its name, an object by its constructor's name or as [object Object], and
// every other value by its type and its text, a long string cut to 25 units with an
// ellipsis, a BigInt with an n after it and a symbol by its toString.
//
pub fn describe_value(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value_module.is_nullish(value)) {
        return call_global_string(rt, value);
    }
    if (object.is_callable(value)) {
        const name = try node_shared.property(rt, value, "name");
        const name_text = try template_text(rt, name);
        const prefix = node_shared.text_value(rt, "function ");
        return string.concat(rt, prefix, name_text);
    }
    if (value_module.is_object(value)) {
        const constructor = try node_shared.property(rt, value, "constructor");
        if (!value_module.is_nullish(constructor)) {
            const name = try node_shared.property(rt, constructor, "name");
            if (conversions.to_boolean(name)) {
                const name_text = try template_text(rt, name);
                const prefix = node_shared.text_value(rt, "an instance of ");
                return string.concat(rt, prefix, name_text);
            }
        }
        return node_shared.text_value(rt, "[object Object]");
    }
    var shown = try call_global_string(rt, value);
    if (value_module.is_string(value)) {
        shown = try describe_string_text(rt, shown);
    } else {
        if (value_module.is_bigint(value)) {
            const suffix = node_shared.text_value(rt, "n");
            shown = try operators.add(rt, shown, suffix);
        } else {
            if (value_module.is_symbol(value)) {
                shown = try node_shared.call_method(rt, value, "toString", &.{});
            }
        }
    }
    const shown_text = try template_text(rt, shown);
    var built: UnitList = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer built.deinit(gpa);
    try append_ascii(rt, &built, "type ");
    try append_ascii(rt, &built, type_name_of(value));
    try append_ascii(rt, &built, " (");
    const shown_units = try units_of_value(rt, shown_text);
    defer gpa.free(shown_units);
    try append_units(rt, &built, shown_units);
    try append_ascii(rt, &built, ")");
    return value_of_list(rt, &built);
}

//
// Returns the shown text for a string value in an error message: the text String(value)
// gave, cut to its first 25 units with an ellipsis when it is longer than 28 units,
// between single quotes. A shown value that is not a string, which only a replaced
// global String gives, is converted as the template in the JavaScript converted it.
//
pub fn describe_string_text(rt: *Runtime, shown: Value) Thrown!Value {
    assert(shown != value_module.empty_value);
    if (!value_module.is_string(shown)) {
        const converted = try template_text(rt, shown);
        const quote = node_shared.text_value(rt, "'");
        const opened = try string.concat(rt, quote, converted);
        return string.concat(rt, opened, quote);
    }
    var text = shown;
    if (string.length_of(text) > 28) {
        const head = string.substring(rt, text, 0, 25);
        const ellipsis = node_shared.text_value(rt, "...");
        text = try string.concat(rt, head, ellipsis);
    }
    assert(string.length_of(text) <= 28);
    const quote = node_shared.text_value(rt, "'");
    const opened = try string.concat(rt, quote, text);
    return string.concat(rt, opened, quote);
}

//
// Returns the typeof text of a value that is not null, undefined, a function or an
// object, for the error messages.
//
pub fn type_name_of(value: Value) []const u8 {
    assert(!value_module.is_nullish(value));
    assert(!value_module.is_object(value));
    if (value_module.is_string(value)) {
        return "string";
    }
    if (value_module.is_number(value)) {
        return "number";
    }
    if (value_module.is_boolean(value)) {
        return "boolean";
    }
    if (value_module.is_bigint(value)) {
        return "bigint";
    }
    assert(value_module.is_symbol(value));
    return "symbol";
}

//
// Throws the TypeError the JavaScript module built for an argument of the wrong type:
// the message naming the argument, the type it must be and the value received, made
// with the global TypeError read at call time, with code ERR_INVALID_ARG_TYPE assigned
// to it before it is thrown.
//
pub fn throw_invalid_argument(
    rt: *Runtime,
    name: []const u8,
    expected: []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    assert(expected.len > 0);
    const described = try describe_value(rt, value);
    const described_text = try template_text(rt, described);
    var built: UnitList = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer built.deinit(gpa);
    try append_ascii(rt, &built, "The \"");
    try append_ascii(rt, &built, name);
    try append_ascii(rt, &built, "\" argument must be of type ");
    try append_ascii(rt, &built, expected);
    try append_ascii(rt, &built, ". Received ");
    const described_units = try units_of_value(rt, described_text);
    defer gpa.free(described_units);
    try append_units(rt, &built, described_units);
    const message = try value_of_list(rt, &built);
    const type_error = try node_shared.read_global(rt, "TypeError");
    assert(type_error != value_module.empty_value);
    const made = try function.construct(rt, type_error, &.{message}, type_error);
    const code = node_shared.text_value(rt, "ERR_INVALID_ARG_TYPE");
    try assign_named(rt, made, "code", code);
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_INVALID_ARG_TYPE TypeError when `value` is not a string, naming the
// argument `name`, as validateString in the JavaScript module did.
//
pub fn validate_string(rt: *Runtime, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (value_module.is_string(value)) {
        assert(string.length_of(value) <= string.length_max);
        return;
    }
    return throw_invalid_argument(rt, name, "string", value);
}

//
// Throws the ERR_INVALID_ARG_TYPE TypeError when `value` is not an object of type
// object, a function included among the values refused, naming the argument `name`,
// as validateObject in the JavaScript module did.
//
pub fn validate_object(rt: *Runtime, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (node_shared.has_object_type(value)) {
        assert(value_module.is_object(value));
        return;
    }
    return throw_invalid_argument(rt, name, "object", value);
}

//
// Returns the argument name paths[index] that resolve validates its arguments under,
// in a buffer the caller owns, as the template in the JavaScript wrote it.
//
pub fn paths_argument_name(
    rt: *Runtime,
    index: usize,
    buffer: *[32]u8,
) []const u8 {
    assert(index <= 999999);
    const written = std.fmt.bufPrint(buffer, "paths[{d}]", .{index}) catch {
        out_of_memory(rt);
    };
    assert(written.len > 7);
    assert(std.mem.startsWith(u8, written, "paths["));
    return written;
}

//
// Resolves . and .. elements in a path with directory names, as node's normalizeString
// does: segments are kept in order joined by `separator`, a . segment is dropped, a ..
// segment drops the segment before it or is kept when `allow_above_root` is set and
// there is no segment to drop. `windows` records whether a backslash separates segments
// too. Returns the resolved units in memory the caller owns and frees with the
// runtime's system allocator.
//
pub fn normalize_string(
    rt: *Runtime,
    path: []const u16,
    allow_above_root: bool,
    separator: u16,
    windows: bool,
) Thrown![]u16 {
    assert(separator == '/' or separator == '\\');
    assert(is_separator_for(windows, separator));
    const gpa = runtime_state.system_allocator(rt);
    var resolved: UnitList = .empty;
    errdefer resolved.deinit(gpa);
    var last_segment_length: i64 = 0;
    var last_slash: i64 = -1;
    var dots: i64 = 0;
    var code: u16 = 0;
    const length: i64 = @intCast(path.len);
    var index: i64 = 0;
    while (index <= length) : (index += 1) {
        if (index < length) {
            code = path[@intCast(index)];
        } else {
            if (is_separator_for(windows, code)) {
                break;
            }
            code = '/';
        }
        if (is_separator_for(windows, code)) {
            const segment = try normalize_segment(
                rt,
                path,
                &resolved,
                allow_above_root,
                separator,
                index,
                last_slash,
                dots,
                last_segment_length,
            );
            last_segment_length = segment.last_segment_length;
            last_slash = index;
            dots = 0;
        } else {
            if (code == '.' and dots != -1) {
                dots += 1;
            } else {
                dots = -1;
            }
        }
        assert(dots >= -1);
        assert(last_slash <= index);
    }
    const owned = resolved.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len <= path.len + 2);
    return owned;
}

//
// The state normalize_string carries from one segment to the next: the length of the
// last segment kept, which a .. segment needs to drop it.
//
pub const NormalizedSegment = struct {
    //
    // The length of the last segment in the resolved path, or 0 when there is none.
    //
    last_segment_length: i64,
};

//
// Handles one segment of normalize_string, the units between the separator at
// `last_slash` and the separator at `index`, with `dots` counting its leading dots:
// an empty or . segment is dropped, a .. segment drops the last kept segment or is
// kept itself when `allow_above_root` is set, and any other segment is appended to
// `resolved` after `separator`. Returns the length of the last segment kept now.
//
pub fn normalize_segment(
    rt: *Runtime,
    path: []const u16,
    resolved: *UnitList,
    allow_above_root: bool,
    separator: u16,
    index: i64,
    last_slash: i64,
    dots: i64,
    last_segment_length: i64,
) Thrown!NormalizedSegment {
    assert(index >= 0);
    assert(last_slash < index or last_slash == index - 1);
    assert(dots >= -1);
    var kept_length = last_segment_length;
    if (last_slash == index - 1 or dots == 1) {
        const segment: NormalizedSegment = .{
            .last_segment_length = kept_length,
        };
        return segment;
    }
    if (dots == 2) {
        const dropped = try normalize_dot_dot(
            rt,
            resolved,
            allow_above_root,
            separator,
            last_segment_length,
        );
        kept_length = dropped;
        const segment: NormalizedSegment = .{
            .last_segment_length = kept_length,
        };
        return segment;
    }
    const start: usize = @intCast(last_slash + 1);
    const end: usize = @intCast(index);
    assert(start <= end);
    assert(end <= path.len);
    if (resolved.items.len > 0) {
        try append_unit(rt, resolved, separator);
    }
    try append_units(rt, resolved, path[start..end]);
    kept_length = index - last_slash - 1;
    assert(kept_length >= 0);
    const segment: NormalizedSegment = .{
        .last_segment_length = kept_length,
    };
    return segment;
}

//
// Handles a .. segment of normalize_string: drops the last segment of `resolved` when
// there is one that is not itself .., and otherwise appends .. after `separator` when
// `allow_above_root` is set. Returns the length of the last segment kept now.
//
pub fn normalize_dot_dot(
    rt: *Runtime,
    resolved: *UnitList,
    allow_above_root: bool,
    separator: u16,
    last_segment_length: i64,
) Thrown!i64 {
    assert(last_segment_length >= 0);
    assert(separator == '/' or separator == '\\');
    const length: i64 = @intCast(resolved.items.len);
    var last_is_dot_dot = true;
    if (length < 2) {
        last_is_dot_dot = false;
    }
    if (last_segment_length != 2) {
        last_is_dot_dot = false;
    }
    if (length >= 2) {
        if (resolved.items[resolved.items.len - 1] != '.') {
            last_is_dot_dot = false;
        }
        if (resolved.items[resolved.items.len - 2] != '.') {
            last_is_dot_dot = false;
        }
    }
    if (!last_is_dot_dot) {
        if (length > 2) {
            const last_slash_index = length - last_segment_length - 1;
            if (last_slash_index == -1) {
                resolved.clearRetainingCapacity();
                assert(resolved.items.len == 0);
                return 0;
            }
            resolved.shrinkRetainingCapacity(@intCast(last_slash_index));
            const found = last_index_of_unit(resolved.items, separator);
            const kept: i64 = @as(i64, @intCast(resolved.items.len)) - 1 - found;
            assert(kept >= 0);
            return kept;
        }
        if (length != 0) {
            resolved.clearRetainingCapacity();
            assert(resolved.items.len == 0);
            return 0;
        }
    }
    if (allow_above_root) {
        if (resolved.items.len > 0) {
            try append_unit(rt, resolved, separator);
        }
        try append_ascii(rt, resolved, "..");
        assert(resolved.items.len >= 2);
        return 2;
    }
    assert(last_segment_length >= 0);
    return last_segment_length;
}

//
// Returns the extension text format appends for the ext property `ext`: the empty
// string when ext is falsy, ext as it is when its first element is a dot, and a dot
// then ext otherwise, converting ext as the template in the JavaScript converted it.
//
pub fn format_ext(rt: *Runtime, ext: Value) Thrown!Value {
    assert(ext != value_module.empty_value);
    if (!conversions.to_boolean(ext)) {
        return node_shared.text_value(rt, "");
    }
    const first = try conversions.get_value_property(rt, ext, object.index_key(0));
    const dot = node_shared.text_value(rt, ".");
    var prefix = dot;
    if (operators.strictly_equal(rt, first, dot)) {
        prefix = node_shared.text_value(rt, "");
    }
    const ext_text = try template_text(rt, ext);
    assert(value_module.is_string(ext_text));
    return string.concat(rt, prefix, ext_text);
}

//
// Returns the path format builds from the path object `path_object` with `separator`
// between the directory and the base: dir or root for the directory, base or name and
// ext for the base, joined with the separator unless the directory is the root. The
// properties are read in the order the JavaScript read them, and a base with no
// directory is returned as it is, whatever type it holds.
//
pub fn format_path_object(
    rt: *Runtime,
    separator: []const u8,
    path_object: Value,
) Thrown!Value {
    assert(separator.len == 1);
    assert(path_object != value_module.empty_value);
    try validate_object(rt, path_object, "pathObject");
    var dir = try node_shared.property(rt, path_object, "dir");
    if (!conversions.to_boolean(dir)) {
        dir = try node_shared.property(rt, path_object, "root");
    }
    var base = try node_shared.property(rt, path_object, "base");
    if (!conversions.to_boolean(base)) {
        base = try format_name_and_ext(rt, path_object);
    }
    if (!conversions.to_boolean(dir)) {
        assert(base != value_module.empty_value);
        return base;
    }
    const root = try node_shared.property(rt, path_object, "root");
    const dir_text = try template_text(rt, dir);
    if (operators.strictly_equal(rt, dir, root)) {
        const base_text = try template_text(rt, base);
        return string.concat(rt, dir_text, base_text);
    }
    const separator_text = node_shared.text_value(rt, separator);
    const opened = try string.concat(rt, dir_text, separator_text);
    const base_text = try template_text(rt, base);
    assert(value_module.is_string(opened));
    return string.concat(rt, opened, base_text);
}

//
// Returns the base format builds when the path object has no base: its name or the
// empty string, then its ext through format_ext, read and converted in the order the
// template in the JavaScript read and converted them.
//
pub fn format_name_and_ext(rt: *Runtime, path_object: Value) Thrown!Value {
    assert(value_module.is_object(path_object));
    var name = try node_shared.property(rt, path_object, "name");
    if (!conversions.to_boolean(name)) {
        name = node_shared.text_value(rt, "");
    }
    const name_text = try template_text(rt, name);
    const ext = try node_shared.property(rt, path_object, "ext");
    const ext_text = try format_ext(rt, ext);
    assert(value_module.is_string(name_text));
    assert(value_module.is_string(ext_text));
    return string.concat(rt, name_text, ext_text);
}

//
// Formats a path object into its path string, with the separator of the half the
// function belongs to.
//
pub fn format_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    var separator: []const u8 = "/";
    if (windows) {
        separator = "\\";
    }
    assert(separator.len == 1);
    return format_path_object(rt, separator, argument(call, 0));
}

//
// Appends the separator class of a glob pattern to `source`: the units a regular
// expression character class holds for the separators of the half `windows` names,
// both slashes with the backslash escaped for win32 and the forward slash for posix.
// The list is owned by the caller.
//
pub fn append_glob_separators(rt: *Runtime, source: *UnitList, windows: bool) Thrown!void {
    const before = source.items.len;
    if (windows) {
        try append_ascii(rt, source, "\\\\/");
    } else {
        try append_ascii(rt, source, "/");
    }
    assert(source.items.len > before);
}

//
// Appends a negated separator class and `suffix` to a glob regular expression source,
// as [^/]* for a star within one segment. The list is owned by the caller.
//
pub fn append_glob_segment_class(
    rt: *Runtime,
    source: *UnitList,
    windows: bool,
    suffix: []const u8,
) Thrown!void {
    assert(suffix.len <= 1);
    const before = source.items.len;
    try append_ascii(rt, source, "[^");
    try append_glob_separators(rt, source, windows);
    try append_ascii(rt, source, "]");
    try append_ascii(rt, source, suffix);
    assert(source.items.len > before);
}

//
// Returns the inner source of the regular expression a glob pattern becomes, without
// the anchors glob_to_regexp adds: a star matches within one path segment, two stars
// match any number of segments, a question mark matches one character that is not a
// separator, a bracketed set matches one character of the set with a leading
// exclamation mark negating it, and a braced list matches any of its comma-separated
// parts, each part converted through glob_to_regexp as the JavaScript converted it, so
// a part the regular expression constructor refuses throws there. A bracket or brace
// with no closing partner matches itself. Returns the units in memory the caller owns
// and frees with the runtime's system allocator.
//
pub fn glob_regexp_source(
    rt: *Runtime,
    pattern: []const u16,
    windows: bool,
) Thrown![]u16 {
    const gpa = runtime_state.system_allocator(rt);
    var source: UnitList = .empty;
    errdefer source.deinit(gpa);
    var index: usize = 0;
    while (index < pattern.len) {
        const character = pattern[index];
        var advance = true;
        if (character == '*') {
            advance = try append_glob_star(rt, &source, pattern, windows, &index);
        } else {
            if (character == '?') {
                try append_glob_segment_class(rt, &source, windows, "");
            } else {
                advance = try append_glob_other(
                    rt,
                    &source,
                    pattern,
                    windows,
                    character,
                    &index,
                );
            }
        }
        if (advance) {
            index += 1;
        }
        assert(index <= pattern.len);
    }
    const owned = source.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len >= pattern.len or pattern.len == 0);
    return owned;
}

//
// Appends what a star at `index` in a glob pattern becomes to `source` and moves
// `index` past what it consumed, returning whether the caller still advances by one:
// two stars followed by a separator match any number of whole segments, two stars
// alone match anything, and one star matches within one segment. The list is owned by
// the caller.
//
pub fn append_glob_star(
    rt: *Runtime,
    source: *UnitList,
    pattern: []const u16,
    windows: bool,
    index: *usize,
) Thrown!bool {
    assert(index.* < pattern.len);
    assert(pattern[index.*] == '*');
    var second_star = false;
    if (index.* + 1 < pattern.len) {
        if (pattern[index.* + 1] == '*') {
            second_star = true;
        }
    }
    if (!second_star) {
        try append_glob_segment_class(rt, source, windows, "*");
        return true;
    }
    index.* += 2;
    var separator_follows = false;
    if (index.* < pattern.len) {
        if (pattern[index.*] == '/') {
            separator_follows = true;
        }
        if (windows and pattern[index.*] == '\\') {
            separator_follows = true;
        }
    }
    if (!separator_follows) {
        try append_ascii(rt, source, ".*");
        assert(index.* <= pattern.len);
        return false;
    }
    index.* += 1;
    try append_ascii(rt, source, "(?:[^");
    try append_glob_separators(rt, source, windows);
    try append_ascii(rt, source, "]*(?:[");
    try append_glob_separators(rt, source, windows);
    try append_ascii(rt, source, "]|$))*");
    assert(index.* <= pattern.len);
    return false;
}

//
// Appends what a glob pattern character that is not a star or a question mark becomes
// to `source`, moving `index` to the closing bracket or brace of a set or a list when
// there is one, and returns whether the caller still advances by one, which it always
// does for these characters. The list is owned by the caller.
//
pub fn append_glob_other(
    rt: *Runtime,
    source: *UnitList,
    pattern: []const u16,
    windows: bool,
    character: u16,
    index: *usize,
) Thrown!bool {
    assert(index.* < pattern.len);
    assert(pattern[index.*] == character);
    if (character == '[') {
        try append_glob_set(rt, source, pattern, index);
        return true;
    }
    if (character == '{') {
        try append_glob_alternatives(rt, source, pattern, windows, index);
        return true;
    }
    var separator = false;
    if (windows) {
        if (character == '/' or character == '\\') {
            separator = true;
        }
    }
    if (separator) {
        try append_ascii(rt, source, "[");
        try append_glob_separators(rt, source, windows);
        try append_ascii(rt, source, "]");
        return true;
    }
    if (is_glob_escaped(character)) {
        try append_unit(rt, source, '\\');
    }
    try append_unit(rt, source, character);
    assert(source.items.len > 0);
    return true;
}

//
// Returns whether a glob pattern character is escaped in the regular expression
// source, the characters with a meaning there that the JavaScript escaped.
//
pub fn is_glob_escaped(character: u16) bool {
    const escaped = ".+^$()|\\/";
    for (escaped) |byte| {
        if (character == byte) {
            assert(character < 0x80);
            return true;
        }
    }
    return false;
}

//
// Appends what a bracketed set at `index` in a glob pattern becomes to `source`: the
// set as a character class with a leading exclamation mark turned into the negation
// caret and each backslash doubled, or an escaped bracket when no closing bracket
// follows. Moves `index` to the closing bracket when there is one. The list is owned
// by the caller.
//
pub fn append_glob_set(
    rt: *Runtime,
    source: *UnitList,
    pattern: []const u16,
    index: *usize,
) Thrown!void {
    assert(index.* < pattern.len);
    assert(pattern[index.*] == '[');
    const end = index_of_unit(pattern, ']', index.* + 1);
    if (end == -1) {
        try append_ascii(rt, source, "\\[");
        assert(source.items.len >= 2);
        return;
    }
    const end_index: usize = @intCast(end);
    var set_start = index.* + 1;
    try append_unit(rt, source, '[');
    if (set_start < end_index) {
        if (pattern[set_start] == '!') {
            try append_unit(rt, source, '^');
            set_start += 1;
        }
    }
    var position = set_start;
    while (position < end_index) : (position += 1) {
        if (pattern[position] == '\\') {
            try append_unit(rt, source, '\\');
        }
        try append_unit(rt, source, pattern[position]);
    }
    try append_unit(rt, source, ']');
    index.* = end_index;
    assert(index.* < pattern.len);
}

//
// Appends what a braced list at `index` in a glob pattern becomes to `source`: a
// non-capturing group of its comma-separated parts joined by bars, each part the inner
// source of the regular expression glob_to_regexp makes for it, or an escaped brace
// when no closing brace follows. Moves `index` to the closing brace when there is
// one. The list is owned by the caller.
//
pub fn append_glob_alternatives(
    rt: *Runtime,
    source: *UnitList,
    pattern: []const u16,
    windows: bool,
    index: *usize,
) Thrown!void {
    assert(index.* < pattern.len);
    assert(pattern[index.*] == '{');
    const end = index_of_unit(pattern, '}', index.* + 1);
    if (end == -1) {
        try append_ascii(rt, source, "\\{");
        assert(source.items.len >= 2);
        return;
    }
    const end_index: usize = @intCast(end);
    try append_ascii(rt, source, "(?:");
    var part_start = index.* + 1;
    var first_part = true;
    var position = part_start;
    while (position <= end_index) : (position += 1) {
        var at_part_end = position == end_index;
        if (position < end_index) {
            if (pattern[position] == ',') {
                at_part_end = true;
            }
        }
        if (at_part_end) {
            if (!first_part) {
                try append_unit(rt, source, '|');
            }
            first_part = false;
            const part = pattern[part_start..position];
            try append_glob_part(rt, source, part, windows);
            part_start = position + 1;
        }
    }
    try append_unit(rt, source, ')');
    index.* = end_index;
    assert(index.* < pattern.len);
}

//
// Appends the inner source of the regular expression for one part of a braced glob
// list to `source`, by making the expression through glob_to_regexp and taking its
// source property without the anchors, as the JavaScript took it. The list is owned by
// the caller.
//
pub fn append_glob_part(
    rt: *Runtime,
    source: *UnitList,
    part: []const u16,
    windows: bool,
) Thrown!void {
    const made = try glob_to_regexp(rt, part, windows);
    assert(made != value_module.empty_value);
    const held_source = try node_shared.property(rt, made, "source");
    const start = value_module.from_number(1);
    const end = value_module.from_number(-1);
    const inner = try node_shared.call_method(rt, held_source, "slice", &.{ start, end });
    const inner_text = try template_text(rt, inner);
    const inner_units = try units_of_value(rt, inner_text);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(inner_units);
    try append_units(rt, source, inner_units);
    assert(source.items.len >= inner_units.len);
}

//
// Returns the regular expression a glob pattern becomes, anchored at both ends, made
// with the global RegExp read at call time as the JavaScript made it, so a pattern the
// constructor refuses throws its SyntaxError.
//
pub fn glob_to_regexp(rt: *Runtime, pattern: []const u16, windows: bool) Thrown!Value {
    const inner = try glob_regexp_source(rt, pattern, windows);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(inner);
    var source: UnitList = .empty;
    defer source.deinit(gpa);
    try append_unit(rt, &source, '^');
    try append_units(rt, &source, inner);
    try append_unit(rt, &source, '$');
    const source_value = try value_of_list(rt, &source);
    const regexp_global = try node_shared.read_global(rt, "RegExp");
    assert(regexp_global != value_module.empty_value);
    const made = try function.construct(rt, regexp_global, &.{source_value}, regexp_global);
    assert(made != value_module.empty_value);
    return made;
}

//
// Returns whether `path` matches the glob `pattern` for the half `windows` names, by
// the regular expression glob_to_regexp makes and its test method read at call time,
// as the JavaScript matched them. Both arguments are validated as strings first, path
// before pattern.
//
pub fn glob_matches(
    rt: *Runtime,
    path: Value,
    pattern: Value,
    windows: bool,
) Thrown!Value {
    try validate_string(rt, path, "path");
    try validate_string(rt, pattern, "pattern");
    assert(value_module.is_string(path));
    assert(value_module.is_string(pattern));
    const pattern_units = try units_of_value(rt, pattern);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(pattern_units);
    const made = try glob_to_regexp(rt, pattern_units, windows);
    const test_method = try node_shared.property(rt, made, "test");
    assert(test_method != value_module.empty_value);
    return function.call(rt, test_method, made, &.{path});
}

//
// Reports whether the path matches the glob pattern, with the
// separators of the half the function belongs to.
//
pub fn matches_glob_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    assert(call.arguments.len >= 0);
    return glob_matches(rt, argument(call, 0), argument(call, 1), windows);
}

//
// Returns whether two unit strings are equal converted to lower case, as the device
// comparisons in win32.resolve compare them.
//
pub fn lower_equal(rt: *Runtime, left: []const u16, right: []const u16) Thrown!bool {
    const gpa = runtime_state.system_allocator(rt);
    const left_lower = try lower_units(rt, left);
    defer gpa.free(left_lower);
    const right_lower = try lower_units(rt, right);
    defer gpa.free(right_lower);
    const equal = units_equal(left_lower, right_lower);
    if (equal) {
        assert(left_lower.len == right_lower.len);
    }
    return equal;
}

//
// What scanning a path for a UNC root found: whether the path starts with two
// separators, a server name, separators and a share name, and where the server and
// share names sit. The share can run to the end of the path.
//
pub const UncRoot = struct {
    //
    // Whether a UNC root matched.
    //
    matched: bool,

    //
    // The index just past the server name.
    //
    server_end: usize,

    //
    // The index where the share name starts.
    //
    share_start: usize,

    //
    // The index just past the share name.
    //
    share_end: usize,
};

//
// Scans `path` for a UNC root, two separators then a server name, separators and a
// share name, as the root matching in node's win32 functions scans it. The caller has
// checked that the path starts with two separators.
//
pub fn scan_unc_root(path: []const u16) UncRoot {
    assert(path.len >= 2);
    assert(is_path_separator(path[0]));
    assert(is_path_separator(path[1]));
    var result: UncRoot = .{
        .matched = false,
        .server_end = 2,
        .share_start = 2,
        .share_end = 2,
    };
    var position: usize = 2;
    var last: usize = 2;
    while (position < path.len and !is_path_separator(path[position])) {
        position += 1;
    }
    if (position < path.len and position != last) {
        result.server_end = position;
        last = position;
        while (position < path.len and is_path_separator(path[position])) {
            position += 1;
        }
        if (position < path.len and position != last) {
            result.share_start = position;
            last = position;
            while (position < path.len and !is_path_separator(path[position])) {
                position += 1;
            }
            if (position == path.len or position != last) {
                result.matched = true;
                result.share_end = position;
            }
        }
    }
    assert(result.share_end <= path.len);
    return result;
}

//
// What matching the root of a path in win32.resolve found: where the root ends, the
// device it named in memory the caller owns and frees with the runtime's system
// allocator, and whether the path is absolute.
//
pub const Win32Root = struct {
    //
    // The index where the root ends and the rest of the path starts.
    //
    root_end: usize,

    //
    // The device the root named, a drive or a UNC share, or no units for none.
    //
    device: []u16,

    //
    // Whether the path is absolute.
    //
    is_absolute: bool,
};

//
// Matches the root of `path` as win32.resolve matches it: a lone separator, a UNC root
// or a device root such as \\.\PHYSICALDRIVE0, or a drive letter and colon with a
// separator after them making the path absolute. Returns where the root ends, the
// device and whether the path is absolute.
//
pub fn match_win32_root(rt: *Runtime, path: []const u16) Thrown!Win32Root {
    assert(path.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var device: UnitList = .empty;
    errdefer device.deinit(gpa);
    var root_end: usize = 0;
    var is_absolute = false;
    const code = path[0];
    if (path.len == 1) {
        if (is_path_separator(code)) {
            root_end = 1;
            is_absolute = true;
        }
    } else {
        if (is_path_separator(code)) {
            is_absolute = true;
            if (is_path_separator(path[1])) {
                const unc = scan_unc_root(path);
                if (unc.matched) {
                    const first_part = path[2..unc.server_end];
                    if (!units_equal_ascii(first_part, ".") and
                        !units_equal_ascii(first_part, "?"))
                    {
                        try append_ascii(rt, &device, "\\\\");
                        try append_units(rt, &device, first_part);
                        try append_unit(rt, &device, '\\');
                        try append_units(rt, &device, path[unc.share_start..unc.share_end]);
                        root_end = unc.share_end;
                    } else {
                        try append_ascii(rt, &device, "\\\\");
                        try append_units(rt, &device, first_part);
                        root_end = 4;
                    }
                }
            } else {
                root_end = 1;
            }
        } else {
            if (is_windows_device_root(code) and path[1] == ':') {
                try append_units(rt, &device, path[0..2]);
                root_end = 2;
                if (path.len > 2 and is_path_separator(path[2])) {
                    is_absolute = true;
                    root_end = 3;
                }
            }
        }
    }
    assert(root_end <= path.len);
    const owned_device = device.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    const root: Win32Root = .{
        .root_end = root_end,
        .device = owned_device,
        .is_absolute = is_absolute,
    };
    return root;
}

//
// Returns the path win32.resolve gives for `arguments`, resolved from the last
// argument backwards until an absolute path with a device is found, with the current
// directory filling in what the arguments leave relative, as node's win32.resolve
// resolves them. Arguments past the one that completes the path are not validated, as
// they are not reached there.
//
pub fn resolve_win32(rt: *Runtime, arguments: []const Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var resolved_device: UnitList = .empty;
    defer resolved_device.deinit(gpa);
    var resolved_tail: UnitList = .empty;
    defer resolved_tail.deinit(gpa);
    var resolved_absolute = false;
    var index: i64 = @as(i64, @intCast(arguments.len)) - 1;
    while (index >= -1) {
        defer index -= 1;
        var path_list: UnitList = .empty;
        defer path_list.deinit(gpa);
        const outcome = try resolve_win32_step(
            rt,
            arguments,
            index,
            &resolved_device,
            &resolved_tail,
            &resolved_absolute,
            &path_list,
        );
        if (outcome == .returned) {
            const made = try value_of_list(rt, &path_list);
            assert(value_module.is_string(made));
            return made;
        }
        if (outcome == .finished) {
            break;
        }
        assert(outcome == .continued);
    }
    const normalized = try normalize_string(
        rt,
        resolved_tail.items,
        !resolved_absolute,
        '\\',
        true,
    );
    defer gpa.free(normalized);
    var built: UnitList = .empty;
    defer built.deinit(gpa);
    try append_units(rt, &built, resolved_device.items);
    if (resolved_absolute) {
        try append_unit(rt, &built, '\\');
    }
    try append_units(rt, &built, normalized);
    if (built.items.len == 0) {
        try append_unit(rt, &built, '.');
    }
    assert(built.items.len > 0);
    return value_of_list(rt, &built);
}

//
// What one step of win32.resolve did: the current directory is the answer and sits in
// the path list, the resolved path is complete, or resolving continues with the
// argument before this one.
//
pub const ResolveStep = enum {
    //
    // The current directory is the answer.
    //
    returned,

    //
    // The resolved path is complete.
    //
    finished,

    //
    // Resolving continues with the argument before this one.
    //
    continued,
};

//
// Runs one step of win32.resolve for the argument at `index`, or for the current
// directory when `index` is -1, updating the resolved device, tail and absoluteness
// and leaving the current directory in `path_list` when that is the answer. The lists
// are owned by the caller.
//
pub fn resolve_win32_step(
    rt: *Runtime,
    arguments: []const Value,
    index: i64,
    resolved_device: *UnitList,
    resolved_tail: *UnitList,
    resolved_absolute: *bool,
    path_list: *UnitList,
) Thrown!ResolveStep {
    assert(index >= -1);
    assert(index < @as(i64, @intCast(arguments.len)));
    const gpa = runtime_state.system_allocator(rt);
    if (index >= 0) {
        const given = arguments[@intCast(index)];
        var name_buffer: [32]u8 = undefined;
        const name = paths_argument_name(rt, @intCast(index), &name_buffer);
        try validate_string(rt, given, name);
        if (string.length_of(given) == 0) {
            return .continued;
        }
        const units = try units_of_value(rt, given);
        defer gpa.free(units);
        try append_units(rt, path_list, units);
    } else {
        const step = try resolve_win32_cwd(
            rt,
            arguments,
            resolved_device,
            path_list,
        );
        if (step == .returned) {
            return .returned;
        }
        assert(step == .continued);
    }
    assert(path_list.items.len > 0);
    const root = try match_win32_root(rt, path_list.items);
    defer gpa.free(root.device);
    if (root.device.len > 0) {
        if (resolved_device.items.len > 0) {
            const same_device = try lower_equal(rt, root.device, resolved_device.items);
            if (!same_device) {
                return .continued;
            }
        } else {
            try append_units(rt, resolved_device, root.device);
        }
    }
    if (resolved_absolute.*) {
        if (resolved_device.items.len > 0) {
            return .finished;
        }
        return .continued;
    }
    var tail: UnitList = .empty;
    defer tail.deinit(gpa);
    try append_units(rt, &tail, path_list.items[root.root_end..]);
    try append_unit(rt, &tail, '\\');
    try append_units(rt, &tail, resolved_tail.items);
    resolved_tail.clearRetainingCapacity();
    try append_units(rt, resolved_tail, tail.items);
    resolved_absolute.* = root.is_absolute;
    if (root.is_absolute and resolved_device.items.len > 0) {
        return .finished;
    }
    return .continued;
}

//
// Fills `path_list` with the current directory for the last step of win32.resolve,
// returning .returned when the current directory is the answer itself, which it is
// with no arguments or one empty or dot argument on a platform whose current
// directory starts with a separator, with forward slashes turned to backslashes off
// Windows. When a device is already resolved, the list gets the current directory of that
// drive, which Windows keeps in an environment variable such as `=C:`, or the process's where
// there is none, and the device root when that is not on the device. The lists are owned by
// the caller.
//
pub fn resolve_win32_cwd(
    rt: *Runtime,
    arguments: []const Value,
    resolved_device: *UnitList,
    path_list: *UnitList,
) Thrown!ResolveStep {
    assert(path_list.items.len == 0);
    const gpa = runtime_state.system_allocator(rt);
    const cwd = try drive_directory_value(rt, resolved_device.items) orelse try current_directory_value(rt);
    assert(value_module.is_string(cwd));
    const units = try units_of_value(rt, cwd);
    defer gpa.free(units);
    try append_units(rt, path_list, units);
    if (resolved_device.items.len == 0) {
        if (resolve_win32_fast_path(rt, arguments, path_list.items)) {
            if (!is_windows_platform(rt)) {
                for (path_list.items) |*unit| {
                    if (unit.* == '/') {
                        unit.* = '\\';
                    }
                }
            }
            assert(path_list.items.len > 0);
            return .returned;
        }
        return .continued;
    }
    var on_device = true;
    const head = path_list.items[0..@min(path_list.items.len, 2)];
    if (!try lower_equal(rt, head, resolved_device.items)) {
        if (path_list.items.len > 2 and path_list.items[2] == '\\') {
            on_device = false;
        }
    }
    if (!on_device) {
        path_list.clearRetainingCapacity();
        try append_units(rt, path_list, resolved_device.items);
        try append_unit(rt, path_list, '\\');
    }
    assert(path_list.items.len > 0);
    return .continued;
}

//
// Returns whether win32.resolve gives the current directory itself: no arguments, or
// one argument that is the empty string or a dot with the current directory starting
// with a separator.
//
pub fn resolve_win32_fast_path(rt: *Runtime, arguments: []const Value, cwd: []const u16) bool {
    assert(cwd.len > 0);
    assert(arguments.len <= 999999);
    if (arguments.len == 0) {
        return true;
    }
    if (arguments.len != 1) {
        return false;
    }
    const given = arguments[0];
    if (!value_module.is_string(given)) {
        return false;
    }
    var empty_or_dot = string.length_of(given) == 0;
    if (string.equals_latin1(rt, given, ".")) {
        empty_or_dot = true;
    }
    if (!empty_or_dot) {
        return false;
    }
    return is_path_separator(cwd[0]);
}

//
// Returns the path posix.resolve gives for `arguments`, resolved from the last
// argument backwards until an absolute path is found, with the current directory
// filling in what the arguments leave relative, as node's posix.resolve resolves
// them. Arguments past the one that completes the path are not validated, as they are
// not reached there.
//
pub fn resolve_posix(rt: *Runtime, arguments: []const Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    if (resolve_posix_cwd_first(rt, arguments)) {
        const cwd = try posix_current_directory(rt);
        const units = try units_of_value(rt, cwd);
        defer gpa.free(units);
        if (units.len > 0 and units[0] == '/') {
            assert(value_module.is_string(cwd));
            return cwd;
        }
    }
    var resolved_path: UnitList = .empty;
    defer resolved_path.deinit(gpa);
    var resolved_absolute = false;
    var index: i64 = @as(i64, @intCast(arguments.len)) - 1;
    while (index >= 0 and !resolved_absolute) {
        defer index -= 1;
        const given = arguments[@intCast(index)];
        var name_buffer: [32]u8 = undefined;
        const name = paths_argument_name(rt, @intCast(index), &name_buffer);
        try validate_string(rt, given, name);
        if (string.length_of(given) == 0) {
            continue;
        }
        const units = try units_of_value(rt, given);
        defer gpa.free(units);
        var joined: UnitList = .empty;
        defer joined.deinit(gpa);
        try append_units(rt, &joined, units);
        try append_unit(rt, &joined, '/');
        try append_units(rt, &joined, resolved_path.items);
        resolved_path.clearRetainingCapacity();
        try append_units(rt, &resolved_path, joined.items);
        resolved_absolute = units[0] == '/';
    }
    if (!resolved_absolute) {
        const cwd = try posix_current_directory(rt);
        const units = try units_of_value(rt, cwd);
        defer gpa.free(units);
        var joined: UnitList = .empty;
        defer joined.deinit(gpa);
        try append_units(rt, &joined, units);
        try append_unit(rt, &joined, '/');
        try append_units(rt, &joined, resolved_path.items);
        resolved_path.clearRetainingCapacity();
        try append_units(rt, &resolved_path, joined.items);
        resolved_absolute = units.len > 0 and units[0] == '/';
    }
    const normalized = try normalize_string(
        rt,
        resolved_path.items,
        !resolved_absolute,
        '/',
        false,
    );
    defer gpa.free(normalized);
    if (resolved_absolute) {
        var built: UnitList = .empty;
        defer built.deinit(gpa);
        try append_unit(rt, &built, '/');
        try append_units(rt, &built, normalized);
        assert(built.items.len > 0);
        return value_of_list(rt, &built);
    }
    if (normalized.len > 0) {
        return value_of_units(rt, normalized);
    }
    return node_shared.text_value(rt, ".");
}

//
// Returns whether posix.resolve reads the current directory before its arguments: no
// arguments, or one argument that is the empty string or a dot. An argument of
// another type is not compared beyond that, so it is validated in the loop after.
//
pub fn resolve_posix_cwd_first(rt: *Runtime, arguments: []const Value) bool {
    assert(arguments.len <= 999999);
    if (arguments.len == 0) {
        return true;
    }
    if (arguments.len != 1) {
        return false;
    }
    const given = arguments[0];
    if (!value_module.is_string(given)) {
        return false;
    }
    if (string.length_of(given) == 0) {
        return true;
    }
    return string.equals_latin1(rt, given, ".");
}

//
// Resolves the arguments into an absolute path, with the separators and root rules
// of the half the function belongs to.
//
pub fn resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    assert(call.arguments.len <= 999999);
    if (windows) {
        return resolve_win32(rt, call.arguments);
    }
    return resolve_posix(rt, call.arguments);
}

//
// Returns the normalized form of `path` as win32.normalize gives it: the root, UNC
// share, drive or reserved device name it starts with kept, the rest resolved by
// normalize_string, a trailing separator kept, and a leading dot and backslash added
// where the result could be read as a device path. Returns the units in memory the
// caller owns and frees with the runtime's system allocator.
//
pub fn normalize_win32(rt: *Runtime, path: []const u16) Thrown![]u16 {
    const gpa = runtime_state.system_allocator(rt);
    if (path.len == 0) {
        return copy_ascii_units(rt, ".");
    }
    if (path.len == 1) {
        if (is_posix_path_separator(path[0])) {
            return copy_ascii_units(rt, "\\");
        }
        return copy_units(rt, path);
    }
    var root_end: usize = 0;
    var device: UnitList = .empty;
    defer device.deinit(gpa);
    var has_device = false;
    var is_absolute = false;
    const code = path[0];
    if (is_path_separator(code)) {
        is_absolute = true;
        if (is_path_separator(path[1])) {
            const unc = scan_unc_root(path);
            if (unc.matched) {
                const step = try normalize_win32_unc(
                    rt,
                    path,
                    unc,
                    &device,
                    &root_end,
                );
                if (step) |finished| {
                    assert(finished.len > 0);
                    return finished;
                }
                has_device = true;
            }
        } else {
            root_end = 1;
        }
    } else {
        const colon_index = index_of_unit(path, ':', 0);
        if (colon_index > 0) {
            if (is_windows_device_root(code) and colon_index == 1) {
                try append_units(rt, &device, path[0..2]);
                has_device = true;
                root_end = 2;
                if (path.len > 2 and is_path_separator(path[2])) {
                    is_absolute = true;
                    root_end = 3;
                }
            } else {
                if (try is_windows_reserved_name(rt, path, colon_index)) {
                    const end: usize = @intCast(colon_index + 1);
                    try append_units(rt, &device, path[0..end]);
                    has_device = true;
                    root_end = end;
                }
            }
        }
    }
    assert(root_end <= path.len);
    return normalize_win32_tail(
        rt,
        path,
        root_end,
        device.items,
        has_device,
        is_absolute,
    );
}

//
// Handles the UNC root win32.normalize matched, filling `device` and `root_end`: a
// device root such as \\?\COM1: keeps the reserved name in the device, a UNC root
// with no units after it is returned normalized at once, and a UNC root with more
// after it names the share as the device. Returns the finished path in memory the
// caller owns when there is one, and null when normalizing continues with the tail.
// The device list is owned by the caller.
//
pub fn normalize_win32_unc(
    rt: *Runtime,
    path: []const u16,
    unc: UncRoot,
    device: *UnitList,
    root_end: *usize,
) Thrown!?[]u16 {
    assert(unc.matched);
    assert(device.items.len == 0);
    const first_part = path[2..unc.server_end];
    var device_root = units_equal_ascii(first_part, ".");
    if (units_equal_ascii(first_part, "?")) {
        device_root = true;
    }
    if (device_root) {
        try append_ascii(rt, device, "\\\\");
        try append_units(rt, device, first_part);
        root_end.* = 4;
        const colon_index = index_of_unit(path, ':', 0);
        var possible_end: usize = 0;
        if (colon_index >= 0) {
            possible_end = @intCast(colon_index + 1);
        }
        var possible: []const u16 = path[0..0];
        if (possible_end > 4) {
            possible = path[4..possible_end];
        }
        const possible_colon: i64 = @as(i64, @intCast(possible.len)) - 1;
        if (try is_windows_reserved_name(rt, possible, possible_colon)) {
            device.clearRetainingCapacity();
            try append_ascii(rt, device, "\\\\?\\");
            try append_units(rt, device, possible);
            root_end.* = 4 + possible.len;
        }
        assert(root_end.* <= path.len);
        return null;
    }
    if (unc.share_end == path.len) {
        var built: UnitList = .empty;
        const gpa = runtime_state.system_allocator(rt);
        errdefer built.deinit(gpa);
        try append_ascii(rt, &built, "\\\\");
        try append_units(rt, &built, first_part);
        try append_unit(rt, &built, '\\');
        try append_units(rt, &built, path[unc.share_start..]);
        try append_unit(rt, &built, '\\');
        const owned = built.toOwnedSlice(gpa) catch {
            out_of_memory(rt);
        };
        assert(owned.len > 0);
        return owned;
    }
    try append_ascii(rt, device, "\\\\");
    try append_units(rt, device, first_part);
    try append_unit(rt, device, '\\');
    try append_units(rt, device, path[unc.share_start..unc.share_end]);
    root_end.* = unc.share_end;
    assert(root_end.* < path.len);
    return null;
}

//
// Returns the normalized win32 path once its root is matched: the tail from
// `root_end` resolved, a dot for an empty relative tail, a trailing separator kept,
// and the guards that keep a relative result from being read as a device path. Returns
// the units in memory the caller owns and frees with the runtime's system allocator.
//
pub fn normalize_win32_tail(
    rt: *Runtime,
    path: []const u16,
    root_end: usize,
    device: []const u16,
    has_device: bool,
    is_absolute: bool,
) Thrown![]u16 {
    assert(root_end <= path.len);
    assert(has_device or device.len == 0);
    const gpa = runtime_state.system_allocator(rt);
    var tail: UnitList = .empty;
    defer tail.deinit(gpa);
    if (root_end < path.len) {
        const normalized = try normalize_string(
            rt,
            path[root_end..],
            !is_absolute,
            '\\',
            true,
        );
        defer gpa.free(normalized);
        try append_units(rt, &tail, normalized);
    }
    if (tail.items.len == 0 and !is_absolute) {
        try append_unit(rt, &tail, '.');
    }
    if (tail.items.len > 0 and is_path_separator(path[path.len - 1])) {
        try append_unit(rt, &tail, '\\');
    }
    if (!is_absolute and !has_device and units_include(path, ':')) {
        if (try normalize_win32_colon_guard(path, tail.items)) {
            return prefix_dot_backslash(rt, tail.items);
        }
    }
    const colon_index = index_of_unit(path, ':', 0);
    if (try is_windows_reserved_name(rt, path, colon_index)) {
        var built: UnitList = .empty;
        errdefer built.deinit(gpa);
        try append_ascii(rt, &built, ".\\");
        try append_units(rt, &built, device);
        try append_units(rt, &built, tail.items);
        const owned = built.toOwnedSlice(gpa) catch {
            out_of_memory(rt);
        };
        assert(owned.len > 2);
        return owned;
    }
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    if (!has_device) {
        if (is_absolute) {
            try append_unit(rt, &built, '\\');
        }
        try append_units(rt, &built, tail.items);
    } else {
        try append_units(rt, &built, device);
        if (is_absolute) {
            try append_unit(rt, &built, '\\');
        }
        try append_units(rt, &built, tail.items);
    }
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len > 0);
    return owned;
}

//
// Returns whether a relative win32.normalize result needs a leading dot and
// backslash so Windows does not read it as a device path: the tail starts with a
// drive letter and colon, or a colon in the original path is last or followed by a
// separator.
//
pub fn normalize_win32_colon_guard(path: []const u16, tail: []const u16) Thrown!bool {
    assert(units_include(path, ':'));
    assert(tail.len > 0);
    if (tail.len >= 2) {
        if (is_windows_device_root(tail[0]) and tail[1] == ':') {
            return true;
        }
    }
    var index = index_of_unit(path, ':', 0);
    while (index != -1) {
        const position: usize = @intCast(index);
        if (position == path.len - 1) {
            return true;
        }
        if (is_path_separator(path[position + 1])) {
            return true;
        }
        index = index_of_unit(path, ':', position + 1);
    }
    return false;
}

//
// Returns a copy of `units` in memory the caller owns and frees with the runtime's
// system allocator.
//
pub fn copy_units(rt: *Runtime, units: []const u16) Thrown![]u16 {
    const gpa = runtime_state.system_allocator(rt);
    const copied = gpa.dupe(u16, units) catch {
        out_of_memory(rt);
    };
    assert(copied.len == units.len);
    assert(units_equal(copied, units));
    return copied;
}

//
// Returns the ASCII text `bytes` as units in memory the caller owns and frees with
// the runtime's system allocator.
//
pub fn copy_ascii_units(rt: *Runtime, bytes: []const u8) Thrown![]u16 {
    const gpa = runtime_state.system_allocator(rt);
    const copied = gpa.alloc(u16, bytes.len) catch {
        out_of_memory(rt);
    };
    for (bytes, 0..) |byte, position| {
        assert(byte < 0x80);
        copied[position] = byte;
    }
    assert(copied.len == bytes.len);
    return copied;
}

//
// Returns `tail` with a dot and a backslash before it, in memory the caller owns and
// frees with the runtime's system allocator, as the win32.normalize guards prefix it.
//
pub fn prefix_dot_backslash(rt: *Runtime, tail: []const u16) Thrown![]u16 {
    assert(tail.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    try append_ascii(rt, &built, ".\\");
    try append_units(rt, &built, tail);
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len == tail.len + 2);
    return owned;
}

//
// Returns the normalized form of `path` as posix.normalize gives it: the path
// resolved by normalize_string, a leading slash for an absolute path and a trailing
// slash kept, with a dot for an empty relative result. Returns the units in memory
// the caller owns and frees with the runtime's system allocator.
//
pub fn normalize_posix(rt: *Runtime, path: []const u16) Thrown![]u16 {
    if (path.len == 0) {
        return copy_ascii_units(rt, ".");
    }
    const is_absolute = path[0] == '/';
    const trailing_separator = path[path.len - 1] == '/';
    const gpa = runtime_state.system_allocator(rt);
    const normalized = try normalize_string(rt, path, !is_absolute, '/', false);
    defer gpa.free(normalized);
    if (normalized.len == 0) {
        if (is_absolute) {
            return copy_ascii_units(rt, "/");
        }
        if (trailing_separator) {
            return copy_ascii_units(rt, "./");
        }
        return copy_ascii_units(rt, ".");
    }
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    if (is_absolute) {
        try append_unit(rt, &built, '/');
    }
    try append_units(rt, &built, normalized);
    if (trailing_separator) {
        try append_unit(rt, &built, '/');
    }
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len > 0);
    return owned;
}

//
// Normalizes a path, with the root rules of the half the function belongs to.
//
pub fn normalize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    try validate_string(rt, given, "path");
    return normalize_value(rt, given, windows);
}

//
// Normalizes the string `path`, with the root rules of the win32 half when `windows` is set.
//
pub fn normalize_value(rt: *Runtime, path: Value, windows: bool) Thrown!Value {
    assert(value_module.is_string(path));
    const gpa = runtime_state.system_allocator(rt);
    const units = try units_of_value(rt, path);
    defer gpa.free(units);
    var normalized: []u16 = undefined;
    if (windows) {
        normalized = try normalize_win32(rt, units);
    } else {
        normalized = try normalize_posix(rt, units);
    }
    defer gpa.free(normalized);
    return value_of_units(rt, normalized);
}

//
// Reports whether the path is absolute, by the root rules of the half the
// function belongs to.
//
pub fn is_absolute_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    try validate_string(rt, given, "path");
    assert(value_module.is_string(given));
    const gpa = runtime_state.system_allocator(rt);
    const units = try units_of_value(rt, given);
    defer gpa.free(units);
    var absolute = false;
    if (windows) {
        absolute = is_absolute_win32(units);
    } else {
        absolute = units.len > 0 and units[0] == '/';
    }
    return value_module.from_boolean(absolute);
}

//
// Returns whether `path` is absolute on Windows: it starts with a separator, or with
// a drive letter, a colon and a separator.
//
pub fn is_absolute_win32(path: []const u16) bool {
    if (path.len == 0) {
        return false;
    }
    if (is_path_separator(path[0])) {
        return true;
    }
    if (path.len > 2) {
        if (is_windows_device_root(path[0]) and path[1] == ':') {
            return is_path_separator(path[2]);
        }
    }
    assert(path.len > 0);
    return false;
}

//
// Returns the non-empty string arguments of a join call as unit lists the caller owns
// and frees, each argument validated as a string under the name path in order, as
// node's join validates them. The lists are in `parts`, owned by the caller, and each
// list in it is freed by free_join_parts.
//
pub fn join_parts(
    rt: *Runtime,
    arguments: []const Value,
    parts: *std.ArrayList([]u16),
) Thrown!void {
    assert(parts.items.len == 0);
    const gpa = runtime_state.system_allocator(rt);
    for (arguments) |given| {
        try validate_string(rt, given, "path");
        assert(value_module.is_string(given));
        if (string.length_of(given) > 0) {
            const units = try units_of_value(rt, given);
            parts.append(gpa, units) catch {
                gpa.free(units);
                out_of_memory(rt);
            };
        }
    }
    assert(parts.items.len <= arguments.len);
}

//
// Frees the part lists join_parts made and the list holding them.
//
pub fn free_join_parts(rt: *Runtime, parts: *std.ArrayList([]u16)) void {
    const gpa = runtime_state.system_allocator(rt);
    for (parts.items) |part| {
        assert(part.len > 0);
        gpa.free(part);
    }
    const count = parts.items.len;
    parts.deinit(gpa);
    assert(count <= 999999);
}

//
// Returns `parts` joined with `separator` between them, in memory the caller owns and
// frees with the runtime's system allocator, as the array join in the JavaScript
// joined them.
//
pub fn join_units(
    rt: *Runtime,
    parts: []const []const u16,
    separator: u16,
) Thrown![]u16 {
    assert(parts.len > 0);
    assert(separator == '/' or separator == '\\');
    const gpa = runtime_state.system_allocator(rt);
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    for (parts, 0..) |part, position| {
        if (position > 0) {
            try append_unit(rt, &built, separator);
        }
        try append_units(rt, &built, part);
    }
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len > 0);
    return owned;
}

//
// Joins the arguments with the separator of the half the function
// belongs to and normalized by that half's normalize read at call time, or a dot when
// no argument holds anything. The win32 join keeps a UNC start the first argument
// meant, collapses other leading separators so normalize does not read them
// as a UNC root, and skips normalization when a part names a reserved device.
//
pub fn join_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    if (call.arguments.len == 0) {
        return node_shared.text_value(rt, ".");
    }
    const gpa = runtime_state.system_allocator(rt);
    var parts: std.ArrayList([]u16) = .empty;
    defer free_join_parts(rt, &parts);
    try join_parts(rt, call.arguments, &parts);
    if (parts.items.len == 0) {
        return node_shared.text_value(rt, ".");
    }
    if (!windows) {
        const joined = try join_units(rt, parts.items, '/');
        defer gpa.free(joined);
        const joined_value = try value_of_units(rt, joined);
        return call_half_method(rt, state, false, "normalize", normalize_body, &.{joined_value});
    }
    const joined = try join_win32_units(rt, parts.items);
    defer gpa.free(joined);
    if (try join_win32_reserved(rt, joined)) {
        var built: UnitList = .empty;
        defer built.deinit(gpa);
        for (joined) |unit| {
            var written = unit;
            if (unit == '/') {
                written = '\\';
            }
            try append_unit(rt, &built, written);
        }
        assert(built.items.len == joined.len);
        return value_of_list(rt, &built);
    }
    const joined_value = try value_of_units(rt, joined);
    return call_half_method(rt, state, true, "normalize", normalize_body, &.{joined_value});
}

//
// Returns the win32 join arguments joined with backslashes, with leading separators
// collapsed to one unless the first part starts a UNC path, two separators
// then a character that is not a separator. Returns the units in memory the caller
// owns and frees with the runtime's system allocator.
//
pub fn join_win32_units(rt: *Runtime, parts: []const []const u16) Thrown![]u16 {
    assert(parts.len > 0);
    assert(parts[0].len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const joined = try join_units(rt, parts, '\\');
    defer gpa.free(joined);
    const first_part = parts[0];
    var needs_replace = true;
    var slash_count: usize = 0;
    if (is_path_separator(first_part[0])) {
        slash_count += 1;
        if (first_part.len > 1 and is_path_separator(first_part[1])) {
            slash_count += 1;
            if (first_part.len > 2) {
                if (is_path_separator(first_part[2])) {
                    slash_count += 1;
                } else {
                    needs_replace = false;
                }
            }
        }
    }
    if (!needs_replace) {
        return copy_units(rt, joined);
    }
    while (slash_count < joined.len and is_path_separator(joined[slash_count])) {
        slash_count += 1;
    }
    if (slash_count < 2) {
        return copy_units(rt, joined);
    }
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    try append_unit(rt, &built, '\\');
    try append_units(rt, &built, joined[slash_count..]);
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len > 0);
    assert(owned[0] == '\\');
    return owned;
}

//
// Returns whether any backslash-separated part of the joined win32 path names a
// Windows reserved device before a colon, in which case join skips normalization.
//
pub fn join_win32_reserved(rt: *Runtime, joined: []const u16) Thrown!bool {
    assert(joined.len > 0);
    var part_start: usize = 0;
    var position: usize = 0;
    while (position <= joined.len) {
        var at_end = position == joined.len;
        if (position < joined.len and joined[position] == '\\') {
            at_end = true;
        }
        if (at_end) {
            if (position > part_start) {
                const part = joined[part_start..position];
                const colon_index = index_of_unit(part, ':', 0);
                if (colon_index != -1) {
                    if (try is_windows_reserved_name(rt, part, colon_index)) {
                        return true;
                    }
                }
            }
            position += 1;
            while (position < joined.len and joined[position] == '\\') {
                position += 1;
            }
            part_start = position;
            continue;
        }
        position += 1;
    }
    assert(part_start <= joined.len + 1);
    return false;
}

//
// Splits `units` at each `separator` into the parts between them, as split with a
// one-character string does, empty parts included. The parts are views into `units`
// held in a list the caller owns and frees with the runtime's system allocator.
//
pub fn split_units(
    rt: *Runtime,
    units: []const u16,
    separator: u16,
    parts: *std.ArrayList([]const u16),
) Thrown!void {
    assert(parts.items.len == 0);
    assert(separator == '/' or separator == '\\');
    const gpa = runtime_state.system_allocator(rt);
    var start: usize = 0;
    var position: usize = 0;
    while (position <= units.len) : (position += 1) {
        var at_separator = position == units.len;
        if (position < units.len and units[position] == separator) {
            at_separator = true;
        }
        if (at_separator) {
            parts.append(gpa, units[start..position]) catch {
                out_of_memory(rt);
            };
            start = position + 1;
        }
    }
    assert(parts.items.len > 0);
}

//
// Returns `parts` from `start` joined with `separator` between them, in memory the
// caller owns and frees with the runtime's system allocator.
//
pub fn join_unit_parts(
    rt: *Runtime,
    parts: []const []const u16,
    start: usize,
    separator: u16,
) Thrown![]u16 {
    assert(start <= parts.len);
    assert(separator == '/' or separator == '\\');
    const gpa = runtime_state.system_allocator(rt);
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    var position = start;
    while (position < parts.len) : (position += 1) {
        if (position > start) {
            try append_unit(rt, &built, separator);
        }
        try append_units(rt, &built, parts[position]);
    }
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len >= 0);
    return owned;
}

//
// Appends `count` copies of .. joined by `separator` to `built`, the climb out of the
// directories a relative path leaves, with a separator after them when `trailing` is
// set. The list is owned by the caller.
//
pub fn append_dot_dots(
    rt: *Runtime,
    built: *UnitList,
    count: usize,
    separator: u16,
    trailing: bool,
) Thrown!void {
    assert(separator == '/' or separator == '\\');
    const before = built.items.len;
    var written: usize = 0;
    while (written < count) : (written += 1) {
        if (written > 0 and !trailing) {
            try append_unit(rt, built, separator);
        }
        try append_ascii(rt, built, "..");
        if (trailing) {
            try append_unit(rt, built, separator);
        }
    }
    assert(built.items.len >= before);
}

//
// Gives the path from one path to the other, resolving both through
// the half's resolve read at call time, with the comparison rules of the half the
// function belongs to.
//
pub fn relative_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const from = argument(call, 0);
    const to = argument(call, 1);
    try validate_string(rt, from, "from");
    try validate_string(rt, to, "to");
    assert(value_module.is_string(from));
    assert(value_module.is_string(to));
    if (string.equals(rt, from, to)) {
        return node_shared.text_value(rt, "");
    }
    const from_resolved = try call_half_method(rt, state, windows, "resolve", resolve_body, &.{from});
    const to_resolved = try call_half_method(rt, state, windows, "resolve", resolve_body, &.{to});
    if (operators.strictly_equal(rt, from_resolved, to_resolved)) {
        return node_shared.text_value(rt, "");
    }
    const gpa = runtime_state.system_allocator(rt);
    const from_units = try resolved_units(rt, from_resolved);
    defer gpa.free(from_units);
    const to_units = try resolved_units(rt, to_resolved);
    defer gpa.free(to_units);
    if (windows) {
        const relative = try relative_win32(rt, from_units, to_units);
        defer gpa.free(relative);
        return value_of_units(rt, relative);
    }
    const relative = try relative_posix(rt, from_units, to_units);
    defer gpa.free(relative);
    return value_of_units(rt, relative);
}

//
// Returns the units of a value a half's resolve gave, in memory the caller owns and
// frees with the runtime's system allocator. A resolve a program replaced can give a
// value that is not a string; the JavaScript then called toLowerCase or read length
// on it, and here its text conversion gives the units the comparison works on.
//
pub fn resolved_units(rt: *Runtime, resolved: Value) Thrown![]u16 {
    assert(resolved != value_module.empty_value);
    if (value_module.is_string(resolved)) {
        return units_of_value(rt, resolved);
    }
    const text = try template_text(rt, resolved);
    assert(value_module.is_string(text));
    return units_of_value(rt, text);
}

//
// Returns the relative path from the resolved `from` to the resolved `to` as
// win32.relative gives it: equal lower-case paths give the empty string, paths whose
// lower case changes length are compared part by part, and the rest by their longest
// common part from the root, with the original case kept in the result. Returns the
// units in memory the caller owns and frees with the runtime's system allocator.
//
pub fn relative_win32(
    rt: *Runtime,
    from_original: []const u16,
    to_original: []const u16,
) Thrown![]u16 {
    assert(from_original.len > 0);
    assert(to_original.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const from = try lower_units(rt, from_original);
    defer gpa.free(from);
    const to = try lower_units(rt, to_original);
    defer gpa.free(to);
    if (units_equal(from, to)) {
        return copy_ascii_units(rt, "");
    }
    if (from_original.len != from.len or to_original.len != to.len) {
        return relative_win32_parts(rt, from_original, to_original);
    }
    return relative_win32_common(rt, from, to, from_original, to_original);
}

//
// Returns the win32 relative path by comparing the parts of the resolved paths, for
// paths whose lower case is a different length, as node's win32.relative compares
// them there. Returns the units in memory the caller owns and frees with the
// runtime's system allocator.
//
pub fn relative_win32_parts(
    rt: *Runtime,
    from_original: []const u16,
    to_original: []const u16,
) Thrown![]u16 {
    assert(from_original.len > 0);
    assert(to_original.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var from_split: std.ArrayList([]const u16) = .empty;
    defer from_split.deinit(gpa);
    var to_split: std.ArrayList([]const u16) = .empty;
    defer to_split.deinit(gpa);
    try split_units(rt, from_original, '\\', &from_split);
    try split_units(rt, to_original, '\\', &to_split);
    if (from_split.items[from_split.items.len - 1].len == 0) {
        _ = from_split.pop();
    }
    if (to_split.items[to_split.items.len - 1].len == 0) {
        _ = to_split.pop();
    }
    const from_length = from_split.items.len;
    const to_length = to_split.items.len;
    const shared = @min(from_length, to_length);
    var position: usize = 0;
    while (position < shared) : (position += 1) {
        const same = try lower_equal(
            rt,
            from_split.items[position],
            to_split.items[position],
        );
        if (!same) {
            break;
        }
    }
    if (position == 0) {
        return copy_units(rt, to_original);
    }
    if (position == shared) {
        if (to_length > shared) {
            return join_unit_parts(rt, to_split.items, position, '\\');
        }
        if (from_length > shared) {
            var built: UnitList = .empty;
            errdefer built.deinit(gpa);
            try append_dot_dots(rt, &built, from_length - 1 - position, '\\', true);
            try append_ascii(rt, &built, "..");
            const owned = built.toOwnedSlice(gpa) catch {
                out_of_memory(rt);
            };
            assert(owned.len > 0);
            return owned;
        }
        return copy_ascii_units(rt, "");
    }
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    try append_dot_dots(rt, &built, from_length - position, '\\', true);
    const rest = try join_unit_parts(rt, to_split.items, position, '\\');
    defer gpa.free(rest);
    try append_units(rt, &built, rest);
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len > 0);
    return owned;
}

//
// The trimmed bounds of a resolved path in win32.relative: where the path starts
// after its leading backslashes and where it ends before its trailing ones.
//
pub const TrimmedPath = struct {
    //
    // The index of the first unit kept.
    //
    start: usize,

    //
    // The index just past the last unit kept.
    //
    end: usize,
};

//
// Returns the bounds of `path` with leading backslashes trimmed and trailing
// backslashes trimmed while more than one unit is kept, as win32.relative trims the
// resolved paths before comparing them.
//
pub fn trim_win32_path(path: []const u16) TrimmedPath {
    assert(path.len > 0);
    var start: usize = 0;
    while (start < path.len and path[start] == '\\') {
        start += 1;
    }
    var end = path.len;
    while (end > start + 1 and path[end - 1] == '\\') {
        end -= 1;
    }
    assert(start <= end);
    assert(end <= path.len);
    const trimmed: TrimmedPath = .{
        .start = start,
        .end = end,
    };
    return trimmed;
}

//
// Returns the win32 relative path by the longest common part of the lower-case
// resolved paths from the root, as node's win32.relative gives it when lower-casing
// kept both lengths, with the original case kept in the result. Returns the units in
// memory the caller owns and frees with the runtime's system allocator.
//
pub fn relative_win32_common(
    rt: *Runtime,
    from: []const u16,
    to: []const u16,
    from_original: []const u16,
    to_original: []const u16,
) Thrown![]u16 {
    assert(from.len == from_original.len);
    assert(to.len == to_original.len);
    const from_trimmed = trim_win32_path(from);
    const to_trimmed = trim_win32_path(to);
    const from_length = from_trimmed.end - from_trimmed.start;
    const to_length = to_trimmed.end - to_trimmed.start;
    const shared = @min(from_length, to_length);
    var last_common_separator: i64 = -1;
    var position: usize = 0;
    while (position < shared) : (position += 1) {
        const from_code = from[from_trimmed.start + position];
        if (from_code != to[to_trimmed.start + position]) {
            break;
        }
        if (from_code == '\\') {
            last_common_separator = @intCast(position);
        }
    }
    if (position != shared) {
        if (last_common_separator == -1) {
            return copy_units(rt, to_original);
        }
    } else {
        const adjusted = relative_win32_adjust(
            from,
            to,
            from_trimmed,
            to_trimmed,
            position,
            last_common_separator,
        );
        if (adjusted.finished) |finished| {
            return copy_units(rt, to_original[finished..to_trimmed.end]);
        }
        last_common_separator = adjusted.last_common_separator;
    }
    const gpa = runtime_state.system_allocator(rt);
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    var climb = from_trimmed.start + @as(usize, @intCast(last_common_separator + 1));
    while (climb <= from_trimmed.end) : (climb += 1) {
        var at_separator = climb == from_trimmed.end;
        if (climb < from_trimmed.end and from[climb] == '\\') {
            at_separator = true;
        }
        if (at_separator) {
            if (built.items.len > 0) {
                try append_unit(rt, &built, '\\');
            }
            try append_ascii(rt, &built, "..");
        }
    }
    const to_start = to_trimmed.start + @as(usize, @intCast(last_common_separator));
    if (built.items.len > 0) {
        try append_units(rt, &built, to_original[to_start..to_trimmed.end]);
        const owned = built.toOwnedSlice(gpa) catch {
            out_of_memory(rt);
        };
        assert(owned.len > 0);
        return owned;
    }
    var start = to_start;
    if (to_original[start] == '\\') {
        start += 1;
    }
    assert(start <= to_trimmed.end);
    return copy_units(rt, to_original[start..to_trimmed.end]);
}

//
// What adjusting the common part of two win32 paths found: a finished result starting
// at an index of the destination, or the last common separator to climb from.
//
pub const RelativeAdjust = struct {
    //
    // The index in the destination where a finished relative path starts, or null
    // when the climb and the rest still have to be built.
    //
    finished: ?usize,

    //
    // The index of the last common separator, relative to the trimmed starts.
    //
    last_common_separator: i64,
};

//
// Adjusts the last common separator of two win32 paths whose shorter trimmed length
// matched in full, as node's win32.relative does when one path is the base of the
// other or a device root, and reports a finished result when the destination past
// the source is the relative path itself.
//
pub fn relative_win32_adjust(
    from: []const u16,
    to: []const u16,
    from_trimmed: TrimmedPath,
    to_trimmed: TrimmedPath,
    position: usize,
    last_common_separator: i64,
) RelativeAdjust {
    assert(from.len > 0);
    assert(to.len > 0);
    const from_length = from_trimmed.end - from_trimmed.start;
    const to_length = to_trimmed.end - to_trimmed.start;
    const shared = @min(from_length, to_length);
    assert(position == shared);
    var adjusted = last_common_separator;
    if (to_length > shared) {
        if (to[to_trimmed.start + position] == '\\') {
            const result: RelativeAdjust = .{
                .finished = to_trimmed.start + position + 1,
                .last_common_separator = adjusted,
            };
            return result;
        }
        if (position == 2) {
            const result: RelativeAdjust = .{
                .finished = to_trimmed.start + position,
                .last_common_separator = adjusted,
            };
            return result;
        }
    }
    if (from_length > shared) {
        if (from[from_trimmed.start + position] == '\\') {
            adjusted = @intCast(position);
        } else {
            if (position == 2) {
                adjusted = 3;
            }
        }
    }
    if (adjusted == -1) {
        adjusted = 0;
    }
    const result: RelativeAdjust = .{
        .finished = null,
        .last_common_separator = adjusted,
    };
    return result;
}

//
// Returns the relative path from the resolved `from` to the resolved `to` as
// posix.relative gives it, by their longest common part from the root. Returns the
// units in memory the caller owns and frees with the runtime's system allocator.
//
pub fn relative_posix(
    rt: *Runtime,
    from: []const u16,
    to: []const u16,
) Thrown![]u16 {
    assert(from.len > 0);
    assert(to.len > 0);
    const from_start: usize = 1;
    const from_end = from.len;
    const from_length = from_end - from_start;
    const to_start: usize = 1;
    const to_length = to.len - to_start;
    const shared = @min(from_length, to_length);
    var last_common_separator: i64 = -1;
    var position: usize = 0;
    while (position < shared) : (position += 1) {
        const from_code = from[from_start + position];
        if (from_code != to[to_start + position]) {
            break;
        }
        if (from_code == '/') {
            last_common_separator = @intCast(position);
        }
    }
    if (position == shared) {
        if (to_length > shared) {
            if (to[to_start + position] == '/') {
                return copy_units(rt, to[to_start + position + 1 ..]);
            }
            if (position == 0) {
                return copy_units(rt, to[to_start + position ..]);
            }
        } else {
            if (from_length > shared) {
                if (from[from_start + position] == '/') {
                    last_common_separator = @intCast(position);
                } else {
                    if (position == 0) {
                        last_common_separator = 0;
                    }
                }
            }
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var built: UnitList = .empty;
    errdefer built.deinit(gpa);
    var climb = from_start + @as(usize, @intCast(last_common_separator + 1));
    while (climb <= from_end) : (climb += 1) {
        var at_separator = climb == from_end;
        if (climb < from_end and from[climb] == '/') {
            at_separator = true;
        }
        if (at_separator) {
            if (built.items.len > 0) {
                try append_unit(rt, &built, '/');
            }
            try append_ascii(rt, &built, "..");
        }
    }
    const rest_index = @as(i64, @intCast(to_start)) + last_common_separator;
    assert(rest_index >= 0);
    const rest_start: usize = @intCast(rest_index);
    try append_units(rt, &built, to[rest_start..]);
    const owned = built.toOwnedSlice(gpa) catch {
        out_of_memory(rt);
    };
    assert(owned.len >= 0);
    return owned;
}

//
// Gives the long UNC form of the resolved path on win32, and the
// path as it is on posix and for a value that is not a non-empty string on either.
//
pub fn to_namespaced_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    assert(given != value_module.empty_value);
    if (!windows) {
        return given;
    }
    if (!value_module.is_string(given) or string.length_of(given) == 0) {
        return given;
    }
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const resolved = try call_half_method(rt, state, true, "resolve", resolve_body, &.{given});
    const gpa = runtime_state.system_allocator(rt);
    const units = try resolved_units(rt, resolved);
    defer gpa.free(units);
    if (units.len <= 2) {
        return given;
    }
    if (units[0] == '\\') {
        if (units[1] == '\\') {
            const code = units[2];
            if (code != '?' and code != '.') {
                var built: UnitList = .empty;
                defer built.deinit(gpa);
                try append_ascii(rt, &built, "\\\\?\\UNC\\");
                try append_units(rt, &built, units[2..]);
                assert(built.items.len > units.len);
                return value_of_list(rt, &built);
            }
        }
    } else {
        if (is_windows_device_root(units[0]) and units[1] == ':' and units[2] == '\\') {
            var built: UnitList = .empty;
            defer built.deinit(gpa);
            try append_ascii(rt, &built, "\\\\?\\");
            try append_units(rt, &built, units);
            assert(built.items.len == units.len + 4);
            return value_of_list(rt, &built);
        }
    }
    assert(resolved != value_module.empty_value);
    return resolved;
}

//
// Gives the directory name of the path, by the root rules of the half the
// function belongs to.
//
pub fn dirname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    try validate_string(rt, given, "path");
    assert(value_module.is_string(given));
    const gpa = runtime_state.system_allocator(rt);
    const units = try units_of_value(rt, given);
    defer gpa.free(units);
    var directory: []u16 = undefined;
    if (windows) {
        directory = try dirname_win32(rt, units);
    } else {
        directory = try dirname_posix(rt, units);
    }
    defer gpa.free(directory);
    return value_of_units(rt, directory);
}

//
// Returns the directory name of `path` as win32.dirname gives it, keeping a UNC root
// or drive root whole. Returns the units in memory the caller owns and frees with the
// runtime's system allocator.
//
pub fn dirname_win32(rt: *Runtime, path: []const u16) Thrown![]u16 {
    if (path.len == 0) {
        return copy_ascii_units(rt, ".");
    }
    const code = path[0];
    if (path.len == 1) {
        if (is_path_separator(code)) {
            return copy_units(rt, path);
        }
        return copy_ascii_units(rt, ".");
    }
    var root_end: i64 = -1;
    var offset: usize = 0;
    if (is_path_separator(code)) {
        root_end = 1;
        offset = 1;
        if (is_path_separator(path[1])) {
            const unc = scan_unc_root(path);
            if (unc.matched) {
                if (unc.share_end == path.len) {
                    return copy_units(rt, path);
                }
                root_end = @intCast(unc.share_end + 1);
                offset = unc.share_end + 1;
            }
        }
    } else {
        if (is_windows_device_root(code) and path[1] == ':') {
            root_end = 2;
            if (path.len > 2 and is_path_separator(path[2])) {
                root_end = 3;
            }
            offset = @intCast(root_end);
        }
    }
    assert(offset <= path.len);
    var end: i64 = -1;
    var matched_slash = true;
    var position: i64 = @as(i64, @intCast(path.len)) - 1;
    while (position >= @as(i64, @intCast(offset))) : (position -= 1) {
        if (is_path_separator(path[@intCast(position)])) {
            if (!matched_slash) {
                end = position;
                break;
            }
        } else {
            matched_slash = false;
        }
    }
    if (end == -1) {
        if (root_end == -1) {
            return copy_ascii_units(rt, ".");
        }
        end = root_end;
    }
    assert(end >= 0);
    assert(end <= @as(i64, @intCast(path.len)));
    return copy_units(rt, path[0..@intCast(end)]);
}

//
// Returns the directory name of `path` as posix.dirname gives it. Returns the units
// in memory the caller owns and frees with the runtime's system allocator.
//
pub fn dirname_posix(rt: *Runtime, path: []const u16) Thrown![]u16 {
    if (path.len == 0) {
        return copy_ascii_units(rt, ".");
    }
    const has_root = path[0] == '/';
    var end: i64 = -1;
    var matched_slash = true;
    var position: i64 = @as(i64, @intCast(path.len)) - 1;
    while (position >= 1) : (position -= 1) {
        if (path[@intCast(position)] == '/') {
            if (!matched_slash) {
                end = position;
                break;
            }
        } else {
            matched_slash = false;
        }
    }
    if (end == -1) {
        if (has_root) {
            return copy_ascii_units(rt, "/");
        }
        return copy_ascii_units(rt, ".");
    }
    if (has_root and end == 1) {
        return copy_ascii_units(rt, "//");
    }
    assert(end > 0);
    assert(end < @as(i64, @intCast(path.len)));
    return copy_units(rt, path[0..@intCast(end)]);
}

//
// Gives the last part of the path, with `suffix` cut off the end
// when it matches there. The suffix is validated before the path, as the JavaScript
// validated them.
//
pub fn basename_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    const suffix = argument(call, 1);
    const gpa = runtime_state.system_allocator(rt);
    var suffix_units: ?[]u16 = null;
    defer {
        if (suffix_units) |held| {
            gpa.free(held);
        }
    }
    if (suffix != undefined_value) {
        try validate_string(rt, suffix, "suffix");
        assert(value_module.is_string(suffix));
        suffix_units = try units_of_value(rt, suffix);
    }
    try validate_string(rt, given, "path");
    assert(value_module.is_string(given));
    const units = try units_of_value(rt, given);
    defer gpa.free(units);
    const base = try basename_units(rt, units, suffix_units, windows);
    defer gpa.free(base);
    return value_of_units(rt, base);
}

//
// Returns the last part of `path` as basename gives it for the half `windows` names,
// cutting `suffix` off the end when it is given, non-empty and matches there, with a
// drive letter prefix on win32 not mistaken for a separator. Returns the units in
// memory the caller owns and frees with the runtime's system allocator.
//
pub fn basename_units(
    rt: *Runtime,
    path: []const u16,
    suffix: ?[]const u16,
    windows: bool,
) Thrown![]u16 {
    var start: usize = 0;
    if (windows and path.len >= 2) {
        if (is_windows_device_root(path[0]) and path[1] == ':') {
            start = 2;
        }
    }
    assert(start <= path.len);
    if (suffix) |held_suffix| {
        if (held_suffix.len > 0 and held_suffix.len <= path.len) {
            return basename_with_suffix(rt, path, held_suffix, windows, start);
        }
    }
    var end: i64 = -1;
    var matched_slash = true;
    var position: i64 = @as(i64, @intCast(path.len)) - 1;
    while (position >= @as(i64, @intCast(start))) : (position -= 1) {
        if (is_separator_for(windows, path[@intCast(position)])) {
            if (!matched_slash) {
                start = @intCast(position + 1);
                break;
            }
        } else {
            if (end == -1) {
                matched_slash = false;
                end = position + 1;
            }
        }
    }
    if (end == -1) {
        return copy_ascii_units(rt, "");
    }
    assert(start <= @as(usize, @intCast(end)));
    return copy_units(rt, path[start..@intCast(end)]);
}

//
// Returns the last part of `path` with `suffix` cut off when it matches at the end
// of the last part, as basename gives it when a suffix is given. `start` is where the
// part can start, past a drive letter prefix on win32. Returns the units in memory
// the caller owns and frees with the runtime's system allocator.
//
pub fn basename_with_suffix(
    rt: *Runtime,
    path: []const u16,
    suffix: []const u16,
    windows: bool,
    given_start: usize,
) Thrown![]u16 {
    assert(suffix.len > 0);
    assert(suffix.len <= path.len);
    assert(given_start <= path.len);
    if (units_equal(suffix, path)) {
        return copy_ascii_units(rt, "");
    }
    var start = given_start;
    var end: i64 = -1;
    var matched_slash = true;
    var extension_index: i64 = @as(i64, @intCast(suffix.len)) - 1;
    var first_non_slash_end: i64 = -1;
    var position: i64 = @as(i64, @intCast(path.len)) - 1;
    while (position >= @as(i64, @intCast(given_start))) : (position -= 1) {
        const code = path[@intCast(position)];
        if (is_separator_for(windows, code)) {
            if (!matched_slash) {
                start = @intCast(position + 1);
                break;
            }
        } else {
            if (first_non_slash_end == -1) {
                matched_slash = false;
                first_non_slash_end = position + 1;
            }
            if (extension_index >= 0) {
                if (code == suffix[@intCast(extension_index)]) {
                    extension_index -= 1;
                    if (extension_index == -1) {
                        end = position;
                    }
                } else {
                    extension_index = -1;
                    end = first_non_slash_end;
                }
            }
        }
    }
    if (@as(i64, @intCast(start)) == end) {
        end = first_non_slash_end;
    } else {
        if (end == -1) {
            end = @intCast(path.len);
        }
    }
    assert(end >= 0);
    assert(start <= @as(usize, @intCast(end)));
    return copy_units(rt, path[start..@intCast(end)]);
}

//
// Gives the extension of the last part of the path, from its last dot, or
// the empty string when the last part has no extension.
//
pub fn extname_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    try validate_string(rt, given, "path");
    assert(value_module.is_string(given));
    const gpa = runtime_state.system_allocator(rt);
    const units = try units_of_value(rt, given);
    defer gpa.free(units);
    const extension = try extname_units(rt, units, windows);
    defer gpa.free(extension);
    return value_of_units(rt, extension);
}

//
// What scanning the last part of a path for its extension found: where the last dot
// sits, where the last part starts, where it ends, and the state of the characters
// before the dot, which separates a hidden file and a dot-dot part from an extension.
//
pub const ExtensionScan = struct {
    //
    // The index of the last dot in the last part, or -1 for none.
    //
    start_dot: i64,

    //
    // The index where the last part starts.
    //
    start_part: usize,

    //
    // The index just past the last part, or -1 when the path is all separators.
    //
    end: i64,

    //
    // The state before the dot: 0 for no character seen, 1 for dots only and -1 for
    // another character.
    //
    pre_dot_state: i64,
};

//
// Scans `path` backwards from its end to `lower_bound` for the extension of its last
// part, as extname and parse scan it, with `start_part` where the last part starts
// until a separator shows otherwise and the separators of the half `windows` names.
//
pub fn scan_extension(
    path: []const u16,
    lower_bound: usize,
    start_part: usize,
    windows: bool,
) ExtensionScan {
    assert(lower_bound <= path.len);
    assert(start_part <= path.len);
    var scan: ExtensionScan = .{
        .start_dot = -1,
        .start_part = start_part,
        .end = -1,
        .pre_dot_state = 0,
    };
    var matched_slash = true;
    var position: i64 = @as(i64, @intCast(path.len)) - 1;
    while (position >= @as(i64, @intCast(lower_bound))) : (position -= 1) {
        const code = path[@intCast(position)];
        if (is_separator_for(windows, code)) {
            if (!matched_slash) {
                scan.start_part = @intCast(position + 1);
                break;
            }
            continue;
        }
        if (scan.end == -1) {
            matched_slash = false;
            scan.end = position + 1;
        }
        if (code == '.') {
            if (scan.start_dot == -1) {
                scan.start_dot = position;
            } else {
                if (scan.pre_dot_state != 1) {
                    scan.pre_dot_state = 1;
                }
            }
        } else {
            if (scan.start_dot != -1) {
                scan.pre_dot_state = -1;
            }
        }
    }
    assert(scan.pre_dot_state >= -1);
    assert(scan.pre_dot_state <= 1);
    return scan;
}

//
// Returns whether an extension scan found no extension: no dot, no last part, no
// character before the dot, or a last part that is exactly two dots.
//
pub fn extension_missing(scan: ExtensionScan) bool {
    if (scan.start_dot == -1) {
        return true;
    }
    if (scan.end == -1) {
        return true;
    }
    if (scan.pre_dot_state == 0) {
        return true;
    }
    if (scan.pre_dot_state == 1) {
        if (scan.start_dot == scan.end - 1) {
            if (scan.start_dot == @as(i64, @intCast(scan.start_part)) + 1) {
                return true;
            }
        }
    }
    assert(scan.start_dot >= 0);
    return false;
}

//
// Returns the extension of the last part of `path` as extname gives it for the half
// `windows` names, with a drive letter prefix on win32 skipped. Returns the units in
// memory the caller owns and frees with the runtime's system allocator.
//
pub fn extname_units(rt: *Runtime, path: []const u16, windows: bool) Thrown![]u16 {
    var start: usize = 0;
    if (windows and path.len >= 2) {
        if (path[1] == ':' and is_windows_device_root(path[0])) {
            start = 2;
        }
    }
    assert(start <= path.len);
    const scan = scan_extension(path, start, start, windows);
    if (extension_missing(scan)) {
        return copy_ascii_units(rt, "");
    }
    assert(scan.start_dot >= 0);
    assert(scan.end > scan.start_dot);
    return copy_units(rt, path[@intCast(scan.start_dot)..@intCast(scan.end)]);
}

//
// The parts parse splits a path into, each in memory the caller owns and frees with
// free_parsed_path: the root, the directory, the base name, the extension and the
// name without its extension, in the order the object parse returns holds them.
//
pub const ParsedPath = struct {
    //
    // The root of the path, such as / or C:\ or a UNC share, or the empty string.
    //
    root: []u16,

    //
    // The directory of the path, or the empty string.
    //
    dir: []u16,

    //
    // The last part of the path, or the empty string.
    //
    base: []u16,

    //
    // The extension of the last part, or the empty string.
    //
    ext: []u16,

    //
    // The last part without its extension, or the empty string.
    //
    name: []u16,
};

//
// Frees the parts of a parsed path.
//
pub fn free_parsed_path(rt: *Runtime, parsed: *const ParsedPath) void {
    const gpa = runtime_state.system_allocator(rt);
    gpa.free(parsed.root);
    gpa.free(parsed.dir);
    gpa.free(parsed.base);
    gpa.free(parsed.ext);
    gpa.free(parsed.name);
    assert(parsed.root.len >= 0);
}

//
// Returns a parsed path with every part the empty string, as parse starts from.
//
pub fn empty_parsed_path(rt: *Runtime) Thrown!ParsedPath {
    const parsed: ParsedPath = .{
        .root = try copy_ascii_units(rt, ""),
        .dir = try copy_ascii_units(rt, ""),
        .base = try copy_ascii_units(rt, ""),
        .ext = try copy_ascii_units(rt, ""),
        .name = try copy_ascii_units(rt, ""),
    };
    assert(parsed.root.len == 0);
    assert(parsed.name.len == 0);
    return parsed;
}

//
// Replaces one part of a parsed path with a copy of `units`, freeing the part it
// held, for the parts parse fills in as it goes.
//
pub fn set_parsed_part(rt: *Runtime, part: *[]u16, units: []const u16) Thrown!void {
    const gpa = runtime_state.system_allocator(rt);
    const copied = try copy_units(rt, units);
    gpa.free(part.*);
    part.* = copied;
    assert(part.len == units.len);
}

//
// Fills the base, name and ext parts of a parsed path from an extension scan of
// `path`, with the base and name starting at `name_start`, as parse fills them: no
// extension makes the base and name the whole last part.
//
pub fn fill_parsed_base(
    rt: *Runtime,
    parsed: *ParsedPath,
    path: []const u16,
    scan: ExtensionScan,
    name_start: usize,
) Thrown!void {
    assert(name_start <= path.len);
    if (scan.end == -1) {
        assert(parsed.base.len == 0);
        return;
    }
    const end: usize = @intCast(scan.end);
    assert(name_start <= end);
    if (extension_missing(scan)) {
        try set_parsed_part(rt, &parsed.base, path[name_start..end]);
        try set_parsed_part(rt, &parsed.name, path[name_start..end]);
        return;
    }
    const start_dot: usize = @intCast(scan.start_dot);
    assert(name_start <= start_dot);
    assert(start_dot < end);
    try set_parsed_part(rt, &parsed.name, path[name_start..start_dot]);
    try set_parsed_part(rt, &parsed.base, path[name_start..end]);
    try set_parsed_part(rt, &parsed.ext, path[start_dot..end]);
}

//
// Parses a path into an object with the root, dir, base, ext and name of the path, in that
// order, by the root rules of the half the function belongs to.
//
pub fn parse_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const windows = is_windows_call(call);
    const given = argument(call, 0);
    try validate_string(rt, given, "path");
    assert(value_module.is_string(given));
    const gpa = runtime_state.system_allocator(rt);
    const units = try units_of_value(rt, given);
    defer gpa.free(units);
    var parsed: ParsedPath = undefined;
    if (windows) {
        parsed = try parse_win32(rt, units);
    } else {
        parsed = try parse_posix(rt, units);
    }
    defer free_parsed_path(rt, &parsed);
    const made = object.create_plain_object(rt);
    assert(value_module.is_object(made));
    const root = try value_of_units(rt, parsed.root);
    const dir = try value_of_units(rt, parsed.dir);
    const base = try value_of_units(rt, parsed.base);
    const ext = try value_of_units(rt, parsed.ext);
    const name = try value_of_units(rt, parsed.name);
    node_modules.define_enumerable(rt, made, "root", root);
    node_modules.define_enumerable(rt, made, "dir", dir);
    node_modules.define_enumerable(rt, made, "base", base);
    node_modules.define_enumerable(rt, made, "ext", ext);
    node_modules.define_enumerable(rt, made, "name", name);
    return made;
}

//
// Returns the parts of `path` as win32.parse gives them, keeping a UNC root or drive
// root whole. The caller frees the parts with free_parsed_path.
//
pub fn parse_win32(rt: *Runtime, path: []const u16) Thrown!ParsedPath {
    var parsed = try empty_parsed_path(rt);
    errdefer free_parsed_path(rt, &parsed);
    if (path.len == 0) {
        return parsed;
    }
    const code = path[0];
    if (path.len == 1) {
        if (is_path_separator(code)) {
            try set_parsed_part(rt, &parsed.root, path);
            try set_parsed_part(rt, &parsed.dir, path);
            return parsed;
        }
        try set_parsed_part(rt, &parsed.base, path);
        try set_parsed_part(rt, &parsed.name, path);
        return parsed;
    }
    var root_end: usize = 0;
    if (is_path_separator(code)) {
        root_end = 1;
        if (is_path_separator(path[1])) {
            const unc = scan_unc_root(path);
            if (unc.matched) {
                if (unc.share_end == path.len) {
                    root_end = unc.share_end;
                } else {
                    root_end = unc.share_end + 1;
                }
            }
        }
    } else {
        if (is_windows_device_root(code) and path[1] == ':') {
            if (path.len <= 2) {
                try set_parsed_part(rt, &parsed.root, path);
                try set_parsed_part(rt, &parsed.dir, path);
                return parsed;
            }
            root_end = 2;
            if (is_path_separator(path[2])) {
                if (path.len == 3) {
                    try set_parsed_part(rt, &parsed.root, path);
                    try set_parsed_part(rt, &parsed.dir, path);
                    return parsed;
                }
                root_end = 3;
            }
        }
    }
    assert(root_end <= path.len);
    if (root_end > 0) {
        try set_parsed_part(rt, &parsed.root, path[0..root_end]);
    }
    const scan = scan_extension(path, root_end, root_end, true);
    try fill_parsed_base(rt, &parsed, path, scan, scan.start_part);
    if (scan.start_part > 0 and scan.start_part != root_end) {
        try set_parsed_part(rt, &parsed.dir, path[0 .. scan.start_part - 1]);
    } else {
        try set_parsed_part(rt, &parsed.dir, parsed.root);
    }
    assert(parsed.dir.len <= path.len);
    return parsed;
}

//
// Returns the parts of `path` as posix.parse gives them. The caller frees the parts
// with free_parsed_path.
//
pub fn parse_posix(rt: *Runtime, path: []const u16) Thrown!ParsedPath {
    var parsed = try empty_parsed_path(rt);
    errdefer free_parsed_path(rt, &parsed);
    if (path.len == 0) {
        return parsed;
    }
    const is_absolute = path[0] == '/';
    var start: usize = 0;
    if (is_absolute) {
        try set_parsed_part(rt, &parsed.root, path[0..1]);
        start = 1;
    }
    assert(start <= path.len);
    const scan = scan_extension(path, start, 0, false);
    var name_start = scan.start_part;
    if (scan.start_part == 0 and is_absolute) {
        name_start = 1;
    }
    try fill_parsed_base(rt, &parsed, path, scan, name_start);
    if (scan.start_part > 0) {
        try set_parsed_part(rt, &parsed.dir, path[0 .. scan.start_part - 1]);
    } else {
        if (is_absolute) {
            try set_parsed_part(rt, &parsed.dir, path[0..1]);
        }
    }
    assert(parsed.root.len <= 1);
    return parsed;
}

test {
    _ = @import("node-path.test.zig");
}

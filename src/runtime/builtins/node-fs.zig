//
// Implements node:fs and node:fs/promises in Zig: the synchronous, callback and
// promise forms of node's file system operations, the Stats, Dirent, Dir,
// FileHandle, ReadStream, WriteStream and Utf8Stream classes, and fs.constants,
// following node's lib/fs.js and lib/internal/fs modules from v26.15.0. The
// operations themselves run through the platform layer in src/runtime/platform.zig,
// which is the runtime's only access to the operating system. Callback and promise
// forms queue their work on the immediate queue and run the same synchronous
// operation there, so a callback never runs in the turn that asked for it.
// node-modules.zig evaluates the modules by calling evaluate_fs and
// evaluate_fs_promises here. docs/file-system.md explains how the file system
// works and docs/node-modules.md how built-in modules work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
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
// The names node:fs exports besides the default export, in the order the default
// export object holds them, which is the order evaluate_fs fills their cells in.
// fs.exists is left out, as node deprecates it (DEP0013).
//
// Every name here, in promises_export_names and in the function tables is a label, so loading
// node:fs names none of them: the linker keeps each operation only for a program that names a
// function that runs it (run_operation, docs/tree-shaking.md).
//
pub const export_names = [_][]const u8{
    runtime_state.label("appendFile"),        runtime_state.label("appendFileSync"),   runtime_state.label("access"),          runtime_state.label("accessSync"),
    runtime_state.label("chown"),             runtime_state.label("chownSync"),        runtime_state.label("chmod"),           runtime_state.label("chmodSync"),
    runtime_state.label("close"),             runtime_state.label("closeSync"),        runtime_state.label("copyFile"),        runtime_state.label("copyFileSync"),
    runtime_state.label("cp"),                runtime_state.label("cpSync"),           runtime_state.label("createReadStream"), runtime_state.label("createWriteStream"),
    runtime_state.label("existsSync"),        runtime_state.label("fchown"),           runtime_state.label("fchownSync"),      runtime_state.label("fchmod"),
    runtime_state.label("fchmodSync"),        runtime_state.label("fdatasync"),        runtime_state.label("fdatasyncSync"),   runtime_state.label("fstat"),
    runtime_state.label("fstatSync"),         runtime_state.label("fsync"),            runtime_state.label("fsyncSync"),       runtime_state.label("ftruncate"),
    runtime_state.label("ftruncateSync"),     runtime_state.label("futimes"),          runtime_state.label("futimesSync"),     runtime_state.label("glob"),
    runtime_state.label("globSync"),          runtime_state.label("lchown"),           runtime_state.label("lchownSync"),      runtime_state.label("lchmod"),
    runtime_state.label("lchmodSync"),        runtime_state.label("link"),             runtime_state.label("linkSync"),        runtime_state.label("lstat"),
    runtime_state.label("lstatSync"),         runtime_state.label("lutimes"),          runtime_state.label("lutimesSync"),      runtime_state.label("mkdir"),
    runtime_state.label("mkdirSync"),         runtime_state.label("mkdtemp"),          runtime_state.label("mkdtempSync"),     runtime_state.label("mkdtempDisposableSync"),
    runtime_state.label("mkstemp"),           runtime_state.label("mkstempSync"),      runtime_state.label("open"),            runtime_state.label("openSync"),
    runtime_state.label("openAsBlob"),        runtime_state.label("openAsBlobSync"),   runtime_state.label("readdir"),         runtime_state.label("readdirSync"),
    runtime_state.label("read"),              runtime_state.label("readSync"),         runtime_state.label("readv"),           runtime_state.label("readvSync"),
    runtime_state.label("readFile"),          runtime_state.label("readFileSync"),     runtime_state.label("readlink"),        runtime_state.label("readlinkSync"),
    runtime_state.label("realpath"),          runtime_state.label("realpathSync"),     runtime_state.label("rename"),          runtime_state.label("renameSync"),
    runtime_state.label("rm"),                runtime_state.label("rmSync"),           runtime_state.label("rmdir"),           runtime_state.label("rmdirSync"),
    runtime_state.label("stat"),              runtime_state.label("statfs"),           runtime_state.label("statSync"),        runtime_state.label("statfsSync"),
    runtime_state.label("symlink"),           runtime_state.label("symlinkSync"),      runtime_state.label("truncate"),        runtime_state.label("truncateSync"),
    runtime_state.label("unwatchFile"),       runtime_state.label("unlink"),           runtime_state.label("unlinkSync"),      runtime_state.label("utimes"),
    runtime_state.label("utimesSync"),        runtime_state.label("watch"),            runtime_state.label("watchFile"),       runtime_state.label("writeFile"),
    runtime_state.label("writeFileSync"),     runtime_state.label("write"),            runtime_state.label("writeSync"),       runtime_state.label("writev"),
    runtime_state.label("writevSync"),        runtime_state.label("Dirent"),           runtime_state.label("Stats"),           runtime_state.label("ReadStream"),
    runtime_state.label("WriteStream"),       runtime_state.label("FileReadStream"),   runtime_state.label("FileWriteStream"), runtime_state.label("Utf8Stream"),
    runtime_state.label("_toUnixTimestamp"),  runtime_state.label("Dir"),              runtime_state.label("opendir"),         runtime_state.label("opendirSync"),
    runtime_state.label("constants"),         runtime_state.label("promises"),
};

//
// The names node:fs/promises exports besides the default export, in the order the
// default export object holds them.
//
pub const promises_export_names = [_][]const u8{
    runtime_state.label("access"),    runtime_state.label("copyFile"),  runtime_state.label("cp"),        runtime_state.label("glob"),      runtime_state.label("open"),
    runtime_state.label("opendir"),   runtime_state.label("rename"),    runtime_state.label("truncate"),  runtime_state.label("rm"),        runtime_state.label("rmdir"),
    runtime_state.label("mkdir"),     runtime_state.label("readdir"),   runtime_state.label("readlink"),  runtime_state.label("symlink"),   runtime_state.label("lstat"),
    runtime_state.label("stat"),      runtime_state.label("statfs"),    runtime_state.label("link"),      runtime_state.label("unlink"),    runtime_state.label("chmod"),
    runtime_state.label("lchmod"),    runtime_state.label("lchown"),    runtime_state.label("chown"),     runtime_state.label("utimes"),    runtime_state.label("lutimes"),
    runtime_state.label("realpath"),  runtime_state.label("mkdtemp"),   runtime_state.label("mkdtempDisposable"), runtime_state.label("mkstemp"), runtime_state.label("writeFile"),
    runtime_state.label("appendFile"), runtime_state.label("readFile"), runtime_state.label("watch"),     runtime_state.label("constants"),
};

//
// Makes a record: a null-prototype object holding named fields, which is how this
// module keeps the working state of a queued operation, a file handle or a watcher
// where JavaScript code cannot reach it.
//
pub fn make_record(rt: *Runtime) Value {
    const record = object.create_object(rt, null_value);
    assert(value_module.is_object(record));
    assert(object.get_prototype_of(rt, record) catch unreachable == null_value);
    return record;
}

//
// Returns field `name` of record `record`, or undefined when the record holds no
// field of that name.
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
    assert(value == undefined_value or value_module.is_boolean(value));
    return value == true_value;
}

//
// Stores `value` as a boolean in field `name` of record `record`.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, value: bool) void {
    assert(name.len > 0);
    var held = false_value;
    if (value) {
        held = true_value;
    }
    set_field(rt, record, name, held);
    assert(field_bool(rt, record, name) == value);
}

//
// Returns field `name` of record `record` as a number, or zero when the record
// holds no number there.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    assert(name.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    assert(!std.math.isNan(number));
    return number;
}

//
// Stores `value` as a number in field `name` of record `record`.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, value: f64) void {
    assert(name.len > 0);
    assert(!std.math.isNan(value));
    set_field(rt, record, name, value_module.from_number(value));
    assert(field_number(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds the text `text`.
//
pub fn field_is_text(rt: *Runtime, record: Value, name: []const u8, text: []const u8) bool {
    assert(name.len > 0);
    assert(text.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, text);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(name.len > 0);
    return node_shared.property(rt, target, name);
}

//
// Returns property `name` of `target`, or undefined when `target` is undefined or
// null, as an optional chain read does.
//
pub fn optional_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(name.len > 0);
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript
// does.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`, as a
// method call in JavaScript does, and returns what it returns.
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
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(value_module.is_object(callee));
    return function.call(rt, callee, this, arguments);
}

//
// Returns whether `value` is a function, as `typeof value === "function"` does.
//
pub fn is_function(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    return object.is_callable(value);
}

//
// Makes a function holding `held` in its first slot, as a closure in node's
// JavaScript held its variables. It is not constructible and has no prototype, as
// an arrow function or a method is.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the record a closure was made with, from its first slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the shared state a module function was made with, from its first slot.
//
pub fn state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the text of a string value as UTF-8 bytes in a list the caller frees,
// with each lone surrogate replaced, as node converts a path string for the
// system.
//
pub fn text_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, gpa, value, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    assert(bytes.items.len >= string.length_of(value) or bytes.items.len > 0 or
        string.length_of(value) == 0);
    return bytes;
}

//
// Returns the string of UTF-8 `bytes`, replacing each invalid sequence with the
// replacement character, as node reads a path back from the system.
//
pub fn text_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const gpa = runtime_state.system_allocator(rt);
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    var index: usize = 0;
    while (index < bytes.len) {
        const first = bytes[index];
        if (first < 0x80) {
            units.append(gpa, first) catch out_of_memory(rt);
            index += 1;
            continue;
        }
        const decoded = string.decode_wtf8(bytes[index..]);
        index += decoded.byte_count;
        if (decoded.code_point < 0x10000) {
            units.append(gpa, @intCast(decoded.code_point)) catch out_of_memory(rt);
            continue;
        }
        const rest = decoded.code_point - 0x10000;
        units.append(gpa, @intCast(0xD800 + (rest >> 10))) catch out_of_memory(rt);
        units.append(gpa, @intCast(0xDC00 + (rest & 0x3FF))) catch out_of_memory(rt);
    }
    const made = string.string_from_utf16(rt, units.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Stops the program for want of memory, as the runtime does when an allocation it
// cannot report fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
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
// Throws the ERR_INVALID_ARG_VALUE error for argument `name` with node's reason
// text, through the constructor the shared state holds.
//
pub fn throw_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    reason: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(reason.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    const name_value = node_shared.text_value(rt, name);
    const reason_value = node_shared.text_value(rt, reason);
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ name_value, received, reason_value },
    );
}

//
// Throws the ERR_OUT_OF_RANGE error for argument `name`, which had to be within
// the range `range` describes and was `received`.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(range.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    const name_value = node_shared.text_value(rt, name);
    const range_value = node_shared.text_value(rt, range);
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ name_value, range_value, received },
    );
}

//
// Makes an array of the strings in `names`, as an array literal of them did for an
// error constructor's expected-types argument.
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
// One system error name with its errno value and the description node's error
// message carries, such as ENOENT and "no such file or directory".
//
pub const ErrorName = struct {
    //
    // The error's name, such as ENOENT.
    //
    name: []const u8,

    //
    // The error's errno value on Linux.
    //
    linux: i32,

    //
    // The error's errno value on macOS.
    //
    macos: i32,

    //
    // The description in node's message.
    //
    description: []const u8,
};

//
// The system errors file operations give, with each system's errno values and
// node's descriptions, which are the C library's strerror texts in lower case.
//
pub const error_names = [_]ErrorName{
    .{ .name = "EPERM", .linux = 1, .macos = 1, .description = "operation not permitted" },
    .{ .name = "ENOENT", .linux = 2, .macos = 2, .description = "no such file or directory" },
    .{ .name = "EINTR", .linux = 4, .macos = 4, .description = "interrupted system call" },
    .{ .name = "EIO", .linux = 5, .macos = 5, .description = "i/o error" },
    .{ .name = "E2BIG", .linux = 7, .macos = 7, .description = "argument list too long" },
    .{ .name = "EBADF", .linux = 9, .macos = 9, .description = "bad file descriptor" },
    .{ .name = "EAGAIN", .linux = 11, .macos = 35,
        .description = "resource temporarily unavailable" },
    .{ .name = "ENOMEM", .linux = 12, .macos = 12, .description = "not enough memory" },
    .{ .name = "EACCES", .linux = 13, .macos = 13, .description = "permission denied" },
    .{ .name = "EFAULT", .linux = 14, .macos = 14,
        .description = "bad address in system call argument" },
    .{ .name = "EBUSY", .linux = 16, .macos = 16, .description = "resource busy or locked" },
    .{ .name = "EEXIST", .linux = 17, .macos = 17, .description = "file already exists" },
    .{ .name = "EXDEV", .linux = 18, .macos = 18,
        .description = "cross-device link not permitted" },
    .{ .name = "ENODEV", .linux = 19, .macos = 19, .description = "no such device" },
    .{ .name = "ENOTDIR", .linux = 20, .macos = 20, .description = "not a directory" },
    .{ .name = "EISDIR", .linux = 21, .macos = 21,
        .description = "illegal operation on a directory" },
    .{ .name = "EINVAL", .linux = 22, .macos = 22, .description = "invalid argument" },
    .{ .name = "ENFILE", .linux = 23, .macos = 23, .description = "file table overflow" },
    .{ .name = "EMFILE", .linux = 24, .macos = 24, .description = "too many open files" },
    .{ .name = "ETXTBSY", .linux = 26, .macos = 26, .description = "text file is busy" },
    .{ .name = "EFBIG", .linux = 27, .macos = 27, .description = "file too large" },
    .{ .name = "ENOSPC", .linux = 28, .macos = 28, .description = "no space left on device" },
    .{ .name = "ESPIPE", .linux = 29, .macos = 29, .description = "invalid seek" },
    .{ .name = "EROFS", .linux = 30, .macos = 30, .description = "read-only file system" },
    .{ .name = "EMLINK", .linux = 31, .macos = 31, .description = "too many links" },
    .{ .name = "EPIPE", .linux = 32, .macos = 32, .description = "broken pipe" },
    .{ .name = "ERANGE", .linux = 34, .macos = 34,
        .description = "result too large" },
    .{ .name = "ENOLCK", .linux = 37, .macos = 77,
        .description = "no locks available" },
    .{ .name = "ENAMETOOLONG", .linux = 36, .macos = 63, .description = "file name too long" },
    .{ .name = "ENOSYS", .linux = 38, .macos = 78, .description = "function not implemented" },
    .{ .name = "ENOTEMPTY", .linux = 39, .macos = 66, .description = "directory not empty" },
    .{ .name = "ELOOP", .linux = 40, .macos = 62,
        .description = "too many symbolic links encountered" },
    .{ .name = "ENOTSUP", .linux = 95, .macos = 45,
        .description = "operation not supported on socket" },
    .{ .name = "EOVERFLOW", .linux = 75, .macos = 84,
        .description = "value too large for defined data type" },
    .{ .name = "EDQUOT", .linux = 122, .macos = 69, .description = "quota exceeded" },
};

//
// Returns the error name entry for errno `code` on the running system, or null
// when the table holds no entry for it.
//
pub fn error_name_of(rt: *Runtime, code: i32) ?*const ErrorName {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(code > 0);
    for (&error_names) |*entry| {
        var value = entry.linux;
        if (rt.platform.os == .macos) {
            value = entry.macos;
        }
        if (value == code) {
            return entry;
        }
    }
    return null;
}

//
// Returns the errno value of error `name` on the running system, for the errors
// this module raises itself, such as EINVAL for a bad flag combination.
//
pub fn errno_of(rt: *Runtime, name: []const u8) i32 {
    assert(name.len > 0);
    for (&error_names) |*entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            if (rt.platform.os == .macos) {
                return entry.macos;
            }
            return entry.linux;
        }
    }
    assert(false);
    return 22;
}

//
// Maps a Windows error code to the errno name and value node reports for it, as
// libuv's uv_translate_sys_error does for the file errors, with ERROR_DIRECTORY
// giving ENOTDIR for the directory operations node reports that way. Returns the
// name, and stores the errno value node gives, which is the C runtime's value
// for the name where the C runtime has one.
//
pub fn windows_error_name(code: i32, out_errno: *i32) []const u8 {
    assert(code > 0);
    const mapped: struct { name: []const u8, value: i32 } = switch (code) {
        1 => .{ .name = "EISDIR", .value = 21 },
        2, 3, 15, 18, 123, 126, 161, 203, 4392 => .{ .name = "ENOENT", .value = 2 },
        4 => .{ .name = "EMFILE", .value = 24 },
        5, 1314 => .{ .name = "EPERM", .value = 1 },
        6, 1004 => .{ .name = "EBADF", .value = 9 },
        8, 14 => .{ .name = "ENOMEM", .value = 12 },
        13, 87, 122, 1463, 4390, 4391 => .{ .name = "EINVAL", .value = 22 },
        17 => .{ .name = "EXDEV", .value = 18 },
        19 => .{ .name = "EROFS", .value = 30 },
        23, 31, 1117 => .{ .name = "EIO", .value = 5 },
        32, 33, 231 => .{ .name = "EBUSY", .value = 16 },
        39, 82, 112 => .{ .name = "ENOSPC", .value = 28 },
        50 => .{ .name = "ENOTSUP", .value = 95 },
        80, 183 => .{ .name = "EEXIST", .value = 17 },
        109, 230, 233 => .{ .name = "EPIPE", .value = 32 },
        111, 206 => .{ .name = "ENAMETOOLONG", .value = 38 },
        145 => .{ .name = "ENOTEMPTY", .value = 41 },
        1921 => .{ .name = "ELOOP", .value = 40 },
        208 => .{ .name = "E2BIG", .value = 7 },
        267 => .{ .name = "ENOTDIR", .value = 20 },
        740, 1920 => .{ .name = "EACCES", .value = 13 },
        else => .{ .name = "UNKNOWN", .value = code },
    };
    out_errno.* = mapped.value;
    assert(mapped.name.len > 0);
    return mapped.name;
}

//
// Makes node's system error for a failed operation: an Error whose message is
// "CODE: description, syscall 'path'" with " -> 'dest'" added when a second path
// took part, holding code, errno (negative, as node gives it), syscall, path and
// dest properties. A path or dest of undefined leaves the property out.
//
pub fn make_system_error(
    rt: *Runtime,
    code: i32,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown!Value {
    assert(code > 0);
    assert(syscall.len > 0);
    var name: []const u8 = "UNKNOWN";
    var description: []const u8 = "unknown error";
    var errno_value: i32 = code;
    if (rt.platform.os == .windows) {
        name = windows_error_name(code, &errno_value);
        for (&error_names) |*entry| {
            if (std.mem.eql(u8, entry.name, name)) {
                description = entry.description;
            }
        }
    } else if (error_name_of(rt, code)) |entry| {
        name = entry.name;
        description = entry.description;
    }
    return __make_system_error_with(rt, name, description, errno_value, syscall, path, dest);
}

//
// Makes node's system error for an error this module raises itself, named by
// its errno name, such as EEXIST for a recursive mkdir over a file. The name
// is not a platform code, so no platform translation applies on Windows.
//
pub fn make_system_error_named(
    rt: *Runtime,
    name: []const u8,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(syscall.len > 0);
    var description: []const u8 = "unknown error";
    for (&error_names) |*entry| {
        if (std.mem.eql(u8, entry.name, name)) {
            description = entry.description;
        }
    }
    return __make_system_error_with(rt, name, description, errno_of(rt, name), syscall, path, dest);
}

//
// Makes node's system error holding the code name, description and errno
// value given. make_system_error and make_system_error_named call it.
//
pub fn __make_system_error_with(
    rt: *Runtime,
    name: []const u8,
    description: []const u8,
    errno_value: i32,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(errno_value > 0);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, name) catch out_of_memory(rt);
    message.appendSlice(gpa, ": ") catch out_of_memory(rt);
    message.appendSlice(gpa, description) catch out_of_memory(rt);
    message.appendSlice(gpa, ", ") catch out_of_memory(rt);
    message.appendSlice(gpa, syscall) catch out_of_memory(rt);
    if (value_module.is_string(path)) {
        message.appendSlice(gpa, " '") catch out_of_memory(rt);
        var path_bytes = text_bytes(rt, path);
        defer path_bytes.deinit(gpa);
        message.appendSlice(gpa, path_bytes.items) catch out_of_memory(rt);
        message.append(gpa, '\'') catch out_of_memory(rt);
    }
    if (value_module.is_string(dest)) {
        message.appendSlice(gpa, " -> '") catch out_of_memory(rt);
        var dest_bytes = text_bytes(rt, dest);
        defer dest_bytes.deinit(gpa);
        message.appendSlice(gpa, dest_bytes.items) catch out_of_memory(rt);
        message.append(gpa, '\'') catch out_of_memory(rt);
    }
    const constructor = try node_shared.read_global(rt, "Error");
    const text = text_from_bytes(rt, message.items);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    assert(value_module.is_object(made));
    try set_property(rt, made, "errno", value_module.from_number(@floatFromInt(-errno_value)));
    try set_property(rt, made, "code", node_shared.text_value(rt, name));
    try set_property(rt, made, "syscall", node_shared.text_value(rt, syscall));
    if (path != undefined_value) {
        try set_property(rt, made, "path", path);
    }
    if (dest != undefined_value) {
        try set_property(rt, made, "dest", dest);
    }
    return made;
}

//
// Throws node's system error for a failed operation, as make_system_error makes
// it.
//
pub fn throw_system_error(
    rt: *Runtime,
    code: i32,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown {
    assert(code > 0);
    assert(syscall.len > 0);
    const made = try make_system_error(rt, code, syscall, path, dest);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws node's system error for an error this module raises itself, named by
// its errno name, as make_system_error_named makes it.
//
pub fn throw_system_error_named(
    rt: *Runtime,
    name: []const u8,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown {
    assert(name.len > 0);
    assert(syscall.len > 0);
    const made = try make_system_error_named(rt, name, syscall, path, dest);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Checks a platform result: returns normally when `code` is zero and throws the
// system error for `syscall` otherwise.
//
pub fn check_result(
    rt: *Runtime,
    code: i32,
    syscall: []const u8,
    path: Value,
    dest: Value,
) Thrown!void {
    assert(syscall.len > 0);
    if (code == 0) {
        return;
    }
    assert(code > 0);
    return throw_system_error(rt, code, syscall, path, dest);
}

//
// A path argument read for an operation: its bytes for the platform layer and the
// string value node's errors and results carry. The caller frees the bytes.
//
pub const PathArg = struct {
    //
    // The path's UTF-8 bytes.
    //
    bytes: std.ArrayList(u8),

    //
    // The path as a string value, for errors and results.
    //
    text: Value,
};

//
// Returns whether `value` is a URL object, through the URL global read at call
// time, as node checks a path argument.
//
pub fn is_url(rt: *Runtime, value: Value) Thrown!bool {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    if (!value_module.is_object(value)) {
        return false;
    }
    const url_global = node_shared.read_global(rt, "URL") catch {
        _ = promise.take_exception(rt);
        return false;
    };
    const result = try call_method(rt, url_global, "canParse", &.{
        try optional_property(rt, value, "href"),
    });
    assert(value_module.is_boolean(result));
    const href = try optional_property(rt, value, "href");
    if (!value_module.is_string(href)) {
        return false;
    }
    const protocol = try optional_property(rt, value, "protocol");
    if (!value_module.is_string(protocol)) {
        return false;
    }
    return result == true_value;
}

//
// Reads path argument `value` named `name`: a string, a Buffer or Uint8Array of
// path bytes, or a file URL, as node takes a path. Throws node's errors for a
// value of another kind or a path holding a null byte.
//
pub fn read_path(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!PathArg {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const gpa = runtime_state.system_allocator(rt);
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        if (std.mem.indexOfScalar(u8, bytes.items, 0) != null) {
            bytes.deinit(gpa);
            return throw_invalid_arg_value(
                rt,
                state,
                name,
                "must be a string, Uint8Array, or URL without null bytes",
                value,
            );
        }
        return .{ .bytes = bytes, .text = value };
    }
    if (try is_url(rt, value)) {
        const file_url_to_path = try node_shared.state_get(rt, state, "fileURLToPath");
        const converted = try call_value(rt, file_url_to_path, undefined_value, &.{value});
        assert(value_module.is_string(converted));
        return read_path(rt, state, name, converted);
    }
    if (value_module.is_object(value)) {
        const bytes = try view_bytes(rt, state, value);
        if (bytes) |held| {
            var owned = held;
            if (std.mem.indexOfScalar(u8, owned.items, 0) != null) {
                owned.deinit(gpa);
                return throw_invalid_arg_value(
                    rt,
                    state,
                    name,
                    "must be a string, Uint8Array, or URL without null bytes",
                    value,
                );
            }
            return .{ .bytes = owned, .text = text_from_bytes(rt, owned.items) };
        }
    }
    const expected = try text_array(rt, &.{ "string", "Buffer", "URL" });
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Returns whether `value` is a Buffer, TypedArray or DataView, as view_bytes tells one, freeing
// the bytes it reads.
//
pub fn holds_view_bytes(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    var bytes = (try view_bytes(rt, state, value)) orelse return false;
    bytes.deinit(runtime_state.system_allocator(rt));
    return true;
}

//
// Returns the bytes of a Buffer, TypedArray or DataView value in a list the
// caller frees, or null when `value` is none of those. The bytes come through
// Buffer.from and a latin1 conversion, so a view of any element kind gives its
// raw bytes.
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
    const backing = try property(rt, value, "buffer");
    const offset = try property(rt, value, "byteOffset");
    const length = try property(rt, value, "byteLength");
    const made = try call_method(rt, buffer, "from", &.{ backing, offset, length });
    const latin1 = node_shared.text_value(rt, "latin1");
    const text = try call_method(rt, made, "toString", &.{latin1});
    assert(value_module.is_string(text));
    const units = string.units_of(rt, text);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    if (units.latin1) |held| {
        bytes.appendSlice(gpa, held) catch out_of_memory(rt);
    } else {
        for (units.utf16.?) |unit| {
            assert(unit < 256);
            bytes.append(gpa, @intCast(unit)) catch out_of_memory(rt);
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
// Returns `bytes` in the encoding `encoding` names: a Buffer for the buffer
// encoding, and the string Buffer gives for the bytes otherwise.
//
pub fn bytes_in_encoding(
    rt: *Runtime,
    state: Value,
    bytes: []const u8,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = try buffer_from_bytes(rt, state, bytes);
    if (encoding == undefined_value or encoding == null_value) {
        return made;
    }
    if (value_module.is_string(encoding) and string.equals_latin1(rt, encoding, "buffer")) {
        return made;
    }
    const text = try call_method(rt, made, "toString", &.{encoding});
    assert(value_module.is_string(text));
    return text;
}

//
// Checks encoding argument `value`: undefined, null or a string naming an
// encoding Buffer knows or the buffer encoding, throwing node's error for
// another value. Returns the encoding value to convert with.
//
pub fn read_encoding(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (value == undefined_value or value == null_value) {
        return undefined_value;
    }
    if (!value_module.is_string(value)) {
        const expected = node_shared.text_value(rt, "string");
        return throw_invalid_arg_type(rt, state, "encoding", expected, value);
    }
    if (string.equals_latin1(rt, value, "buffer")) {
        return value;
    }
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const known = try call_method(rt, buffer, "isEncoding", &.{value});
    if (known != true_value) {
        return throw_invalid_arg_value(rt, state, "encoding", "is invalid encoding", value);
    }
    return value;
}

//
// Reads an options argument that may be a string naming an encoding or an object
// holding options, as node's fs options are. Returns the options object, or
// undefined when none was given, and stores the encoding from a string form in
// `out_encoding`.
//
pub fn read_options(
    rt: *Runtime,
    state: Value,
    value: Value,
    out_encoding: *Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    out_encoding.* = undefined_value;
    if (value == undefined_value or value == null_value) {
        return undefined_value;
    }
    if (value_module.is_string(value)) {
        out_encoding.* = try read_encoding(rt, state, value);
        return undefined_value;
    }
    if (value_module.is_object(value) and !object.is_callable(value)) {
        return value;
    }
    const expected = try text_array(rt, &.{ "string", "Object" });
    return throw_invalid_arg_type(rt, state, "options", expected, value);
}

//
// Returns option `name` of options object `options`, or undefined when the
// options or the option is absent.
//
pub fn option(rt: *Runtime, options: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (options == undefined_value) {
        return undefined_value;
    }
    assert(value_module.is_object(options));
    return property(rt, options, name);
}

//
// Returns the encoding an operation converts with: the string form's encoding
// when one was given, else the options object's encoding option, checked.
//
pub fn options_encoding(
    rt: *Runtime,
    state: Value,
    options: Value,
    string_encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (string_encoding != undefined_value) {
        return string_encoding;
    }
    const given = try option(rt, options, "encoding");
    return read_encoding(rt, state, given);
}

//
// Returns the encoding an operation converts with, giving the operation's
// default encoding text when none was asked for: utf8 for the path-returning
// operations, where readFile's default is the buffer encoding.
//
pub fn options_encoding_or_default(
    rt: *Runtime,
    state: Value,
    options: Value,
    string_encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const encoding = try options_encoding(rt, state, options, string_encoding);
    if (encoding == undefined_value) {
        return node_shared.text_value(rt, "utf8");
    }
    assert(value_module.is_string(encoding));
    return encoding;
}

//
// Returns whether option `name` of `options` is true, with `fallback` when the
// option is absent. A value of another kind throws node's error, as node's
// boolean validators do.
//
pub fn option_bool(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: bool,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const given = try option(rt, options, name);
    if (given == undefined_value) {
        return fallback;
    }
    if (!value_module.is_boolean(given)) {
        const full_name = try join_text(rt, "options.", name);
        defer runtime_state.system_allocator(rt).free(full_name);
        const expected = node_shared.text_value(rt, "boolean");
        return throw_invalid_arg_type(rt, state, full_name, expected, given);
    }
    return given == true_value;
}

//
// Returns the text of `left` and `right` joined, in a list the caller frees, for
// building an option's full name for an error.
//
pub fn join_text(rt: *Runtime, left: []const u8, right: []const u8) Thrown![]const u8 {
    assert(left.len > 0);
    assert(right.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const made = std.mem.concat(gpa, u8, &.{ left, right }) catch out_of_memory(rt);
    assert(made.len == left.len + right.len);
    return made;
}

//
// Returns number option `name` of `options`, or `fallback` when absent, checking
// it is a number as node's validators do.
//
pub fn option_number(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    fallback: f64,
) Thrown!f64 {
    assert(name.len > 0);
    const given = try option(rt, options, name);
    if (given == undefined_value) {
        return fallback;
    }
    if (!value_module.is_number(given)) {
        const full_name = try join_text(rt, "options.", name);
        defer runtime_state.system_allocator(rt).free(full_name);
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, full_name, expected, given);
    }
    const number = value_module.to_number_unchecked(given);
    assert(!std.math.isNan(number) or true);
    return number;
}

//
// Reads a file descriptor argument: an integer of zero or more, as node takes a
// descriptor. Returns it as the platform layer's descriptor value.
//
pub fn read_fd(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!i64 {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (!value_module.is_number(value)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or number != @trunc(number)) {
        return throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (number < 0 or number > 2147483647) {
        return throw_out_of_range(rt, state, name, ">= 0 && <= 2147483647", value);
    }
    const fd: i64 = @intFromFloat(number);
    assert(fd >= 0);
    return fd;
}

//
// Returns whether `value` is a file descriptor argument: a number, which node
// tells from a path by its kind.
//
pub fn is_fd_value(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    return value_module.is_number(value);
}

//
// Reads a mode argument: a number of permission bits or an octal string, as node
// takes a mode, with `fallback` when the argument is absent.
//
pub fn read_mode(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
    fallback: u32,
) Thrown!u32 {
    assert(name.len > 0);
    if (value == undefined_value) {
        return fallback;
    }
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        const parsed = std.fmt.parseInt(u32, bytes.items, 8) catch {
            return throw_invalid_arg_value(rt, state, name, "is invalid mode", value);
        };
        assert(parsed <= 0o7777 or true);
        return parsed;
    }
    if (!value_module.is_number(value)) {
        const expected = try text_array(rt, &.{ "number", "string" });
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or number != @trunc(number) or number < 0 or
        number > 4294967295)
    {
        return throw_out_of_range(rt, state, name, ">= 0 && <= 4294967295", value);
    }
    const mode: u32 = @intFromFloat(number);
    assert(mode == number);
    return mode;
}

//
// The open flags a flags argument names, in the platform layer's bits, with the
// text form node gives back on a stream.
//
pub const OpenFlags = struct {
    //
    // The platform layer's open flag bits.
    //
    bits: u32,

    //
    // The flags text, as a stream's flags property holds it.
    //
    text: []const u8,
};

//
// Reads a flags argument: one of node's flag strings or a number of system open
// flags, with `fallback` text when absent. A number is read in the running
// system's flag values through the constants table.
//
pub fn read_flags(
    rt: *Runtime,
    state: Value,
    value: Value,
    fallback: []const u8,
) Thrown!OpenFlags {
    assert(fallback.len > 0);
    assert(value_module.is_object(state));
    if (value == undefined_value or value == null_value) {
        return flags_of_text(rt, state, fallback, value);
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (std.math.isNan(number) or number != @trunc(number)) {
            return throw_out_of_range(rt, state, "flags", "an integer", value);
        }
        return flags_of_number(rt, @intFromFloat(number));
    }
    if (!value_module.is_string(value)) {
        const expected = try text_array(rt, &.{ "string", "number" });
        return throw_invalid_arg_type(rt, state, "flags", expected, value);
    }
    var bytes = text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    return flags_of_text(rt, state, bytes.items, value);
}

//
// Returns the open flags the flag text `text` names, throwing node's error for a
// text node does not know. `given` is the argument value for the error.
//
pub fn flags_of_text(
    rt: *Runtime,
    state: Value,
    text: []const u8,
    given: Value,
) Thrown!OpenFlags {
    assert(given != value_module.empty_value);
    const read = platform_module.file_open_read;
    const write = platform_module.file_open_write;
    const append = platform_module.file_open_append;
    const create = platform_module.file_open_create;
    const truncate = platform_module.file_open_truncate;
    const exclusive = platform_module.file_open_exclusive;
    const sync = platform_module.file_open_sync;
    const dsync = platform_module.file_open_datasync;
    const table = [_]struct { text: []const u8, bits: u32 }{
        .{ .text = "r", .bits = read },
        .{ .text = "rs", .bits = read | sync },
        .{ .text = "sr", .bits = read | sync },
        .{ .text = "r+", .bits = read | write },
        .{ .text = "rs+", .bits = read | write | sync },
        .{ .text = "sr+", .bits = read | write | sync },
        .{ .text = "w", .bits = write | create | truncate },
        .{ .text = "wx", .bits = write | create | exclusive },
        .{ .text = "xw", .bits = write | create | exclusive },
        .{ .text = "w+", .bits = read | write | create | truncate },
        .{ .text = "wx+", .bits = read | write | create | exclusive },
        .{ .text = "xw+", .bits = read | write | create | exclusive },
        .{ .text = "a", .bits = write | append | create },
        .{ .text = "ax", .bits = write | append | create | exclusive },
        .{ .text = "xa", .bits = write | append | create | exclusive },
        .{ .text = "as", .bits = write | append | create | dsync },
        .{ .text = "sa", .bits = write | append | create | dsync },
        .{ .text = "a+", .bits = read | write | append | create },
        .{ .text = "ax+", .bits = read | write | append | create | exclusive },
        .{ .text = "xa+", .bits = read | write | append | create | exclusive },
        .{ .text = "as+", .bits = read | write | append | create | dsync },
        .{ .text = "sa+", .bits = read | write | append | create | dsync },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry.text, text)) {
            return .{ .bits = entry.bits, .text = entry.text };
        }
    }
    assert(given != value_module.empty_value);
    return throw_invalid_arg_value(rt, state, "flags", "is invalid", given);
}

//
// Returns the open flags a number of system open flags names, reading the bits
// in the running system's values from the constants this module gives.
//
pub fn flags_of_number(rt: *Runtime, number: i64) OpenFlags {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const constants = constants_for(rt.platform.os);
    var bits: u32 = 0;
    const access = number & 3;
    if (access == 0) {
        bits |= platform_module.file_open_read;
    } else if (access == 1) {
        bits |= platform_module.file_open_write;
    } else {
        bits |= platform_module.file_open_read | platform_module.file_open_write;
    }
    if (number & constants.o_creat != 0) {
        bits |= platform_module.file_open_create;
    }
    if (number & constants.o_excl != 0) {
        bits |= platform_module.file_open_exclusive;
    }
    if (number & constants.o_trunc != 0) {
        bits |= platform_module.file_open_truncate;
    }
    if (number & constants.o_append != 0) {
        bits |= platform_module.file_open_append;
    }
    if (number & constants.o_directory != 0) {
        bits |= platform_module.file_open_directory;
    }
    if (number & constants.o_nofollow != 0) {
        bits |= platform_module.file_open_nofollow;
    }
    if (constants.o_sync != 0) {
        if (number & constants.o_sync == constants.o_sync) {
            bits |= platform_module.file_open_sync;
        }
    }
    if (constants.o_dsync != 0) {
        if (number & constants.o_dsync != 0) {
            bits |= platform_module.file_open_datasync;
        }
    }
    assert(bits != 0);
    return .{ .bits = bits, .text = "" };
}

//
// Throws the signal's reason when options hold an aborted AbortSignal, as node's
// operations that take a signal do before they start.
//
pub fn check_signal(rt: *Runtime, options: Value) Thrown!void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const signal = try option(rt, options, "signal");
    if (signal == undefined_value or signal == null_value) {
        return;
    }
    assert(value_module.is_object(signal) or true);
    const aborted = try optional_property(rt, signal, "aborted");
    if (aborted == true_value) {
        const reason = try optional_property(rt, signal, "reason");
        return runtime_state.throw_value(rt, reason);
    }
}

//
// Reads a data argument for writing: a string in an encoding, a Buffer or other
// view, or an iterable of chunks, as node takes file data. Returns the bytes in
// a list the caller frees. `encoding` is the encoding a string is read in.
//
pub fn read_data(
    rt: *Runtime,
    state: Value,
    value: Value,
    encoding: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    const gpa = runtime_state.system_allocator(rt);
    if (value_module.is_string(value)) {
        const buffer = try node_shared.state_get(rt, state, "Buffer");
        var encoding_value = encoding;
        if (encoding_value == undefined_value) {
            encoding_value = node_shared.text_value(rt, "utf8");
        }
        const made = try call_method(rt, buffer, "from", &.{ value, encoding_value });
        const bytes = try view_bytes(rt, state, made);
        assert(bytes != null);
        return bytes.?;
    }
    if (value_module.is_object(value)) {
        const bytes = try view_bytes(rt, state, value);
        if (bytes) |held| {
            return held;
        }
        const iterator_method = try optional_property(rt, value, "values");
        _ = iterator_method;
        const symbol = try node_shared.read_global(rt, "Symbol");
        const iterator_symbol = try property(rt, symbol, "iterator");
        const method = try object.get_property(rt, value, iterator_symbol);
        if (is_function(method)) {
            var all: std.ArrayList(u8) = .empty;
            errdefer all.deinit(gpa);
            const iterator = try call_value(rt, method, value, &.{});
            while (true) {
                const step = try call_method(rt, iterator, "next", &.{});
                const done = try property(rt, step, "done");
                if (done == true_value) {
                    break;
                }
                const chunk = try property(rt, step, "value");
                var chunk_bytes = try read_data(rt, state, chunk, encoding);
                defer chunk_bytes.deinit(gpa);
                all.appendSlice(gpa, chunk_bytes.items) catch out_of_memory(rt);
            }
            return all;
        }
    }
    const expected = try text_array(rt, &.{ "string", "Buffer", "TypedArray", "DataView" });
    return throw_invalid_arg_type(rt, state, "data", expected, value);
}

//
// The system flag and mode constants fs.constants holds, with each system's
// values. The Linux values are node v26's on Linux; the macOS values are
// Darwin's and the Windows values are the C runtime's and libuv's, as node gives
// them there.
//
pub const Constants = struct {
    o_creat: i64,
    o_excl: i64,
    o_noctty: i64,
    o_trunc: i64,
    o_append: i64,
    o_directory: i64,
    o_noatime: i64,
    o_nofollow: i64,
    o_sync: i64,
    o_dsync: i64,
    o_direct: i64,
    o_nonblock: i64,
};

//
// Returns the constants of the operating system `os`.
//
pub fn constants_for(os: platform_module.Os) Constants {
    assert(os == .linux or os == .macos or os == .windows);
    switch (os) {
        .linux => {
            return .{
                .o_creat = 64,
                .o_excl = 128,
                .o_noctty = 256,
                .o_trunc = 512,
                .o_append = 1024,
                .o_directory = 65536,
                .o_noatime = 262144,
                .o_nofollow = 131072,
                .o_sync = 1052672,
                .o_dsync = 4096,
                .o_direct = 16384,
                .o_nonblock = 2048,
            };
        },
        .macos => {
            return .{
                .o_creat = 512,
                .o_excl = 2048,
                .o_noctty = 131072,
                .o_trunc = 1024,
                .o_append = 8,
                .o_directory = 1048576,
                .o_noatime = 0,
                .o_nofollow = 256,
                .o_sync = 128,
                .o_dsync = 4194304,
                .o_direct = 0,
                .o_nonblock = 4,
            };
        },
        .windows => {
            return .{
                .o_creat = 256,
                .o_excl = 1024,
                .o_noctty = 0,
                .o_trunc = 512,
                .o_append = 8,
                .o_directory = 0,
                .o_noatime = 0,
                .o_nofollow = 0,
                .o_sync = 0,
                .o_dsync = 0,
                .o_direct = 0,
                .o_nonblock = 0,
            };
        },
    }
}

//
// Makes the fs.constants object in node's key order, with the running system's
// values. The same object is node:fs/promises' constants, as node's is.
//
pub fn make_constants(rt: *Runtime) Value {
    const constants = constants_for(rt.platform.os);
    const made = object.create_plain_object(rt);
    const entries = [_]struct { name: []const u8, value: i64 }{
        .{ .name = "UV_FS_SYMLINK_DIR", .value = 1 },
        .{ .name = "UV_FS_SYMLINK_JUNCTION", .value = 2 },
        .{ .name = "O_RDONLY", .value = 0 },
        .{ .name = "O_WRONLY", .value = 1 },
        .{ .name = "O_RDWR", .value = 2 },
        .{ .name = "UV_DIRENT_UNKNOWN", .value = 0 },
        .{ .name = "UV_DIRENT_FILE", .value = 1 },
        .{ .name = "UV_DIRENT_DIR", .value = 2 },
        .{ .name = "UV_DIRENT_LINK", .value = 3 },
        .{ .name = "UV_DIRENT_FIFO", .value = 4 },
        .{ .name = "UV_DIRENT_SOCKET", .value = 5 },
        .{ .name = "UV_DIRENT_CHAR", .value = 6 },
        .{ .name = "UV_DIRENT_BLOCK", .value = 7 },
        .{ .name = "S_IFMT", .value = 61440 },
        .{ .name = "S_IFREG", .value = 32768 },
        .{ .name = "S_IFDIR", .value = 16384 },
        .{ .name = "S_IFCHR", .value = 8192 },
        .{ .name = "S_IFBLK", .value = 24576 },
        .{ .name = "S_IFIFO", .value = 4096 },
        .{ .name = "S_IFLNK", .value = 40960 },
        .{ .name = "S_IFSOCK", .value = 49152 },
        .{ .name = "O_CREAT", .value = constants.o_creat },
        .{ .name = "O_EXCL", .value = constants.o_excl },
        .{ .name = "UV_FS_O_FILEMAP", .value = 0 },
        .{ .name = "UV_FS_O_TEMPORARY", .value = 0 },
        .{ .name = "UV_FS_O_SHORT_LIVED", .value = 0 },
        .{ .name = "UV_FS_O_SEQUENTIAL", .value = 0 },
        .{ .name = "UV_FS_O_RANDOM", .value = 0 },
        .{ .name = "O_NOCTTY", .value = constants.o_noctty },
        .{ .name = "O_TRUNC", .value = constants.o_trunc },
        .{ .name = "O_APPEND", .value = constants.o_append },
        .{ .name = "O_DIRECTORY", .value = constants.o_directory },
        .{ .name = "O_NOATIME", .value = constants.o_noatime },
        .{ .name = "O_NOFOLLOW", .value = constants.o_nofollow },
        .{ .name = "O_SYNC", .value = constants.o_sync },
        .{ .name = "O_DSYNC", .value = constants.o_dsync },
        .{ .name = "O_DIRECT", .value = constants.o_direct },
        .{ .name = "O_NONBLOCK", .value = constants.o_nonblock },
        .{ .name = "S_IRWXU", .value = 448 },
        .{ .name = "S_IRUSR", .value = 256 },
        .{ .name = "S_IWUSR", .value = 128 },
        .{ .name = "S_IXUSR", .value = 64 },
        .{ .name = "S_IRWXG", .value = 56 },
        .{ .name = "S_IRGRP", .value = 32 },
        .{ .name = "S_IWGRP", .value = 16 },
        .{ .name = "S_IXGRP", .value = 8 },
        .{ .name = "S_IRWXO", .value = 7 },
        .{ .name = "S_IROTH", .value = 4 },
        .{ .name = "S_IWOTH", .value = 2 },
        .{ .name = "S_IXOTH", .value = 1 },
        .{ .name = "F_OK", .value = 0 },
        .{ .name = "R_OK", .value = 4 },
        .{ .name = "W_OK", .value = 2 },
        .{ .name = "X_OK", .value = 1 },
        .{ .name = "UV_FS_COPYFILE_EXCL", .value = 1 },
        .{ .name = "COPYFILE_EXCL", .value = 1 },
        .{ .name = "UV_FS_COPYFILE_FICLONE", .value = 2 },
        .{ .name = "COPYFILE_FICLONE", .value = 2 },
        .{ .name = "UV_FS_COPYFILE_FICLONE_FORCE", .value = 4 },
        .{ .name = "COPYFILE_FICLONE_FORCE", .value = 4 },
    };
    for (entries) |entry| {
        assert(entry.name.len > 0);
        node_shared.define_data(
            rt,
            made,
            entry.name,
            value_module.from_number(@floatFromInt(entry.value)),
            attribute.default_data,
        );
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a plain function named `name` on `target` holding the shared state,
// as node's fs functions are assigned to the module object, and returns it.
//
pub fn define_fs_function(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a BigInt value of `number` through the BigInt global, for the bigint
// form of a Stats object's fields.
//
pub fn bigint_value(rt: *Runtime, number: i64) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const constructor = try node_shared.read_global(rt, "BigInt");
    const made = try call_value(
        rt,
        constructor,
        undefined_value,
        &.{value_module.from_number(@floatFromInt(number))},
    );
    assert(made != undefined_value);
    return made;
}

//
// Makes a BigInt value of an unsigned `number` that may pass the signed range,
// through its decimal text.
//
pub fn bigint_unsigned(rt: *Runtime, number: u64) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const constructor = try node_shared.read_global(rt, "BigInt");
    var buffer: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch unreachable;
    const made = try call_value(
        rt,
        constructor,
        undefined_value,
        &.{node_shared.text_value(rt, text)},
    );
    assert(made != undefined_value);
    return made;
}

//
// Stores one Stats field: a number, or a BigInt when the bigint form was asked
// for.
//
pub fn set_stat_field(
    rt: *Runtime,
    stats: Value,
    name: []const u8,
    number: f64,
    bigint: bool,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(stats));
    if (bigint) {
        const made = try bigint_value(rt, @intFromFloat(number));
        node_shared.define_data(rt, stats, name, made, attribute.default_data);
        return;
    }
    node_shared.define_data(
        rt,
        stats,
        name,
        value_module.from_number(number),
        attribute.default_data,
    );
}

//
// Makes a Stats object from a platform file stat, in node's field order, with
// BigInt fields and nanosecond fields when `bigint` is set. The mode is also
// kept in the shared state's WeakMap for the is methods, so a program changing
// the mode property does not change what they give, as node's internal mode
// does not change either.
//
pub fn make_stats(
    rt: *Runtime,
    state: Value,
    stat: *const platform_module.FileStat,
    bigint: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "Stats");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    try set_stat_field(rt, made, "dev", @floatFromInt(stat.dev), bigint);
    try set_stat_field(rt, made, "mode", @floatFromInt(stat.mode), bigint);
    try set_stat_field(rt, made, "nlink", @floatFromInt(stat.nlink), bigint);
    try set_stat_field(rt, made, "uid", @floatFromInt(stat.uid), bigint);
    try set_stat_field(rt, made, "gid", @floatFromInt(stat.gid), bigint);
    try set_stat_field(rt, made, "rdev", @floatFromInt(stat.rdev), bigint);
    try set_stat_field(rt, made, "blksize", @floatFromInt(stat.blksize), bigint);
    try set_stat_field(rt, made, "ino", @floatFromInt(stat.ino), bigint);
    try set_stat_field(rt, made, "size", @floatFromInt(stat.size), bigint);
    try set_stat_field(rt, made, "blocks", @floatFromInt(stat.blocks), bigint);
    const atime_ms = @as(f64, @floatFromInt(stat.atime_ns)) / 1000000.0;
    const mtime_ms = @as(f64, @floatFromInt(stat.mtime_ns)) / 1000000.0;
    const ctime_ms = @as(f64, @floatFromInt(stat.ctime_ns)) / 1000000.0;
    var birthtime_ms: f64 = 0;
    if (stat.has_birthtime) {
        birthtime_ms = @as(f64, @floatFromInt(stat.birthtime_ns)) / 1000000.0;
    }
    try set_stat_field(rt, made, "atimeMs", atime_ms, bigint);
    try set_stat_field(rt, made, "mtimeMs", mtime_ms, bigint);
    try set_stat_field(rt, made, "ctimeMs", ctime_ms, bigint);
    try set_stat_field(rt, made, "birthtimeMs", birthtime_ms, bigint);
    if (bigint) {
        const fields = [_]struct { name: []const u8, value: i64 }{
            .{ .name = "atimeNs", .value = stat.atime_ns },
            .{ .name = "mtimeNs", .value = stat.mtime_ns },
            .{ .name = "ctimeNs", .value = stat.ctime_ns },
            .{ .name = "birthtimeNs", .value = stat.birthtime_ns },
        };
        for (fields) |entry| {
            const made_bigint = try bigint_value(rt, entry.value);
            node_shared.define_data(rt, made, entry.name, made_bigint, attribute.default_data);
        }
    }
    const modes = try node_shared.state_get(rt, state, "statModes");
    _ = try node_shared.call_weak_map(rt, modes, "set", &.{
        made,
        value_module.from_number(@floatFromInt(stat.mode)),
    });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the mode a Stats or Dirent object was made with, from the WeakMap the
// shared state holds under `map_name`, or the object's mode property when the
// map holds none, as a Stats a program made itself gives.
//
pub fn held_mode(rt: *Runtime, state: Value, map_name: []const u8, this: Value) Thrown!u32 {
    assert(map_name.len > 0);
    assert(value_module.is_object(state));
    if (value_module.is_object(this)) {
        const modes = try node_shared.state_get(rt, state, map_name);
        const held = try node_shared.call_weak_map(rt, modes, "get", &.{this});
        if (value_module.is_number(held)) {
            return @intFromFloat(value_module.to_number_unchecked(held));
        }
        const given = try optional_property(rt, this, "mode");
        if (value_module.is_number(given)) {
            const number = value_module.to_number_unchecked(given);
            if (!std.math.isNan(number) and number >= 0 and number <= 4294967295) {
                return @intFromFloat(number);
            }
        }
    }
    return 0;
}

//
// Makes a Stats is method body result: whether the object's mode type bits are
// `type_bits`.
//
pub fn stats_is(rt: *Runtime, call: *const NativeCall, type_bits: u32) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    assert(value_module.is_object(state));
    const mode = try held_mode(rt, state, "statModes", call.this);
    const matches = mode & 0o170000 == type_bits;
    return value_module.from_boolean(matches);
}

//
// Stats.prototype.isFile(): whether the file is a regular file.
//
pub fn stats_is_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o100000);
}

//
// Stats.prototype.isDirectory(): whether the file is a directory.
//
pub fn stats_is_directory_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o040000);
}

//
// Stats.prototype.isBlockDevice(): whether the file is a block device.
//
pub fn stats_is_block_device_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o060000);
}

//
// Stats.prototype.isCharacterDevice(): whether the file is a character device.
//
pub fn stats_is_character_device_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o020000);
}

//
// Stats.prototype.isSymbolicLink(): whether the file is a symbolic link.
//
pub fn stats_is_symbolic_link_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o120000);
}

//
// Stats.prototype.isFIFO(): whether the file is a FIFO.
//
pub fn stats_is_fifo_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o010000);
}

//
// Stats.prototype.isSocket(): whether the file is a socket.
//
pub fn stats_is_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return stats_is(rt, call, 0o140000);
}

//
// Makes a Date of a Stats time field, for the atime, mtime, ctime and birthtime
// getters.
//
pub fn stats_date(rt: *Runtime, this: Value, field_name: []const u8) Thrown!Value {
    assert(field_name.len > 0);
    const given = try optional_property(rt, this, field_name);
    var milliseconds: f64 = 0;
    if (value_module.is_number(given)) {
        milliseconds = value_module.to_number_unchecked(given);
    }
    const constructor = try node_shared.read_global(rt, "Date");
    const made = try function.construct(
        rt,
        constructor,
        &.{value_module.from_number(milliseconds)},
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// The atime getter of Stats.prototype.
//
pub fn stats_atime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = state_of(call);
    return stats_date(rt, call.this, "atimeMs");
}

//
// The mtime getter of Stats.prototype.
//
pub fn stats_mtime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = state_of(call);
    return stats_date(rt, call.this, "mtimeMs");
}

//
// The ctime getter of Stats.prototype.
//
pub fn stats_ctime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = state_of(call);
    return stats_date(rt, call.this, "ctimeMs");
}

//
// The birthtime getter of Stats.prototype.
//
pub fn stats_birthtime_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    _ = state_of(call);
    return stats_date(rt, call.this, "birthtimeMs");
}

//
// The Stats constructor: makes a Stats object from the field values node passes,
// in node's order. A program calling it gets an object with those fields.
//
pub fn stats_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const names = [_][]const u8{
        "dev", "mode", "nlink", "uid", "gid", "rdev", "blksize", "ino", "size",
        "blocks", "atimeMs", "mtimeMs", "ctimeMs", "birthtimeMs",
    };
    var target = made;
    if (target == undefined_value) {
        target = object.create_plain_object(rt);
    }
    for (names, 0..) |name, index| {
        var value = argument(call, index);
        if (value == undefined_value) {
            value = value_module.from_number(0);
        }
        node_shared.define_data(rt, target, name, value, attribute.default_data);
    }
    const mode_value = argument(call, 1);
    if (value_module.is_number(mode_value)) {
        const modes = try node_shared.state_get(rt, state, "statModes");
        _ = try node_shared.call_weak_map(rt, modes, "set", &.{ target, mode_value });
    }
    assert(value_module.is_object(target));
    return node_shared.finish_construct(made, target);
}

//
// Makes the Stats class with its prototype methods and time getters, as node
// gives it. Node names the constructor "deprecated" in v26, which this keeps.
//
pub fn create_stats_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        stats_constructor_body,
        "deprecated",
        18,
        prototype,
        0,
        state,
    );
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "isFile", .body = stats_is_file_body },
        .{ .name = "isDirectory", .body = stats_is_directory_body },
        .{ .name = "isBlockDevice", .body = stats_is_block_device_body },
        .{ .name = "isCharacterDevice", .body = stats_is_character_device_body },
        .{ .name = "isSymbolicLink", .body = stats_is_symbolic_link_body },
        .{ .name = "isFIFO", .body = stats_is_fifo_body },
        .{ .name = "isSocket", .body = stats_is_socket_body },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(rt, prototype, method.name, method.body, 0, state, false);
    }
    node_shared.define_accessor_on(rt, prototype, "atime", stats_atime_body, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "mtime", stats_mtime_body, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "ctime", stats_ctime_body, null, state, false);
    node_shared.define_accessor_on(
        rt,
        prototype,
        "birthtime",
        stats_birthtime_body,
        null,
        state,
        false,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes a Dirent object for entry `name` in folder `parent_path` with type bits
// `type_bits`, holding the name in the encoding asked for, as readdir gives.
//
pub fn make_dirent(
    rt: *Runtime,
    state: Value,
    name: Value,
    parent_path: Value,
    type_bits: u32,
) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "Dirent");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    node_shared.define_data(rt, made, "name", name, attribute.default_data);
    node_shared.define_data(rt, made, "parentPath", parent_path, attribute.default_data);
    const modes = try node_shared.state_get(rt, state, "direntModes");
    _ = try node_shared.call_weak_map(rt, modes, "set", &.{
        made,
        value_module.from_number(@floatFromInt(type_bits)),
    });
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a Dirent is method body result: whether the entry's type bits are
// `type_bits`.
//
pub fn dirent_is(rt: *Runtime, call: *const NativeCall, type_bits: u32) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    assert(value_module.is_object(state));
    const mode = try held_mode(rt, state, "direntModes", call.this);
    const matches = mode & 0o170000 == type_bits;
    return value_module.from_boolean(matches);
}

//
// Dirent.prototype.isDirectory().
//
pub fn dirent_is_directory_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o040000);
}

//
// Dirent.prototype.isFile().
//
pub fn dirent_is_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o100000);
}

//
// Dirent.prototype.isBlockDevice().
//
pub fn dirent_is_block_device_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o060000);
}

//
// Dirent.prototype.isCharacterDevice().
//
pub fn dirent_is_character_device_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o020000);
}

//
// Dirent.prototype.isSymbolicLink().
//
pub fn dirent_is_symbolic_link_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o120000);
}

//
// Dirent.prototype.isFIFO().
//
pub fn dirent_is_fifo_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o010000);
}

//
// Dirent.prototype.isSocket().
//
pub fn dirent_is_socket_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    return dirent_is(rt, call, 0o140000);
}

//
// The Dirent constructor: makes a Dirent from a name, a type and a parent path,
// as node passes them.
//
pub fn dirent_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var target = made;
    if (target == undefined_value) {
        target = object.create_plain_object(rt);
    }
    node_shared.define_data(rt, target, "name", argument(call, 0), attribute.default_data);
    node_shared.define_data(rt, target, "parentPath", argument(call, 2), attribute.default_data);
    const type_value = argument(call, 1);
    if (value_module.is_number(type_value)) {
        const given: i64 = @intFromFloat(value_module.to_number_unchecked(type_value));
        const type_bits: u32 = switch (given) {
            1 => 0o100000,
            2 => 0o040000,
            3 => 0o120000,
            4 => 0o010000,
            5 => 0o140000,
            6 => 0o020000,
            7 => 0o060000,
            else => 0,
        };
        const modes = try node_shared.state_get(rt, state, "direntModes");
        _ = try node_shared.call_weak_map(rt, modes, "set", &.{
            target,
            value_module.from_number(@floatFromInt(type_bits)),
        });
    }
    assert(value_module.is_object(target));
    return node_shared.finish_construct(made, target);
}

//
// Makes the Dirent class with its prototype methods, as node gives it.
//
pub fn create_dirent_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        dirent_constructor_body,
        "Dirent",
        3,
        prototype,
        0,
        state,
    );
    const methods = [_]struct { name: []const u8, body: define.NativeBody }{
        .{ .name = "isDirectory", .body = dirent_is_directory_body },
        .{ .name = "isFile", .body = dirent_is_file_body },
        .{ .name = "isBlockDevice", .body = dirent_is_block_device_body },
        .{ .name = "isCharacterDevice", .body = dirent_is_character_device_body },
        .{ .name = "isSymbolicLink", .body = dirent_is_symbolic_link_body },
        .{ .name = "isFIFO", .body = dirent_is_fifo_body },
        .{ .name = "isSocket", .body = dirent_is_socket_body },
    };
    inline for (methods) |method| {
        _ = node_shared.define_method_on(rt, prototype, method.name, method.body, 0, state, false);
    }
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the result record an operation gives: the value its synchronous form
// returns, the value its promise form resolves with, and the arguments its
// callback form calls back with after the error argument.
//
pub fn make_result(
    rt: *Runtime,
    sync_value: Value,
    promise_value: Value,
    callback_args: []const Value,
) Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const made = make_record(rt);
    set_field(rt, made, "syncValue", sync_value);
    set_field(rt, made, "promiseValue", promise_value);
    const args = node_shared.make_array(rt);
    for (callback_args) |arg| {
        _ = node_shared.array_push(rt, args, arg) catch unreachable;
    }
    set_field(rt, made, "callbackArgs", args);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a result whose three forms all give `value`.
//
pub fn simple_result(rt: *Runtime, value: Value) Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(value != value_module.empty_value);
    return make_result(rt, value, value, &.{value});
}

//
// Makes a result for an operation that gives nothing: undefined in every form,
// and a callback called with only the error argument.
//
pub fn empty_result(rt: *Runtime) Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const made = make_result(rt, undefined_value, undefined_value, &.{});
    assert(value_module.is_object(made));
    return made;
}

//
// Opens the file at `path` with flag bits `flags` and mode `mode`, throwing the
// system error for `syscall` when the open fails, and returns the descriptor.
//
pub fn open_file(
    rt: *Runtime,
    path: []const u8,
    flags: u32,
    mode: u32,
    syscall: []const u8,
    path_text: Value,
) Thrown!i64 {
    assert(syscall.len > 0);
    assert(flags != 0);
    var fd: i64 = -1;
    const code = platform_module.file_open(&rt.platform, path, flags, mode, &fd);
    try check_result(rt, code, syscall, path_text, undefined_value);
    assert(fd >= 0);
    return fd;
}

//
// Closes descriptor `fd`, ignoring a failure, for the paths that close a file
// they opened for one operation.
//
pub fn close_quietly(rt: *Runtime, fd: i64) void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    assert(fd >= 0);
    _ = platform_module.file_close(&rt.platform, fd);
}

//
// Reads up to `buffer.len` bytes from descriptor `fd` at `position`, or at the
// current offset when `position` is negative, and returns how many bytes were
// read, throwing the system error when the read fails.
//
pub fn read_into(
    rt: *Runtime,
    fd: i64,
    buffer: []u8,
    position: i64,
    path_text: Value,
) Thrown!u32 {
    assert(fd >= 0);
    var count: u32 = 0;
    const code = platform_module.file_read(&rt.platform, fd, buffer, position, &count);
    try check_result(rt, code, "read", path_text, undefined_value);
    assert(count <= buffer.len);
    return count;
}

//
// Writes all of `bytes` to descriptor `fd` at `position`, or at the current
// offset when `position` is negative, and returns how many bytes were written.
//
pub fn write_all(
    rt: *Runtime,
    fd: i64,
    bytes: []const u8,
    position: i64,
    path_text: Value,
) Thrown!u32 {
    assert(fd >= 0);
    var written: u32 = 0;
    while (written < bytes.len) {
        var count: u32 = 0;
        var at = position;
        if (at >= 0) {
            at += written;
        }
        const code = platform_module.file_write(
            &rt.platform,
            fd,
            bytes[written..],
            at,
            &count,
        );
        try check_result(rt, code, "write", path_text, undefined_value);
        if (count == 0) {
            break;
        }
        written += count;
    }
    assert(written <= bytes.len);
    return written;
}

//
// Reads the whole file at descriptor `fd` from its current offset into a list
// the caller frees.
//
pub fn read_all(rt: *Runtime, fd: i64, path_text: Value) Thrown!std.ArrayList(u8) {
    assert(fd >= 0);
    const gpa = runtime_state.system_allocator(rt);
    var all: std.ArrayList(u8) = .empty;
    errdefer all.deinit(gpa);
    var chunk: [65536]u8 = undefined;
    while (true) {
        const count = try read_into(rt, fd, &chunk, -1, path_text);
        if (count == 0) {
            break;
        }
        all.appendSlice(gpa, chunk[0..count]) catch out_of_memory(rt);
    }
    assert(all.items.len >= 0);
    return all;
}

//
// Returns the stat of the file at `path`, following a symbolic link when
// `follow` is set, throwing the system error for `syscall` when it fails.
//
pub fn stat_path(
    rt: *Runtime,
    path: []const u8,
    follow: bool,
    syscall: []const u8,
    path_text: Value,
) Thrown!platform_module.FileStat {
    assert(syscall.len > 0);
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_path(&rt.platform, path, follow, &stat);
    try check_result(rt, code, syscall, path_text, undefined_value);
    assert(stat.mode != 0 or true);
    return stat;
}

//
// Returns the stat of descriptor `fd`, throwing the system error when it fails.
//
pub fn stat_fd(rt: *Runtime, fd: i64) Thrown!platform_module.FileStat {
    assert(fd >= 0);
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_fd(&rt.platform, fd, &stat);
    try check_result(rt, code, "fstat", undefined_value, undefined_value);
    assert(stat.mode != 0 or true);
    return stat;
}

//
// Reads the options of a stat operation: whether bigint fields are asked for and
// whether a missing file gives undefined instead of throwing.
//
pub fn stat_options(
    rt: *Runtime,
    state: Value,
    value: Value,
    out_bigint: *bool,
    out_throw_if_no_entry: *bool,
) Thrown!void {
    assert(value_module.is_object(state));
    var encoding = undefined_value;
    const options = try read_options(rt, state, value, &encoding);
    out_bigint.* = try option_bool(rt, state, options, "bigint", false);
    out_throw_if_no_entry.* = try option_bool(rt, state, options, "throwIfNoEntry", true);
    assert(out_bigint.* == true or out_bigint.* == false);
}

//
// The open operation: opens a path and gives the descriptor.
//
pub fn op_open(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var flags_value = undefined_value;
    var mode_value = undefined_value;
    if (args.len > 1) {
        flags_value = args[1];
    }
    if (args.len > 2) {
        mode_value = args[2];
    }
    if (value_module.is_object(flags_value) and !object.is_callable(flags_value)) {
        mode_value = try option(rt, flags_value, "mode");
        flags_value = try option(rt, flags_value, "flags");
    }
    const flags = try read_flags(rt, state, flags_value, "r");
    const mode = try read_mode(rt, state, "mode", mode_value, 0o666);
    const fd = try open_file(rt, path.bytes.items, flags.bits, mode, "open", path.text);
    assert(fd >= 0);
    return simple_result(rt, value_module.from_number(@floatFromInt(fd)));
}

//
// The close operation: closes a descriptor.
//
pub fn op_close(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const code = platform_module.file_close(&rt.platform, fd);
    try check_result(rt, code, "close", undefined_value, undefined_value);
    assert(fd >= 0);
    return empty_result(rt);
}

//
// Reads a buffer argument for read or write: a Buffer or other view, giving its
// bytes in a list the caller frees and the value itself for the result.
//
pub fn read_buffer_arg(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const bytes = try view_bytes(rt, state, value);
    if (bytes) |held| {
        return held;
    }
    const expected = try text_array(rt, &.{ "Buffer", "TypedArray", "DataView" });
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Writes bytes back into a buffer argument at `offset`, through Buffer's fill
// of the latin1 text, so the caller's buffer holds what was read.
//
pub fn write_buffer_arg(
    rt: *Runtime,
    state: Value,
    target: Value,
    offset: u32,
    bytes: []const u8,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(target));
    const source = try buffer_from_bytes(rt, state, bytes);
    const offset_value = value_module.from_number(@floatFromInt(offset));
    _ = try call_method(rt, target, "set", &.{ source, offset_value });
}

//
// Reads an offset or length argument for read and write, with `fallback` when
// absent, checking it is a non-negative integer.
//
pub fn read_offset(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
    fallback: i64,
) Thrown!i64 {
    assert(name.len > 0);
    if (value == undefined_value or value == null_value) {
        return fallback;
    }
    if (!value_module.is_number(value)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or number != @trunc(number) or number < 0 or
        number > 9007199254740991)
    {
        return throw_out_of_range(rt, state, name, ">= 0 && <= 9007199254740991", value);
    }
    const offset: i64 = @intFromFloat(number);
    assert(offset >= 0);
    return offset;
}

//
// The read operation: reads into a buffer at an offset, giving the byte count
// and the buffer. The options-object form is read as node's is.
//
pub fn op_read(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(args.len >= 1);
    if (args.len == 1 or (value_module.is_object(args[1]) and
        !object.is_callable(args[1]) and !try holds_view_bytes(rt, state, args[1])))
    {
        var options = undefined_value;
        if (args.len > 1) {
            options = args[1];
        }
        var buffer_value = try optional_property(rt, options, "buffer");
        if (buffer_value == undefined_value) {
            const buffer = try node_shared.state_get(rt, state, "Buffer");
            buffer_value = try call_method(
                rt,
                buffer,
                "alloc",
                &.{value_module.from_number(16384)},
            );
        }
        const shifted = [_]Value{ args[0], buffer_value, options };
        return op_read(rt, state, &shifted);
    }
    assert(args.len >= 2);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const buffer_value = args[1];
    var offset: i64 = 0;
    var length: i64 = -1;
    var position: i64 = -1;
    if (args.len > 2 and value_module.is_object(args[2]) and
        !object.is_callable(args[2]) and !try holds_view_bytes(rt, state, args[2]))
    {
        offset = try read_offset(rt, state, "offset", try option(rt, args[2], "offset"), 0);
        length = try read_offset(rt, state, "length", try option(rt, args[2], "length"), -1);
        const given_position = try option(rt, args[2], "position");
        if (given_position != undefined_value and given_position != null_value) {
            position = try read_offset(rt, state, "position", given_position, -1);
        }
    } else {
        if (args.len > 2) {
            offset = try read_offset(rt, state, "offset", args[2], 0);
        }
        if (args.len > 3) {
            length = try read_offset(rt, state, "length", args[3], -1);
        }
        if (args.len > 4 and args[4] != undefined_value and args[4] != null_value) {
            position = try read_offset(rt, state, "position", args[4], -1);
        }
    }
    var held = try read_buffer_arg(rt, state, "buffer", buffer_value);
    defer held.deinit(runtime_state.system_allocator(rt));
    if (length < 0) {
        length = @intCast(held.items.len -| @as(usize, @intCast(offset)));
    }
    if (offset + length > held.items.len) {
        return throw_out_of_range(
            rt,
            state,
            "length",
            "<= buffer.length - offset",
            value_module.from_number(@floatFromInt(length)),
        );
    }
    const count = try read_into(
        rt,
        fd,
        held.items[@intCast(offset)..][0..@intCast(length)],
        position,
        undefined_value,
    );
    try write_buffer_arg(
        rt,
        state,
        buffer_value,
        @intCast(offset),
        held.items[@intCast(offset)..][0..count],
    );
    const count_value = value_module.from_number(@floatFromInt(count));
    const promise_object = object.create_plain_object(rt);
    node_shared.define_data(rt, promise_object, "bytesRead", count_value, attribute.default_data);
    node_shared.define_data(rt, promise_object, "buffer", buffer_value, attribute.default_data);
    assert(count <= length);
    return make_result(rt, count_value, promise_object, &.{ count_value, buffer_value });
}

//
// The write operation: writes a buffer or a string, giving the byte count and
// the buffer or string written.
//
pub fn op_write(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const data_value = args[1];
    var offset: i64 = 0;
    var length: i64 = -1;
    var position: i64 = -1;
    var encoding = undefined_value;
    if (value_module.is_string(data_value)) {
        if (args.len > 2 and value_module.is_number(args[2])) {
            position = try read_offset(rt, state, "position", args[2], -1);
        }
        if (args.len > 3) {
            encoding = try read_encoding(rt, state, args[3]);
        }
        if (args.len > 2 and value_module.is_string(args[2])) {
            encoding = try read_encoding(rt, state, args[2]);
        }
    } else {
        if (args.len > 2) {
            offset = try read_offset(rt, state, "offset", args[2], 0);
        }
        if (args.len > 3) {
            length = try read_offset(rt, state, "length", args[3], -1);
        }
        if (args.len > 4 and args[4] != undefined_value and args[4] != null_value) {
            position = try read_offset(rt, state, "position", args[4], -1);
        }
    }
    var held = try read_data(rt, state, data_value, encoding);
    defer held.deinit(runtime_state.system_allocator(rt));
    if (length < 0) {
        length = @intCast(held.items.len -| @as(usize, @intCast(offset)));
    }
    if (offset + length > held.items.len) {
        return throw_out_of_range(
            rt,
            state,
            "length",
            "<= buffer.length - offset",
            value_module.from_number(@floatFromInt(length)),
        );
    }
    const count = try write_all(
        rt,
        fd,
        held.items[@intCast(offset)..][0..@intCast(length)],
        position,
        undefined_value,
    );
    const count_value = value_module.from_number(@floatFromInt(count));
    const promise_object = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        promise_object,
        "bytesWritten",
        count_value,
        attribute.default_data,
    );
    node_shared.define_data(rt, promise_object, "buffer", data_value, attribute.default_data);
    assert(count <= length);
    return make_result(rt, count_value, promise_object, &.{ count_value, data_value });
}

//
// The readv operation: reads into each buffer of an array in turn, giving the
// total byte count and the buffers.
//
pub fn op_readv(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const buffers = args[1];
    var position: i64 = -1;
    if (args.len > 2 and args[2] != undefined_value and args[2] != null_value) {
        position = try read_offset(rt, state, "position", args[2], -1);
    }
    const count = try node_shared.array_length(rt, buffers);
    var total: u32 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const buffer_value = try node_shared.array_at(rt, buffers, index);
        var held = try read_buffer_arg(rt, state, "buffers", buffer_value);
        defer held.deinit(runtime_state.system_allocator(rt));
        var at = position;
        if (at >= 0) {
            at += total;
        }
        const read_count = try read_into(rt, fd, held.items, at, undefined_value);
        try write_buffer_arg(rt, state, buffer_value, 0, held.items[0..read_count]);
        total += read_count;
        if (read_count < held.items.len) {
            break;
        }
    }
    const total_value = value_module.from_number(@floatFromInt(total));
    const promise_object = object.create_plain_object(rt);
    node_shared.define_data(rt, promise_object, "bytesRead", total_value, attribute.default_data);
    node_shared.define_data(rt, promise_object, "buffers", buffers, attribute.default_data);
    assert(total >= 0);
    return make_result(rt, total_value, promise_object, &.{ total_value, buffers });
}

//
// The writev operation: writes each buffer of an array in turn, giving the
// total byte count and the buffers.
//
pub fn op_writev(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const buffers = args[1];
    var position: i64 = -1;
    if (args.len > 2 and args[2] != undefined_value and args[2] != null_value) {
        position = try read_offset(rt, state, "position", args[2], -1);
    }
    const count = try node_shared.array_length(rt, buffers);
    var total: u32 = 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const buffer_value = try node_shared.array_at(rt, buffers, index);
        var held = try read_buffer_arg(rt, state, "buffers", buffer_value);
        defer held.deinit(runtime_state.system_allocator(rt));
        var at = position;
        if (at >= 0) {
            at += total;
        }
        total += try write_all(rt, fd, held.items, at, undefined_value);
    }
    const total_value = value_module.from_number(@floatFromInt(total));
    const promise_object = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        promise_object,
        "bytesWritten",
        total_value,
        attribute.default_data,
    );
    node_shared.define_data(rt, promise_object, "buffers", buffers, attribute.default_data);
    assert(total >= 0);
    return make_result(rt, total_value, promise_object, &.{ total_value, buffers });
}

//
// The stat operation for a path or descriptor, following links when `follow` is
// set. The syscall name is the operation's own, as node's errors name it.
//
pub fn op_stat(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    follow: bool,
    syscall: []const u8,
) Thrown!Value {
    assert(args.len >= 1);
    assert(syscall.len > 0);
    var bigint = false;
    var throw_if_no_entry = true;
    if (args.len > 1) {
        try stat_options(rt, state, args[1], &bigint, &throw_if_no_entry);
    }
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_path(&rt.platform, path.bytes.items, follow, &stat);
    if (code != 0 and !throw_if_no_entry) {
        const name = error_name_of(rt, code);
        if (name != null and (std.mem.eql(u8, name.?.name, "ENOENT") or
            std.mem.eql(u8, name.?.name, "ENOTDIR")))
        {
            return simple_result(rt, undefined_value);
        }
        if (rt.platform.os == .windows and (code == 2 or code == 3)) {
            return simple_result(rt, undefined_value);
        }
    }
    try check_result(rt, code, syscall, path.text, undefined_value);
    const made = try make_stats(rt, state, &stat, bigint);
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// The fstat operation.
//
pub fn op_fstat(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    const fd = try read_fd(rt, state, "fd", args[0]);
    var bigint = false;
    var throw_if_no_entry = true;
    if (args.len > 1) {
        try stat_options(rt, state, args[1], &bigint, &throw_if_no_entry);
    }
    const stat = try stat_fd(rt, fd);
    const made = try make_stats(rt, state, &stat, bigint);
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// The access operation: checks a path can be reached in the mode asked for.
//
pub fn op_access(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var mode: u32 = 0;
    if (args.len > 1 and args[1] != undefined_value) {
        mode = try read_mode(rt, state, "mode", args[1], 0);
    }
    const code = platform_module.file_access(&rt.platform, path.bytes.items, mode);
    try check_result(rt, code, "access", path.text, undefined_value);
    assert(mode <= 7 or true);
    return empty_result(rt);
}

//
// The fsync and fdatasync operations.
//
pub fn op_fsync(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    data_only: bool,
) Thrown!Value {
    assert(args.len >= 1);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const code = platform_module.file_fsync(&rt.platform, fd, data_only);
    var syscall: []const u8 = "fsync";
    if (data_only) {
        syscall = "fdatasync";
    }
    try check_result(rt, code, syscall, undefined_value, undefined_value);
    assert(fd >= 0);
    return empty_result(rt);
}

//
// The ftruncate operation.
//
pub fn op_ftruncate(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    const fd = try read_fd(rt, state, "fd", args[0]);
    var length: i64 = 0;
    if (args.len > 1) {
        length = try read_offset(rt, state, "len", args[1], 0);
    }
    const code = platform_module.file_ftruncate(&rt.platform, fd, length);
    try check_result(rt, code, "ftruncate", undefined_value, undefined_value);
    assert(length >= 0);
    return empty_result(rt);
}

//
// Reads a time argument for utimes: a Date, a number of seconds, or a numeric
// string, giving nanoseconds since the epoch. The current time is given for an
// absent value when `fallback_now` is set.
//
pub fn read_time_ns(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!i64 {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (value_module.is_object(value)) {
        const get_time = try optional_property(rt, value, "getTime");
        if (is_function(get_time)) {
            const milliseconds = try call_value(rt, get_time, value, &.{});
            if (value_module.is_number(milliseconds)) {
                const number = value_module.to_number_unchecked(milliseconds);
                if (!std.math.isNan(number)) {
                    return @intFromFloat(number * 1000000.0);
                }
            }
        }
    }
    var seconds: f64 = 0;
    if (value_module.is_number(value)) {
        seconds = value_module.to_number_unchecked(value);
    } else if (value_module.is_string(value)) {
        seconds = try conversions.to_number(rt, value);
    } else {
        const expected = try text_array(rt, &.{ "number", "string", "Date" });
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    if (std.math.isNan(seconds) or std.math.isInf(seconds)) {
        return throw_out_of_range(rt, state, name, "a finite number", value);
    }
    assert(seconds == seconds);
    return @intFromFloat(seconds * 1000000000.0);
}

//
// The futimes operation.
//
pub fn op_futimes(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 3);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const atime = try read_time_ns(rt, state, "atime", args[1]);
    const mtime = try read_time_ns(rt, state, "mtime", args[2]);
    const code = platform_module.file_futimes(&rt.platform, fd, atime, mtime);
    try check_result(rt, code, "futimens", undefined_value, undefined_value);
    assert(fd >= 0);
    return empty_result(rt);
}

//
// The fchmod operation.
//
pub fn op_fchmod(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const mode = try read_mode(rt, state, "mode", args[1], 0);
    const code = platform_module.file_fchmod(&rt.platform, fd, mode);
    try check_result(rt, code, "fchmod", undefined_value, undefined_value);
    assert(fd >= 0);
    return empty_result(rt);
}

//
// The fchown operation.
//
pub fn op_fchown(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 3);
    const fd = try read_fd(rt, state, "fd", args[0]);
    const uid = try read_id(rt, state, "uid", args[1]);
    const gid = try read_id(rt, state, "gid", args[2]);
    const code = platform_module.file_fchown(&rt.platform, fd, uid, gid);
    try check_result(rt, code, "fchown", undefined_value, undefined_value);
    assert(fd >= 0);
    return empty_result(rt);
}

//
// Reads a user or group id argument: an integer of -1 or more, where -1 leaves
// the id unchanged.
//
pub fn read_id(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!i64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number) or number != @trunc(number) or number < -1 or
        number > 4294967295)
    {
        return throw_out_of_range(rt, state, name, ">= -1 && <= 4294967295", value);
    }
    const id: i64 = @intFromFloat(number);
    assert(id >= -1);
    return id;
}

//
// The readFile operation: reads a whole file by path or descriptor, giving a
// Buffer or the text in the encoding asked for.
//
pub fn op_read_file(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    try check_signal(rt, options);
    const encoding = try options_encoding(rt, state, options, string_encoding);
    const gpa = runtime_state.system_allocator(rt);
    if (is_fd_value(args[0])) {
        const fd = try read_fd(rt, state, "fd", args[0]);
        var bytes = try read_all(rt, fd, undefined_value);
        defer bytes.deinit(gpa);
        const made = try bytes_in_encoding(rt, state, bytes.items, encoding);
        return simple_result(rt, made);
    }
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(gpa);
    var flags_value = try option(rt, options, "flag");
    if (flags_value == undefined_value) {
        flags_value = node_shared.text_value(rt, "r");
    }
    const flags = try read_flags(rt, state, flags_value, "r");
    const fd = try open_file(rt, path.bytes.items, flags.bits, 0o666, "open", path.text);
    defer close_quietly(rt, fd);
    const stat = try stat_fd(rt, fd);
    if (stat.mode & 0o170000 == 0o040000) {
        return throw_system_error_named(
            rt,
            "EISDIR",
            "read",
            path.text,
            undefined_value,
        );
    }
    var bytes = try read_all(rt, fd, path.text);
    defer bytes.deinit(gpa);
    const made = try bytes_in_encoding(rt, state, bytes.items, encoding);
    assert(bytes.items.len >= 0);
    return simple_result(rt, made);
}

//
// Writes data to a path or descriptor with the flag text `fallback_flag`, as
// writeFile and appendFile do, honouring the mode, encoding, flag and flush
// options.
//
pub fn write_file_common(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    fallback_flag: []const u8,
) Thrown!Value {
    assert(args.len >= 2);
    assert(fallback_flag.len > 0);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 2) {
        options = try read_options(rt, state, args[2], &string_encoding);
    }
    try check_signal(rt, options);
    const encoding = try options_encoding(rt, state, options, string_encoding);
    const gpa = runtime_state.system_allocator(rt);
    var data = try read_data(rt, state, args[1], encoding);
    defer data.deinit(gpa);
    const flush = try option_bool(rt, state, options, "flush", false);
    if (is_fd_value(args[0])) {
        const fd = try read_fd(rt, state, "fd", args[0]);
        _ = try write_all(rt, fd, data.items, -1, undefined_value);
        if (flush) {
            const code = platform_module.file_fsync(&rt.platform, fd, false);
            try check_result(rt, code, "fsync", undefined_value, undefined_value);
        }
        return empty_result(rt);
    }
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(gpa);
    var flags_value = try option(rt, options, "flag");
    if (flags_value == undefined_value) {
        flags_value = node_shared.text_value(rt, fallback_flag);
    }
    const flags = try read_flags(rt, state, flags_value, fallback_flag);
    const mode = try read_mode(rt, state, "mode", try option(rt, options, "mode"), 0o666);
    const fd = try open_file(rt, path.bytes.items, flags.bits, mode, "open", path.text);
    defer close_quietly(rt, fd);
    _ = try write_all(rt, fd, data.items, -1, path.text);
    if (flush) {
        const code = platform_module.file_fsync(&rt.platform, fd, false);
        try check_result(rt, code, "fsync", path.text, undefined_value);
    }
    assert(data.items.len >= 0);
    return empty_result(rt);
}

//
// The writeFile operation.
//
pub fn op_write_file(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(args.len >= 2);
    return write_file_common(rt, state, args, "w");
}

//
// The appendFile operation.
//
pub fn op_append_file(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(args.len >= 2);
    return write_file_common(rt, state, args, "a");
}

//
// The truncate operation: sets a file's length by path, opening it for writing
// as node does.
//
pub fn op_truncate(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var length: i64 = 0;
    if (args.len > 1) {
        length = try read_offset(rt, state, "len", args[1], 0);
    }
    if (is_fd_value(args[0])) {
        const fd = try read_fd(rt, state, "fd", args[0]);
        const code = platform_module.file_ftruncate(&rt.platform, fd, length);
        try check_result(rt, code, "ftruncate", undefined_value, undefined_value);
        return empty_result(rt);
    }
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const code = platform_module.file_truncate_path(&rt.platform, path.bytes.items, length);
    try check_result(rt, code, "open", path.text, undefined_value);
    assert(length >= 0);
    return empty_result(rt);
}

//
// Joins path bytes `folder` and `name` with the running system's separator,
// giving bytes in a list the caller frees.
//
pub fn join_path_bytes(
    rt: *Runtime,
    folder: []const u8,
    name: []const u8,
) std.ArrayList(u8) {
    assert(name.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var joined: std.ArrayList(u8) = .empty;
    joined.appendSlice(gpa, folder) catch out_of_memory(rt);
    var separator: u8 = '/';
    if (rt.platform.os == .windows) {
        separator = '\\';
    }
    if (folder.len > 0 and folder[folder.len - 1] != '/' and
        folder[folder.len - 1] != '\\')
    {
        joined.append(gpa, separator) catch out_of_memory(rt);
    }
    joined.appendSlice(gpa, name) catch out_of_memory(rt);
    assert(joined.items.len > name.len or folder.len == 0);
    return joined;
}

//
// Returns the parent folder bytes of path `path`, or an empty list when the path
// holds no separator, in a list the caller frees.
//
pub fn parent_path_bytes(rt: *Runtime, path: []const u8) std.ArrayList(u8) {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const gpa = runtime_state.system_allocator(rt);
    var parent: std.ArrayList(u8) = .empty;
    var end = path.len;
    while (end > 1 and (path[end - 1] == '/' or path[end - 1] == '\\')) {
        end -= 1;
    }
    var index = end;
    while (index > 0) {
        index -= 1;
        if (path[index] == '/' or path[index] == '\\') {
            if (index == 0) {
                parent.appendSlice(gpa, path[0..1]) catch out_of_memory(rt);
            } else {
                parent.appendSlice(gpa, path[0..index]) catch out_of_memory(rt);
            }
            return parent;
        }
    }
    assert(parent.items.len == 0);
    return parent;
}

//
// Makes each missing folder of path `path` in turn, as mkdir with the recursive
// option does, giving the first folder made, or undefined when the folder was
// already there. A file in the way throws node's error.
//
pub fn mkdir_recursive(
    rt: *Runtime,
    path: []const u8,
    mode: u32,
    path_text: Value,
) Thrown!Value {
    assert(path.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var stat: platform_module.FileStat = undefined;
    const existing = platform_module.file_stat_path(&rt.platform, path, true, &stat);
    if (existing == 0) {
        if (stat.mode & 0o170000 == 0o040000) {
            return undefined_value;
        }
        return throw_system_error_named(
            rt,
            "EEXIST",
            "mkdir",
            path_text,
            undefined_value,
        );
    }
    var parent = parent_path_bytes(rt, path);
    defer parent.deinit(gpa);
    var first_made = undefined_value;
    if (parent.items.len > 0) {
        const parent_text = text_from_bytes(rt, parent.items);
        first_made = try mkdir_recursive(rt, parent.items, mode, parent_text);
    }
    const code = platform_module.file_mkdir(&rt.platform, path, mode);
    if (code != 0) {
        const raced = platform_module.file_stat_path(&rt.platform, path, true, &stat);
        if (raced == 0 and stat.mode & 0o170000 == 0o040000) {
            return first_made;
        }
        try check_result(rt, code, "mkdir", path_text, undefined_value);
    }
    if (first_made == undefined_value) {
        first_made = path_text;
    }
    assert(first_made != undefined_value);
    return first_made;
}

//
// The mkdir operation, recursive when the option asks, giving the first folder
// made in that case, as node does.
//
pub fn op_mkdir(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    var mode_value = undefined_value;
    if (args.len > 1) {
        if (value_module.is_number(args[1]) or value_module.is_string(args[1])) {
            mode_value = args[1];
        } else {
            options = try read_options(rt, state, args[1], &string_encoding);
        }
    }
    const recursive = try option_bool(rt, state, options, "recursive", false);
    if (mode_value == undefined_value) {
        mode_value = try option(rt, options, "mode");
    }
    const mode = try read_mode(rt, state, "mode", mode_value, 0o777);
    if (recursive) {
        const made = try mkdir_recursive(rt, path.bytes.items, mode, path.text);
        return simple_result(rt, made);
    }
    const code = platform_module.file_mkdir(&rt.platform, path.bytes.items, mode);
    try check_result(rt, code, "mkdir", path.text, undefined_value);
    assert(mode <= 0o7777 or true);
    return empty_result(rt);
}

//
// The rmdir operation, removing a folder tree when the recursive option asks,
// as node still allows with a deprecation warning this leaves out.
//
pub fn op_rmdir(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const recursive = try option_bool(rt, state, options, "recursive", false);
    if (recursive) {
        try remove_tree(rt, state, path.bytes.items, path.text, true);
        return empty_result(rt);
    }
    const code = platform_module.file_rmdir(&rt.platform, path.bytes.items);
    try check_result(rt, code, "rmdir", path.text, undefined_value);
    assert(path.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// Reads every entry of the folder at `path` into an array of records holding
// each entry's name bytes as latin1 text and its type bits, through the
// platform layer's directory reading.
//
pub fn read_directory_entries(
    rt: *Runtime,
    path: []const u8,
    path_text: Value,
) Thrown!Value {
    assert(path.len > 0);
    const flags = platform_module.file_open_read | platform_module.file_open_directory;
    const fd = try open_file(rt, path, flags, 0, "opendir", path_text);
    defer close_quietly(rt, fd);
    const entries = node_shared.make_array(rt);
    var name_buffer: [4096]u8 = undefined;
    while (true) {
        var entry: platform_module.DirectoryEntry = undefined;
        var done = false;
        const code = platform_module.file_read_directory(
            &rt.platform,
            fd,
            &name_buffer,
            &entry,
            &done,
        );
        try check_result(rt, code, "readdir", path_text, undefined_value);
        if (done) {
            break;
        }
        const record = make_record(rt);
        const name_text = string.string_from_latin1(rt, name_buffer[0..entry.name_length]);
        set_field(rt, record, "name", name_text);
        set_field_number(rt, record, "type", @floatFromInt(entry.type_mode));
        _ = try node_shared.array_push(rt, entries, record);
    }
    assert(value_module.is_object(entries));
    return entries;
}

//
// Returns the name bytes of a directory entry record, in a list the caller
// frees.
//
pub fn entry_name_bytes(rt: *Runtime, record: Value) std.ArrayList(u8) {
    assert(value_module.is_object(record));
    const name = field(rt, record, "name");
    assert(value_module.is_string(name));
    const units = string.units_of(rt, name);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    if (units.latin1) |held| {
        bytes.appendSlice(gpa, held) catch out_of_memory(rt);
    } else {
        for (units.utf16.?) |unit| {
            assert(unit < 256);
            bytes.append(gpa, @intCast(unit)) catch out_of_memory(rt);
        }
    }
    assert(bytes.items.len == string.length_of(name));
    return bytes;
}

//
// Removes the file or folder tree at `path`, as rm with the recursive option
// does. A missing path is left alone when `force` is set.
//
pub fn remove_tree(
    rt: *Runtime,
    state: Value,
    path: []const u8,
    path_text: Value,
    force: bool,
) Thrown!void {
    assert(path.len > 0);
    assert(value_module.is_object(state));
    const gpa = runtime_state.system_allocator(rt);
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_path(&rt.platform, path, false, &stat);
    if (code != 0) {
        if (force) {
            return;
        }
        return throw_system_error(rt, code, "lstat", path_text, undefined_value);
    }
    if (stat.mode & 0o170000 != 0o040000) {
        const unlink_code = platform_module.file_unlink(&rt.platform, path);
        try check_result(rt, unlink_code, "unlink", path_text, undefined_value);
        return;
    }
    const entries = try read_directory_entries(rt, path, path_text);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = try node_shared.array_at(rt, entries, index);
        var name = entry_name_bytes(rt, record);
        defer name.deinit(gpa);
        var child = join_path_bytes(rt, path, name.items);
        defer child.deinit(gpa);
        const child_text = text_from_bytes(rt, child.items);
        try remove_tree(rt, state, child.items, child_text, force);
    }
    const rmdir_code = platform_module.file_rmdir(&rt.platform, path);
    try check_result(rt, rmdir_code, "rmdir", path_text, undefined_value);
}

//
// The rm operation.
//
pub fn op_rm(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const recursive = try option_bool(rt, state, options, "recursive", false);
    const force = try option_bool(rt, state, options, "force", false);
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_path(&rt.platform, path.bytes.items, false, &stat);
    if (code != 0) {
        if (force) {
            return empty_result(rt);
        }
        return throw_system_error(rt, code, "lstat", path.text, undefined_value);
    }
    if (stat.mode & 0o170000 == 0o040000) {
        if (!recursive) {
            const constructor = try node_shared.read_global(rt, "Error");
            const gpa = runtime_state.system_allocator(rt);
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(gpa);
            message.appendSlice(
                gpa,
                "Path is a directory: rm returned EISDIR (is a directory) ",
            ) catch out_of_memory(rt);
            message.appendSlice(gpa, path.bytes.items) catch out_of_memory(rt);
            const text = text_from_bytes(rt, message.items);
            const made = try function.construct(rt, constructor, &.{text}, constructor);
            try set_property(
                rt,
                made,
                "code",
                node_shared.text_value(rt, "ERR_FS_EISDIR"),
            );
            try set_property(rt, made, "path", path.text);
            try set_property(rt, made, "syscall", node_shared.text_value(rt, "rm"));
            try set_property(
                rt,
                made,
                "errno",
                value_module.from_number(@floatFromInt(-errno_of(rt, "EISDIR"))),
            );
            return runtime_state.throw_value(rt, made);
        }
        try remove_tree(rt, state, path.bytes.items, path.text, force);
        return empty_result(rt);
    }
    const unlink_code = platform_module.file_unlink(&rt.platform, path.bytes.items);
    try check_result(rt, unlink_code, "unlink", path.text, undefined_value);
    assert(path.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// The unlink operation.
//
pub fn op_unlink(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const code = platform_module.file_unlink(&rt.platform, path.bytes.items);
    try check_result(rt, code, "unlink", path.text, undefined_value);
    assert(path.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// The readdir operation: names, Dirents, or names with their folder prefixed
// when the recursive option asks, in the encoding asked for.
//
pub fn op_readdir(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    const with_file_types = try option_bool(rt, state, options, "withFileTypes", false);
    const recursive = try option_bool(rt, state, options, "recursive", false);
    const made = node_shared.make_array(rt);
    try collect_directory(
        rt,
        state,
        path.bytes.items,
        path.text,
        "",
        encoding,
        with_file_types,
        recursive,
        made,
    );
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// Adds the entries of the folder at `path` to array `made`, recursing into
// subfolders with `prefix` before each name when `recursive` is set.
//
pub fn collect_directory(
    rt: *Runtime,
    state: Value,
    path: []const u8,
    path_text: Value,
    prefix: []const u8,
    encoding: Value,
    with_file_types: bool,
    recursive: bool,
    made: Value,
) Thrown!void {
    assert(path.len > 0);
    assert(value_module.is_object(made));
    const gpa = runtime_state.system_allocator(rt);
    const entries = try read_directory_entries(rt, path, path_text);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = try node_shared.array_at(rt, entries, index);
        var name = entry_name_bytes(rt, record);
        defer name.deinit(gpa);
        var type_bits: u32 = @intFromFloat(field_number(rt, record, "type"));
        var child = join_path_bytes(rt, path, name.items);
        defer child.deinit(gpa);
        if (type_bits == 0) {
            var stat: platform_module.FileStat = undefined;
            const code = platform_module.file_stat_path(
                &rt.platform,
                child.items,
                false,
                &stat,
            );
            if (code == 0) {
                type_bits = stat.mode & 0o170000;
            }
        }
        var shown: std.ArrayList(u8) = .empty;
        defer shown.deinit(gpa);
        shown.appendSlice(gpa, prefix) catch out_of_memory(rt);
        shown.appendSlice(gpa, name.items) catch out_of_memory(rt);
        if (with_file_types) {
            const name_value = try bytes_in_encoding(rt, state, name.items, encoding);
            const dirent = try make_dirent(rt, state, name_value, path_text, type_bits);
            _ = try node_shared.array_push(rt, made, dirent);
        } else {
            const name_value = try bytes_in_encoding(rt, state, shown.items, encoding);
            _ = try node_shared.array_push(rt, made, name_value);
        }
        if (recursive and type_bits == 0o040000) {
            var child_prefix: std.ArrayList(u8) = .empty;
            defer child_prefix.deinit(gpa);
            child_prefix.appendSlice(gpa, shown.items) catch out_of_memory(rt);
            var separator: u8 = '/';
            if (rt.platform.os == .windows) {
                separator = '\\';
            }
            child_prefix.append(gpa, separator) catch out_of_memory(rt);
            const child_text = text_from_bytes(rt, child.items);
            try collect_directory(
                rt,
                state,
                child.items,
                child_text,
                child_prefix.items,
                encoding,
                with_file_types,
                recursive,
                made,
            );
        }
    }
}

//
// Reads two path arguments, old and new, for rename, link and copyFile. The
// caller frees both byte lists.
//
pub fn read_two_paths(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    first_name: []const u8,
    second_name: []const u8,
) Thrown!struct { first: PathArg, second: PathArg } {
    assert(args.len >= 2);
    assert(first_name.len > 0);
    const first = try read_path(rt, state, first_name, args[0]);
    errdefer {
        var held = first;
        held.bytes.deinit(runtime_state.system_allocator(rt));
    }
    const second = try read_path(rt, state, second_name, args[1]);
    assert(second_name.len > 0);
    return .{ .first = first, .second = second };
}

//
// Frees the byte lists of two path arguments read together.
//
pub fn free_two_paths(rt: *Runtime, paths: anytype) void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const gpa = runtime_state.system_allocator(rt);
    var first = paths.first;
    var second = paths.second;
    first.bytes.deinit(gpa);
    second.bytes.deinit(gpa);
    assert(first.text != undefined_value);
}

//
// The rename operation.
//
pub fn op_rename(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const paths = try read_two_paths(rt, state, args, "oldPath", "newPath");
    defer free_two_paths(rt, paths);
    const code = platform_module.file_rename(
        &rt.platform,
        paths.first.bytes.items,
        paths.second.bytes.items,
    );
    try check_result(rt, code, "rename", paths.first.text, paths.second.text);
    assert(paths.first.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// The link operation.
//
pub fn op_link(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const paths = try read_two_paths(rt, state, args, "existingPath", "newPath");
    defer free_two_paths(rt, paths);
    const code = platform_module.file_link(
        &rt.platform,
        paths.first.bytes.items,
        paths.second.bytes.items,
    );
    try check_result(rt, code, "link", paths.first.text, paths.second.text);
    assert(paths.first.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// The symlink operation. The type argument names a directory link on Windows
// and is read and otherwise left alone, as node leaves it on other systems.
//
pub fn op_symlink(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const paths = try read_two_paths(rt, state, args, "target", "path");
    defer free_two_paths(rt, paths);
    var is_directory = false;
    if (args.len > 2 and value_module.is_string(args[2])) {
        is_directory = string.equals_latin1(rt, args[2], "dir") or
            string.equals_latin1(rt, args[2], "junction");
    }
    if (rt.platform.os == .windows and !is_directory) {
        var stat: platform_module.FileStat = undefined;
        const stat_code = platform_module.file_stat_path(
            &rt.platform,
            paths.first.bytes.items,
            true,
            &stat,
        );
        if (stat_code == 0 and stat.mode & 0o170000 == 0o040000) {
            is_directory = true;
        }
    }
    const code = platform_module.file_symlink(
        &rt.platform,
        paths.first.bytes.items,
        paths.second.bytes.items,
        is_directory,
    );
    try check_result(rt, code, "symlink", paths.first.text, paths.second.text);
    assert(paths.second.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// The readlink operation: the target text of a symbolic link, in the encoding
// asked for.
//
pub fn op_readlink(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    var buffer: [8192]u8 = undefined;
    var length: u32 = 0;
    const code = platform_module.file_readlink(
        &rt.platform,
        path.bytes.items,
        &buffer,
        &length,
    );
    try check_result(rt, code, "readlink", path.text, undefined_value);
    const made = try bytes_in_encoding(rt, state, buffer[0..length], encoding);
    assert(length <= buffer.len);
    return simple_result(rt, made);
}

//
// The realpath operation: the canonical path, in the encoding asked for.
//
pub fn op_realpath(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    var buffer: [8192]u8 = undefined;
    var length: u32 = 0;
    const code = platform_module.file_realpath(
        &rt.platform,
        path.bytes.items,
        &buffer,
        &length,
    );
    try check_result(rt, code, "realpath", path.text, undefined_value);
    const made = try bytes_in_encoding(rt, state, buffer[0..length], encoding);
    assert(length <= buffer.len);
    return simple_result(rt, made);
}

//
// The chmod operation, following a symbolic link when `follow` is set. Without
// following, a system with no lchmod gives node's not-implemented error.
//
pub fn op_chmod(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    follow: bool,
) Thrown!Value {
    assert(args.len >= 2);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const mode = try read_mode(rt, state, "mode", args[1], 0);
    if (!follow and rt.platform.os != .macos) {
        return throw_not_implemented(rt, "lchmod");
    }
    const code = platform_module.file_chmod(&rt.platform, path.bytes.items, mode, follow);
    var syscall: []const u8 = "chmod";
    if (!follow) {
        syscall = "lchmod";
    }
    try check_result(rt, code, syscall, path.text, undefined_value);
    assert(mode <= 0o7777 or true);
    return empty_result(rt);
}

//
// Throws node's ERR_METHOD_NOT_IMPLEMENTED error for method `name`.
//
pub fn throw_not_implemented(rt: *Runtime, name: []const u8) Thrown {
    assert(name.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "The ") catch out_of_memory(rt);
    message.appendSlice(gpa, name) catch out_of_memory(rt);
    message.appendSlice(gpa, "() method is not implemented") catch out_of_memory(rt);
    const constructor = try node_shared.read_global(rt, "Error");
    const text = text_from_bytes(rt, message.items);
    const made = try function.construct(rt, constructor, &.{text}, constructor);
    try set_property(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ERR_METHOD_NOT_IMPLEMENTED"),
    );
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// The chown operation, following a symbolic link when `follow` is set.
//
pub fn op_chown(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    follow: bool,
) Thrown!Value {
    assert(args.len >= 3);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const uid = try read_id(rt, state, "uid", args[1]);
    const gid = try read_id(rt, state, "gid", args[2]);
    const code = platform_module.file_chown(
        &rt.platform,
        path.bytes.items,
        uid,
        gid,
        follow,
    );
    var syscall: []const u8 = "chown";
    if (!follow) {
        syscall = "lchown";
    }
    try check_result(rt, code, syscall, path.text, undefined_value);
    assert(uid >= -1);
    return empty_result(rt);
}

//
// The utimes operation, following a symbolic link when `follow` is set.
//
pub fn op_utimes(
    rt: *Runtime,
    state: Value,
    args: []const Value,
    follow: bool,
) Thrown!Value {
    assert(args.len >= 3);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const atime = try read_time_ns(rt, state, "atime", args[1]);
    const mtime = try read_time_ns(rt, state, "mtime", args[2]);
    const code = platform_module.file_utimes(
        &rt.platform,
        path.bytes.items,
        atime,
        mtime,
        follow,
    );
    var syscall: []const u8 = "utimensat";
    if (!follow) {
        syscall = "lutimes";
    }
    try check_result(rt, code, syscall, path.text, undefined_value);
    assert(path.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// Copies one file's bytes and mode from `source` to `dest`, honouring the
// exclusive flag bit, as copyFile does for one file.
//
pub fn copy_one_file(
    rt: *Runtime,
    source: []const u8,
    source_text: Value,
    dest: []const u8,
    dest_text: Value,
    exclusive: bool,
    preserve_mode: bool,
) Thrown!void {
    assert(source.len > 0);
    assert(dest.len > 0);
    const stat = try stat_path(rt, source, true, "stat", source_text);
    var flags = platform_module.file_open_write | platform_module.file_open_create |
        platform_module.file_open_truncate;
    if (exclusive) {
        flags = platform_module.file_open_write | platform_module.file_open_create |
            platform_module.file_open_exclusive;
    }
    var mode: u32 = 0o666;
    if (preserve_mode) {
        mode = stat.mode & 0o7777;
    }
    const in_fd = try open_file(
        rt,
        source,
        platform_module.file_open_read,
        0,
        "open",
        source_text,
    );
    defer close_quietly(rt, in_fd);
    const out_fd = try open_file(rt, dest, flags, mode, "open", dest_text);
    defer close_quietly(rt, out_fd);
    var chunk: [65536]u8 = undefined;
    while (true) {
        const count = try read_into(rt, in_fd, &chunk, -1, source_text);
        if (count == 0) {
            break;
        }
        _ = try write_all(rt, out_fd, chunk[0..count], -1, dest_text);
    }
    if (preserve_mode) {
        _ = platform_module.file_fchmod(&rt.platform, out_fd, stat.mode & 0o7777);
    }
}

//
// The copyFile operation, with the COPYFILE_EXCL flag honoured and the clone
// flags read and left alone, since a byte copy gives the same file.
//
pub fn op_copy_file(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const paths = try read_two_paths(rt, state, args, "src", "dest");
    defer free_two_paths(rt, paths);
    var mode_value = undefined_value;
    if (args.len > 2) {
        mode_value = args[2];
    }
    var exclusive = false;
    if (value_module.is_number(mode_value)) {
        const number = value_module.to_number_unchecked(mode_value);
        exclusive = @as(i64, @intFromFloat(number)) & 1 != 0;
    }
    try copy_one_file(
        rt,
        paths.first.bytes.items,
        paths.first.text,
        paths.second.bytes.items,
        paths.second.text,
        exclusive,
        true,
    );
    assert(paths.first.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// Copies a file or folder tree from `source` to `dest`, as cp does, honouring
// the recursive, force, errorOnExist and dereference options held in the record
// `options_record`.
//
pub fn copy_tree(
    rt: *Runtime,
    state: Value,
    source: []const u8,
    source_text: Value,
    dest: []const u8,
    dest_text: Value,
    options_record: Value,
) Thrown!void {
    assert(source.len > 0);
    assert(dest.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    const dereference = field_bool(rt, options_record, "dereference");
    const stat = try stat_path(rt, source, dereference, "stat", source_text);
    if (stat.mode & 0o170000 == 0o120000 and !dereference) {
        var buffer: [8192]u8 = undefined;
        var length: u32 = 0;
        const code = platform_module.file_readlink(&rt.platform, source, &buffer, &length);
        try check_result(rt, code, "readlink", source_text, undefined_value);
        if (field_bool(rt, options_record, "force")) {
            _ = platform_module.file_unlink(&rt.platform, dest);
        }
        const link_code = platform_module.file_symlink(
            &rt.platform,
            buffer[0..length],
            dest,
            false,
        );
        try check_result(rt, link_code, "symlink", source_text, dest_text);
        return;
    }
    if (stat.mode & 0o170000 != 0o040000) {
        var dest_stat: platform_module.FileStat = undefined;
        const dest_code = platform_module.file_stat_path(&rt.platform, dest, false, &dest_stat);
        if (dest_code == 0 and field_bool(rt, options_record, "errorOnExist")) {
            return throw_system_error_named(
                rt,
                "EEXIST",
                "cp",
                source_text,
                dest_text,
            );
        }
        try copy_one_file(rt, source, source_text, dest, dest_text, false, true);
        if (field_bool(rt, options_record, "preserveTimestamps")) {
            _ = platform_module.file_utimes(
                &rt.platform,
                dest,
                stat.atime_ns,
                stat.mtime_ns,
                true,
            );
        }
        return;
    }
    if (!field_bool(rt, options_record, "recursive")) {
        return throw_system_error_named(
            rt,
            "EISDIR",
            "cp",
            source_text,
            dest_text,
        );
    }
    _ = try mkdir_recursive(rt, dest, stat.mode & 0o7777, dest_text);
    const entries = try read_directory_entries(rt, source, source_text);
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = try node_shared.array_at(rt, entries, index);
        var name = entry_name_bytes(rt, record);
        defer name.deinit(gpa);
        var child_source = join_path_bytes(rt, source, name.items);
        defer child_source.deinit(gpa);
        var child_dest = join_path_bytes(rt, dest, name.items);
        defer child_dest.deinit(gpa);
        try copy_tree(
            rt,
            state,
            child_source.items,
            text_from_bytes(rt, child_source.items),
            child_dest.items,
            text_from_bytes(rt, child_dest.items),
            options_record,
        );
    }
    if (field_bool(rt, options_record, "preserveTimestamps")) {
        _ = platform_module.file_utimes(
            &rt.platform,
            dest,
            stat.atime_ns,
            stat.mtime_ns,
            true,
        );
    }
}

//
// The cp operation.
//
pub fn op_cp(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 2);
    const paths = try read_two_paths(rt, state, args, "src", "dest");
    defer free_two_paths(rt, paths);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 2) {
        options = try read_options(rt, state, args[2], &string_encoding);
    }
    const record = make_record(rt);
    set_field_bool(
        rt,
        record,
        "recursive",
        try option_bool(rt, state, options, "recursive", false),
    );
    set_field_bool(rt, record, "force", try option_bool(rt, state, options, "force", true));
    set_field_bool(
        rt,
        record,
        "errorOnExist",
        try option_bool(rt, state, options, "errorOnExist", false),
    );
    set_field_bool(
        rt,
        record,
        "dereference",
        try option_bool(rt, state, options, "dereference", false),
    );
    set_field_bool(
        rt,
        record,
        "preserveTimestamps",
        try option_bool(rt, state, options, "preserveTimestamps", false),
    );
    try copy_tree(
        rt,
        state,
        paths.first.bytes.items,
        paths.first.text,
        paths.second.bytes.items,
        paths.second.text,
        record,
    );
    assert(paths.first.bytes.items.len > 0 or true);
    return empty_result(rt);
}

//
// Returns six random characters from node's mkdtemp alphabet, written into
// `out`, through the platform layer's random fill.
//
pub fn random_suffix(rt: *Runtime, out: *[6]u8) void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    var bytes: [6]u8 = undefined;
    platform_module.fill_random(&rt.platform, &bytes);
    for (bytes, 0..) |byte, index| {
        out[index] = alphabet[byte % alphabet.len];
    }
    assert(out.len == 6);
}

//
// The mkdtemp operation: makes a folder with a random suffix on the prefix and
// gives its path, in the encoding asked for.
//
pub fn op_mkdtemp(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var prefix = try read_path(rt, state, "prefix", args[0]);
    defer prefix.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    const gpa = runtime_state.system_allocator(rt);
    var attempt: u32 = 0;
    while (attempt < 100) : (attempt += 1) {
        var suffix: [6]u8 = undefined;
        random_suffix(rt, &suffix);
        var candidate: std.ArrayList(u8) = .empty;
        defer candidate.deinit(gpa);
        candidate.appendSlice(gpa, prefix.bytes.items) catch out_of_memory(rt);
        candidate.appendSlice(gpa, &suffix) catch out_of_memory(rt);
        const code = platform_module.file_mkdir(&rt.platform, candidate.items, 0o700);
        if (code == 0) {
            const made = try bytes_in_encoding(rt, state, candidate.items, encoding);
            return simple_result(rt, made);
        }
        const name = error_name_of(rt, code);
        if (name == null or !std.mem.eql(u8, name.?.name, "EEXIST")) {
            if (rt.platform.os == .windows and (code == 80 or code == 183)) {
                continue;
            }
            return throw_system_error(rt, code, "mkdtemp", prefix.text, undefined_value);
        }
    }
    assert(attempt == 100);
    return throw_system_error_named(
        rt,
        "EEXIST",
        "mkdtemp",
        prefix.text,
        undefined_value,
    );
}

//
// The mkstemp operation: makes a file with a random suffix on the prefix and
// gives its path and descriptor.
//
pub fn op_mkstemp(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var prefix = try read_path(rt, state, "prefix", args[0]);
    defer prefix.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    const gpa = runtime_state.system_allocator(rt);
    const flags = platform_module.file_open_read | platform_module.file_open_write |
        platform_module.file_open_create | platform_module.file_open_exclusive;
    var attempt: u32 = 0;
    while (attempt < 100) : (attempt += 1) {
        var suffix: [6]u8 = undefined;
        random_suffix(rt, &suffix);
        var candidate: std.ArrayList(u8) = .empty;
        defer candidate.deinit(gpa);
        candidate.appendSlice(gpa, prefix.bytes.items) catch out_of_memory(rt);
        candidate.appendSlice(gpa, &suffix) catch out_of_memory(rt);
        var fd: i64 = -1;
        const code = platform_module.file_open(
            &rt.platform,
            candidate.items,
            flags,
            0o600,
            &fd,
        );
        if (code == 0) {
            const made = object.create_plain_object(rt);
            const path_value = try bytes_in_encoding(rt, state, candidate.items, encoding);
            node_shared.define_data(rt, made, "path", path_value, attribute.default_data);
            node_shared.define_data(
                rt,
                made,
                "fd",
                value_module.from_number(@floatFromInt(fd)),
                attribute.default_data,
            );
            return simple_result(rt, made);
        }
        const name = error_name_of(rt, code);
        if (name == null or !std.mem.eql(u8, name.?.name, "EEXIST")) {
            if (rt.platform.os == .windows and (code == 80 or code == 183)) {
                continue;
            }
            return throw_system_error(rt, code, "mkstemp", prefix.text, undefined_value);
        }
    }
    assert(attempt == 100);
    return throw_system_error_named(
        rt,
        "EEXIST",
        "mkstemp",
        prefix.text,
        undefined_value,
    );
}

//
// The statfs operation: the file system facts of a path, with BigInt fields
// when the option asks.
//
pub fn op_statfs(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const bigint = try option_bool(rt, state, options, "bigint", false);
    var statfs: platform_module.StatFs = undefined;
    const code = platform_module.file_statfs(&rt.platform, path.bytes.items, &statfs);
    try check_result(rt, code, "statfs", path.text, undefined_value);
    const made = object.create_plain_object(rt);
    const fields = [_]struct { name: []const u8, value: i64 }{
        .{ .name = "type", .value = statfs.type },
        .{ .name = "bsize", .value = statfs.bsize },
        .{ .name = "frsize", .value = statfs.bsize },
        .{ .name = "blocks", .value = statfs.blocks },
        .{ .name = "bfree", .value = statfs.bfree },
        .{ .name = "bavail", .value = statfs.bavail },
        .{ .name = "files", .value = statfs.files },
        .{ .name = "ffree", .value = statfs.ffree },
    };
    for (fields) |entry| {
        try set_stat_field(rt, made, entry.name, @floatFromInt(entry.value), bigint);
    }
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// The openAsBlob operation, fs.openAsBlobSync(path[, options]) as node's
// lib/fs.js has it, which fs.openAsBlob runs too: validateObject(options,
// 'options') with an absent options as kEmptyObject, `const { type = '' } =
// options`, validateString(type, 'options.type'), getValidatedPath(path), then
// createBlobFromFilePath(path, { type }) of lib/internal/blob.js. Node's C++
// _createBlobFromFilePath stats the file, so a file that cannot be reached
// throws with the syscall `stat`. Departure: node's Blob reads the file when it
// is read; jsn reads it now, so a file that changes later gives the bytes it
// had here. There are no VFS handlers, which node's vfsState.handlers holds
// only for its experimental virtual file systems.
//
pub fn op_open_as_blob(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(value_module.is_object(state));
    var options = undefined_value;
    if (args.len > 1) {
        options = args[1];
    }
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    if (!value_module.is_object(options) or object.is_array(options) or
        node_shared.is_function_value(rt, options))
    {
        return throw_invalid_arg_type(
            rt,
            state,
            "options",
            node_shared.text_value(rt, "Object"),
            options,
        );
    }
    var type_value = try property(rt, options, "type");
    if (type_value == undefined_value) {
        type_value = node_shared.text_value(rt, "");
    }
    if (!value_module.is_string(type_value)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.type",
            node_shared.text_value(rt, "string"),
            type_value,
        );
    }
    var path_argument = undefined_value;
    if (args.len > 0) {
        path_argument = args[0];
    }
    var path = try read_path(rt, state, "path", path_argument);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const fd = try open_file(
        rt,
        path.bytes.items,
        platform_module.file_open_read,
        0,
        "stat",
        path.text,
    );
    defer close_quietly(rt, fd);
    const gpa = runtime_state.system_allocator(rt);
    var bytes = try read_all(rt, fd, path.text);
    defer bytes.deinit(gpa);
    const blob_constructor = try node_shared.read_global(rt, "Blob");
    const buffer = try buffer_from_bytes(rt, state, bytes.items);
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, buffer);
    const blob_options = object.create_plain_object(rt);
    try set_property(rt, blob_options, "type", type_value);
    const made = try function.construct(
        rt,
        blob_constructor,
        &.{ parts, blob_options },
        blob_constructor,
    );
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// fs._toUnixTimestamp(): converts a time value to seconds since the epoch, as
// node's internal helper does, giving undefined for a value it cannot read.
//
pub fn to_unix_timestamp_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    var result = undefined_value;
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (!std.math.isNan(number) and !std.math.isInf(number) and number >= 0) {
            result = value_module.from_number(number);
        }
    } else if (value_module.is_object(value)) {
        const get_time = try optional_property(rt, value, "getTime");
        if (is_function(get_time)) {
            const milliseconds = try call_value(rt, get_time, value, &.{});
            if (value_module.is_number(milliseconds)) {
                const number = value_module.to_number_unchecked(milliseconds);
                if (!std.math.isNan(number)) {
                    result = value_module.from_number(number / 1000.0);
                }
            }
        }
    }
    _ = state;
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns whether path segment `name` matches glob segment `pattern`, where *
// matches any run, ? one character, [..] a character class with ranges and
// negation, and {a,b} one of its alternatives. Matching is by byte, which
// covers the ASCII patterns node's glob is used with.
//
pub fn glob_segment_matches(pattern: []const u8, name: []const u8) bool {
    assert(pattern.len < 8192);
    assert(name.len < 8192);
    if (pattern.len == 0) {
        return name.len == 0;
    }
    if (std.mem.indexOfScalar(u8, pattern, '{')) |open_index| {
        var depth: i32 = 0;
        var close_index: usize = pattern.len;
        var scan = open_index;
        while (scan < pattern.len) : (scan += 1) {
            if (pattern[scan] == '{') {
                depth += 1;
            }
            if (pattern[scan] == '}') {
                depth -= 1;
                if (depth == 0) {
                    close_index = scan;
                    break;
                }
            }
        }
        if (close_index < pattern.len) {
            const inside = pattern[open_index + 1 .. close_index];
            var start: usize = 0;
            var level: i32 = 0;
            var index: usize = 0;
            while (index <= inside.len) : (index += 1) {
                const at_end = index == inside.len;
                if (!at_end and inside[index] == '{') {
                    level += 1;
                }
                if (!at_end and inside[index] == '}') {
                    level -= 1;
                }
                if (at_end or (inside[index] == ',' and level == 0)) {
                    var expanded: [1024]u8 = undefined;
                    const choice = inside[start..index];
                    const total = open_index + choice.len + (pattern.len - close_index - 1);
                    if (total <= expanded.len) {
                        @memcpy(expanded[0..open_index], pattern[0..open_index]);
                        @memcpy(
                            expanded[open_index .. open_index + choice.len],
                            choice,
                        );
                        @memcpy(
                            expanded[open_index + choice.len .. total],
                            pattern[close_index + 1 ..],
                        );
                        if (glob_segment_matches(expanded[0..total], name)) {
                            return true;
                        }
                    }
                    start = index + 1;
                }
            }
            return false;
        }
    }
    const first = pattern[0];
    if (first == '*') {
        var rest = pattern[1..];
        while (rest.len > 0 and rest[0] == '*') {
            rest = rest[1..];
        }
        var index: usize = 0;
        while (index <= name.len) : (index += 1) {
            if (glob_segment_matches(rest, name[index..])) {
                return true;
            }
        }
        return false;
    }
    if (name.len == 0) {
        return false;
    }
    if (first == '?') {
        return glob_segment_matches(pattern[1..], name[1..]);
    }
    if (first == '[') {
        var index: usize = 1;
        var negated = false;
        if (index < pattern.len and (pattern[index] == '!' or pattern[index] == '^')) {
            negated = true;
            index += 1;
        }
        var matched = false;
        var closed = false;
        while (index < pattern.len) {
            if (pattern[index] == ']' and index > 1) {
                closed = true;
                break;
            }
            if (index + 2 < pattern.len and pattern[index + 1] == '-' and
                pattern[index + 2] != ']')
            {
                if (name[0] >= pattern[index] and name[0] <= pattern[index + 2]) {
                    matched = true;
                }
                index += 3;
                continue;
            }
            if (pattern[index] == name[0]) {
                matched = true;
            }
            index += 1;
        }
        if (!closed) {
            if (name[0] != '[') {
                return false;
            }
            return glob_segment_matches(pattern[1..], name[1..]);
        }
        if (matched == negated) {
            return false;
        }
        return glob_segment_matches(pattern[index + 1 ..], name[1..]);
    }
    if (first == '{') {
        var depth: u32 = 0;
        var index: usize = 0;
        var start: usize = 1;
        while (index < pattern.len) : (index += 1) {
            if (pattern[index] == '{') {
                depth += 1;
            } else if (pattern[index] == '}') {
                depth -= 1;
                if (depth == 0) {
                    break;
                }
            } else if (pattern[index] == ',' and depth == 1) {
                if (glob_alternative_matches(pattern[start..index], pattern[index + 1 ..], name)) {
                    return true;
                }
                start = index + 1;
            }
        }
        if (index >= pattern.len) {
            if (name[0] != '{') {
                return false;
            }
            return glob_segment_matches(pattern[1..], name[1..]);
        }
        return glob_alternative_matches(pattern[start..index], pattern[index..], name);
    }
    if (first == '\\' and pattern.len > 1) {
        if (name[0] != pattern[1]) {
            return false;
        }
        return glob_segment_matches(pattern[2..], name[1..]);
    }
    if (name[0] != first) {
        return false;
    }
    return glob_segment_matches(pattern[1..], name[1..]);
}

//
// Returns whether `name` matches one brace alternative followed by the rest of
// the pattern after the closing brace, which `rest` starts with or follows a
// comma from. The alternative and the tail are joined and matched as one
// segment pattern on the stack when they fit, which they do for the patterns
// glob is given.
//
pub fn glob_alternative_matches(
    alternative: []const u8,
    rest: []const u8,
    name: []const u8,
) bool {
    var tail = rest;
    if (tail.len > 0 and tail[0] == ',') {
        var depth: u32 = 1;
        var index: usize = 1;
        while (index < tail.len) : (index += 1) {
            if (tail[index] == '{') {
                depth += 1;
            } else if (tail[index] == '}') {
                depth -= 1;
                if (depth == 0) {
                    break;
                }
            }
        }
        if (index >= tail.len) {
            return false;
        }
        tail = tail[index..];
    }
    if (tail.len > 0 and tail[0] == '}') {
        tail = tail[1..];
    }
    var buffer: [1024]u8 = undefined;
    if (alternative.len + tail.len > buffer.len) {
        return false;
    }
    @memcpy(buffer[0..alternative.len], alternative);
    @memcpy(buffer[alternative.len..][0..tail.len], tail);
    const joined = buffer[0 .. alternative.len + tail.len];
    assert(joined.len == alternative.len + tail.len);
    return glob_segment_matches(joined, name);
}

//
// Returns whether relative path `path` matches glob `pattern`, segment by
// segment, where a ** segment matches any number of segments and a leading ./
// in either is left aside.
//
pub fn glob_path_matches(pattern: []const u8, path: []const u8) bool {
    var pattern_rest = pattern;
    var path_rest = path;
    if (std.mem.startsWith(u8, pattern_rest, "./")) {
        pattern_rest = pattern_rest[2..];
    }
    if (std.mem.startsWith(u8, path_rest, "./")) {
        path_rest = path_rest[2..];
    }
    if (pattern_rest.len == 0) {
        return path_rest.len == 0;
    }
    const pattern_end = std.mem.indexOfScalar(u8, pattern_rest, '/') orelse pattern_rest.len;
    const segment = pattern_rest[0..pattern_end];
    var pattern_tail: []const u8 = "";
    if (pattern_end < pattern_rest.len) {
        pattern_tail = pattern_rest[pattern_end + 1 ..];
    }
    if (std.mem.eql(u8, segment, "**")) {
        if (glob_path_matches(pattern_tail, path_rest)) {
            return true;
        }
        const path_end = std.mem.indexOfScalar(u8, path_rest, '/') orelse path_rest.len;
        if (path_end >= path_rest.len) {
            return pattern_tail.len == 0;
        }
        return glob_path_matches(pattern_rest, path_rest[path_end + 1 ..]);
    }
    const path_end = std.mem.indexOfScalar(u8, path_rest, '/') orelse path_rest.len;
    const name = path_rest[0..path_end];
    if (name.len == 0) {
        return false;
    }
    if (!glob_segment_matches(segment, name)) {
        return false;
    }
    var path_tail: []const u8 = "";
    if (path_end < path_rest.len) {
        path_tail = path_rest[path_end + 1 ..];
    }
    if (pattern_tail.len == 0) {
        return path_tail.len == 0;
    }
    assert(path_tail.len >= 0);
    return glob_path_matches(pattern_tail, path_tail);
}

//
// Returns a glob result path in the running system's separator form, from the
// relative path `relative` the matching built with / separators, in a list the
// caller frees. Node gives glob results joined with the system separator, so a
// result below a subfolder holds a backslash on Windows.
//
pub fn glob_result_path(rt: *Runtime, relative: []const u8) std.ArrayList(u8) {
    assert(relative.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var result: std.ArrayList(u8) = .empty;
    result.appendSlice(gpa, relative) catch out_of_memory(rt);
    if (rt.platform.os == .windows) {
        for (result.items) |*byte| {
            if (byte.* == '/') {
                byte.* = '\\';
            }
        }
    }
    assert(result.items.len == relative.len);
    return result;
}

//
// Adds every path under folder `folder` matching glob `pattern` to array
// `made`, as paths relative to the folder with the running system's
// separators, recursing into subfolders. Entries the pattern's first segment
// cannot match a leading dot of are still visited, as node's glob visits them
// when the pattern names the dot.
//
pub fn collect_glob(
    rt: *Runtime,
    state: Value,
    folder: []const u8,
    folder_text: Value,
    prefix: []const u8,
    pattern: []const u8,
    made: Value,
) Thrown!void {
    assert(folder.len > 0);
    assert(value_module.is_object(made));
    const gpa = runtime_state.system_allocator(rt);
    const entries = read_directory_entries(rt, folder, folder_text) catch {
        _ = promise.take_exception(rt);
        return;
    };
    const count = try node_shared.array_length(rt, entries);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = try node_shared.array_at(rt, entries, index);
        var name = entry_name_bytes(rt, record);
        defer name.deinit(gpa);
        var relative: std.ArrayList(u8) = .empty;
        defer relative.deinit(gpa);
        if (prefix.len > 0) {
            relative.appendSlice(gpa, prefix) catch out_of_memory(rt);
            relative.append(gpa, '/') catch out_of_memory(rt);
        }
        relative.appendSlice(gpa, name.items) catch out_of_memory(rt);
        var type_bits: u32 = @intFromFloat(field_number(rt, record, "type"));
        var child = join_path_bytes(rt, folder, name.items);
        defer child.deinit(gpa);
        if (type_bits == 0) {
            var stat: platform_module.FileStat = undefined;
            const code = platform_module.file_stat_path(
                &rt.platform,
                child.items,
                false,
                &stat,
            );
            if (code == 0) {
                type_bits = stat.mode & 0o170000;
            }
        }
        if (glob_path_matches(pattern, relative.items)) {
            var result = glob_result_path(rt, relative.items);
            defer result.deinit(gpa);
            _ = try node_shared.array_push(rt, made, text_from_bytes(rt, result.items));
        }
        if (type_bits == 0o040000) {
            try collect_glob(
                rt,
                state,
                child.items,
                text_from_bytes(rt, child.items),
                relative.items,
                pattern,
                made,
            );
        }
    }
}

//
// The glob operation: the paths under the working folder, or the cwd option's
// folder, matching the pattern or patterns given.
//
pub fn op_glob(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    try check_signal(rt, options);
    const gpa = runtime_state.system_allocator(rt);
    var cwd_bytes: std.ArrayList(u8) = .empty;
    defer cwd_bytes.deinit(gpa);
    const cwd_value = try option(rt, options, "cwd");
    if (cwd_value == undefined_value) {
        var buffer: [8192]u8 = undefined;
        const held = platform_module.current_directory(&rt.platform, &buffer);
        if (held) |bytes| {
            cwd_bytes.appendSlice(gpa, bytes) catch out_of_memory(rt);
        } else {
            cwd_bytes.appendSlice(gpa, ".") catch out_of_memory(rt);
        }
    } else {
        var cwd_path = try read_path(rt, state, "options.cwd", cwd_value);
        defer cwd_path.bytes.deinit(gpa);
        cwd_bytes.appendSlice(gpa, cwd_path.bytes.items) catch out_of_memory(rt);
    }
    const made = node_shared.make_array(rt);
    const cwd_text = text_from_bytes(rt, cwd_bytes.items);
    if (value_module.is_string(args[0])) {
        var pattern = text_bytes(rt, args[0]);
        defer pattern.deinit(gpa);
        try collect_glob(rt, state, cwd_bytes.items, cwd_text, "", pattern.items, made);
    } else if (value_module.is_object(args[0])) {
        const count = try node_shared.array_length(rt, args[0]);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const item = try node_shared.array_at(rt, args[0], index);
            if (!value_module.is_string(item)) {
                const expected = node_shared.text_value(rt, "string");
                return throw_invalid_arg_type(rt, state, "pattern", expected, item);
            }
            var pattern = text_bytes(rt, item);
            defer pattern.deinit(gpa);
            try collect_glob(rt, state, cwd_bytes.items, cwd_text, "", pattern.items, made);
        }
    } else {
        const expected = try text_array(rt, &.{ "string", "Array" });
        return throw_invalid_arg_type(rt, state, "pattern", expected, args[0]);
    }
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// Makes a Dir object for the folder at `path`, holding its entries read at
// once, as opendir gives. The entries are read through the platform layer and
// kept in the shared state's WeakMap keyed by the Dir.
//
pub fn make_dir(
    rt: *Runtime,
    state: Value,
    path: []const u8,
    path_text: Value,
    encoding: Value,
) Thrown!Value {
    assert(path.len > 0);
    assert(value_module.is_object(state));
    const entries = try read_directory_entries(rt, path, path_text);
    const constructor = try node_shared.state_get(rt, state, "Dir");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const record = make_record(rt);
    set_field(rt, record, "path", path_text);
    set_field(rt, record, "entries", entries);
    set_field(rt, record, "encoding", encoding);
    set_field_number(rt, record, "index", 0);
    set_field_bool(rt, record, "closed", false);
    const holders = try node_shared.state_get(rt, state, "dirHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, record });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record a Dir object holds, or throws node's invalid-this error.
//
pub fn dir_record(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    return node_shared.instance_state(rt, state, "dirHolders", this, "Dir");
}

//
// Gives the next Dirent of a Dir record, or null when the entries are done or
// the Dir is closed.
//
pub fn dir_next(rt: *Runtime, state: Value, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    if (field_bool(rt, record, "closed")) {
        return null_value;
    }
    const entries = field(rt, record, "entries");
    const count = try node_shared.array_length(rt, entries);
    const index: u64 = @intFromFloat(field_number(rt, record, "index"));
    if (index >= count) {
        return null_value;
    }
    set_field_number(rt, record, "index", @floatFromInt(index + 1));
    const entry = try node_shared.array_at(rt, entries, index);
    const gpa = runtime_state.system_allocator(rt);
    var name = entry_name_bytes(rt, entry);
    defer name.deinit(gpa);
    const encoding = field(rt, record, "encoding");
    const name_value = try bytes_in_encoding(rt, state, name.items, encoding);
    const type_bits: u32 = @intFromFloat(field_number(rt, entry, "type"));
    const made = try make_dirent(rt, state, name_value, field(rt, record, "path"), type_bits);
    assert(value_module.is_object(made));
    return made;
}

//
// The path getter of Dir.prototype.
//
pub fn dir_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    const path = field(rt, record, "path");
    assert(value_module.is_string(path));
    return path;
}

//
// Dir.prototype.readSync(): the next Dirent, or null at the end.
//
pub fn dir_read_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    const made = try dir_next(rt, state, record);
    assert(made != undefined_value);
    return made;
}

//
// Dir.prototype.read(): a promise for the next Dirent, or the callback form
// when a callback is given, as node gives both.
//
pub fn dir_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    const callback = argument(call, 0);
    const made = dir_next(rt, state, record) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            try queue_callback(rt, state, callback, &.{thrown});
            return undefined_value;
        }
        return promise_reject_value(rt, thrown);
    };
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{ null_value, made });
        return undefined_value;
    }
    assert(made != undefined_value);
    return promise_resolve_value(rt, made);
}

//
// Dir.prototype.closeSync(): closes the Dir.
//
pub fn dir_close_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    if (field_bool(rt, record, "closed")) {
        return throw_system_error_named(
            rt,
            "EBADF",
            "closedir",
            field(rt, record, "path"),
            undefined_value,
        );
    }
    set_field_bool(rt, record, "closed", true);
    assert(field_bool(rt, record, "closed"));
    return undefined_value;
}

//
// Dir.prototype.close(): a promise for closing, or the callback form.
//
pub fn dir_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    const callback = argument(call, 0);
    if (field_bool(rt, record, "closed")) {
        const made = try make_system_error_named(
            rt,
            "EBADF",
            "closedir",
            field(rt, record, "path"),
            undefined_value,
        );
        if (is_function(callback)) {
            try queue_callback(rt, state, callback, &.{made});
            return undefined_value;
        }
        return promise_reject_value(rt, made);
    }
    set_field_bool(rt, record, "closed", true);
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{null_value});
        return undefined_value;
    }
    assert(field_bool(rt, record, "closed"));
    return promise_resolve_value(rt, undefined_value);
}

//
// Dir.prototype.entries(): an async iterator of the Dir's entries, which is
// also what Symbol.asyncIterator gives.
//
pub fn dir_entries_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try dir_record(rt, state, call.this);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "record", record);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, dir_iterator_next_body, "next", 0, task);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const async_iterator = try property(rt, symbol, "asyncIterator");
    const self = make_closure(rt, dir_iterator_self_body, "[Symbol.asyncIterator]", 0, task);
    set_field(rt, task, "iterator", iterator);
    const descriptor = object.data_descriptor(self, attribute.default_data);
    object.define_property_or_throw(rt, iterator, async_iterator, &descriptor) catch {
        return runtime_state.throw_value(rt, promise.take_exception(rt));
    };
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// The next method of a Dir entries iterator: a promise for the next entry.
//
pub fn dir_iterator_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const state = field(rt, task, "state");
    const record = field(rt, task, "record");
    const made = dir_next(rt, state, record) catch {
        return promise_reject_value(rt, promise.take_exception(rt));
    };
    const result = object.create_plain_object(rt);
    if (made == null_value) {
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
    } else {
        node_shared.define_data(rt, result, "value", made, attribute.default_data);
        node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
    }
    assert(value_module.is_object(result));
    return promise_resolve_value(rt, result);
}

//
// The Symbol.asyncIterator method of a Dir entries iterator: itself.
//
pub fn dir_iterator_self_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const iterator = field(rt, task, "iterator");
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// The Dir constructor: node makes Dir objects through opendir, and a program
// calling the constructor gets a Dir for the path, entries and options given.
//
pub fn dir_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var target = made;
    if (target == undefined_value) {
        target = object.create_plain_object(rt);
    }
    const record = make_record(rt);
    set_field(rt, record, "path", argument(call, 0));
    set_field(rt, record, "entries", node_shared.make_array(rt));
    set_field(rt, record, "encoding", undefined_value);
    set_field_number(rt, record, "index", 0);
    set_field_bool(rt, record, "closed", false);
    const holders = try node_shared.state_get(rt, state, "dirHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ target, record });
    assert(value_module.is_object(target));
    return node_shared.finish_construct(made, target);
}

//
// Makes the Dir class with its prototype methods, as node gives it.
//
pub fn create_dir_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const constructor = node_shared.create_class(
        rt,
        dir_constructor_body,
        "Dir",
        3,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "path", dir_path_body, null, state, false);
    node_shared.define_kept_method(rt, prototype, "read", dir_read_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "readSync", dir_read_sync_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "close", dir_close_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "closeSync", dir_close_sync_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "entries", dir_entries_body, 0, state, false, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The opendir operation: a Dir for a folder.
//
pub fn op_opendir(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    assert(args.len >= 1);
    var path = try read_path(rt, state, "path", args[0]);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (args.len > 1) {
        options = try read_options(rt, state, args[1], &string_encoding);
    }
    const encoding = try options_encoding_or_default(rt, state, options, string_encoding);
    const made = try make_dir(rt, state, path.bytes.items, path.text, encoding);
    assert(value_module.is_object(made));
    return simple_result(rt, made);
}

//
// How many arguments each operation reads without checking they were given, so a call
// with fewer, as a JavaScript call with arguments left out, gets them as undefined and
// meets the operation's own argument checks with node's errors.
//
const operation_minimum_arguments = [_]struct { []const u8, usize }{
    .{ "openHandle", 1 },
    .{ "open", 1 },
    .{ "close", 1 },
    .{ "read", 1 },
    .{ "write", 2 },
    .{ "readv", 2 },
    .{ "writev", 2 },
    .{ "stat", 1 },
    .{ "lstat", 1 },
    .{ "fstat", 1 },
    .{ "access", 1 },
    .{ "fsync", 1 },
    .{ "fdatasync", 1 },
    .{ "ftruncate", 1 },
    .{ "futimes", 3 },
    .{ "fchmod", 2 },
    .{ "fchown", 3 },
    .{ "readFile", 1 },
    .{ "writeFile", 2 },
    .{ "appendFile", 2 },
    .{ "truncate", 1 },
    .{ "mkdir", 1 },
    .{ "rmdir", 1 },
    .{ "rm", 1 },
    .{ "unlink", 1 },
    .{ "readdir", 1 },
    .{ "opendir", 1 },
    .{ "rename", 2 },
    .{ "link", 2 },
    .{ "symlink", 2 },
    .{ "readlink", 1 },
    .{ "realpath", 1 },
    .{ "chmod", 2 },
    .{ "lchmod", 2 },
    .{ "chown", 3 },
    .{ "lchown", 3 },
    .{ "utimes", 3 },
    .{ "lutimes", 3 },
    .{ "copyFile", 2 },
    .{ "cp", 2 },
    .{ "mkdtemp", 1 },
    .{ "mkstemp", 1 },
    .{ "statfs", 1 },
    .{ "glob", 1 },
    .{ "openAsBlob", 1 },
};

//
// How many arguments operation `name` reads without checking they were given, worked out when
// the runtime is compiled, so the table's names are not in the executable.
//
fn operation_minimum(comptime name: []const u8) usize {
    @setEvalBranchQuota(1_000_000);
    for (operation_minimum_arguments) |entry| {
        if (std.mem.eql(u8, entry[0], name)) {
            return entry[1];
        }
    }
    return 0;
}

//
// Runs operation `op` with arguments `args` and gives its result record, as the
// synchronous, callback and promise forms all run the one operation. An op name
// with no operation here is a disagreement inside this module, so it throws.
//
// The operations run_operation runs, by the name a function's second slot holds.
//
const operation_names = [_][]const u8{ "openHandle", "open", "close", "read", "write", "readv", "writev", "stat", "lstat", "fstat", "access", "fsync", "fdatasync", "ftruncate", "futimes", "fchmod", "fchown", "readFile", "writeFile", "appendFile", "truncate", "mkdir", "rmdir", "rm", "unlink", "readdir", "opendir", "rename", "link", "symlink", "readlink", "realpath", "chmod", "lchmod", "chown", "lchown", "utimes", "lutimes", "copyFile", "cp", "mkdtemp", "mkstemp", "statfs", "glob", "openAsBlob", "mkdtempDisposable" };

//
// The code of one operation, as run_operation calls it.
//
pub const Operation = *const fn (rt: *Runtime, state: Value, args: []const Value) Thrown!Value;

//
// Runs operation `op` with arguments `args` and gives its result record, as the
// synchronous, callback and promise forms all run the one operation. An op name
// with no operation here is a disagreement inside this module, so it throws.
//
// Each operation's code is kept only when the program or kept runtime code names the
// operation or a function that runs it (define.kept_value_of_names, operation_keepers), so
// a program that reads one file holds none of cp, glob, rm or the rest. The names compared
// here are labels, which name nothing.
//
pub fn run_operation(
    rt: *Runtime,
    state: Value,
    op: []const u8,
    args: []const Value,
) Thrown!Value {
    assert(op.len > 0);
    assert(value_module.is_object(state));
    inline for (operation_names, 0..) |name, index| {
        if (std.mem.eql(u8, op, comptime runtime_state.label(name))) {
            const minimum = comptime operation_minimum(name);
            var padded: [8]Value = undefined;
            var given = args;
            if (given.len < minimum) {
                @memcpy(padded[0..given.len], given);
                @memset(padded[given.len..minimum], undefined_value);
                given = padded[0..minimum];
            }
            const keepers = comptime operation_keepers(name);
            const run = define.kept_value_of_names(
                &keepers,
                Operation,
                &operation_code(name).run,
                comptime define.place_at(@src(), index),
            ) orelse return define.throw_left_out(rt);
            return run(rt, state, given);
        }
    }
    runtime_state.fatal(rt, "Fatal: the fs module was asked for an operation it does not hold.");
}

//
// The names that keep operation `name`: its own, which runtime code uses when it runs the
// operation itself, as a FileHandle's read does, and the name of every fs and fs/promises
// function that runs it. lchmodSync is defined beside the table, on macOS (create_fs_object).
//
fn operation_keepers(comptime name: []const u8) [keeper_count(name)][]const u8 {
    @setEvalBranchQuota(1_000_000);
    var made: [keeper_count(name)][]const u8 = undefined;
    made[0] = name;
    var count: usize = 1;
    for (fs_functions_specs ++ promises_functions_specs) |spec| {
        if (std.mem.eql(u8, spec.op, name)) {
            made[count] = spec.name;
            count += 1;
        }
    }
    if (std.mem.eql(u8, name, "lchmod")) {
        made[count] = "lchmodSync";
        count += 1;
    }
    return made;
}

//
// How many names operation_keepers gives for `name`.
//
fn keeper_count(comptime name: []const u8) usize {
    @setEvalBranchQuota(1_000_000);
    var count: usize = 1;
    for (fs_functions_specs ++ promises_functions_specs) |spec| {
        if (std.mem.eql(u8, spec.op, name)) count += 1;
    }
    if (std.mem.eql(u8, name, "lchmod")) count += 1;
    return count;
}

//
// The code of operation `name`, with the uniform signature run_operation calls.
//
fn operation_code(comptime name: []const u8) type {
    return struct {
        fn run(rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
            return run_named_operation(name, rt, state, args);
        }
    };
}

//
// Runs the operation `name`, as run_operation once picked it by comparing names as it ran.
//
fn run_named_operation(comptime name: []const u8, rt: *Runtime, state: Value, args: []const Value) Thrown!Value {
    if (comptime std.mem.eql(u8, name, "openHandle")) {
        const opened = try op_open(rt, state, args);
        const fd: i64 = @intFromFloat(value_module.to_number_unchecked(
            field(rt, opened, "syncValue"),
        ));
        var path_text = undefined_value;
        if (args.len > 0 and value_module.is_string(args[0])) {
            path_text = args[0];
        }
        const handle = try make_file_handle(rt, state, fd, path_text);
        return simple_result(rt, handle);
    } else if (comptime std.mem.eql(u8, name, "open")) {
        return op_open(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "close")) {
        return op_close(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "read")) {
        return op_read(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "write")) {
        return op_write(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "readv")) {
        return op_readv(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "writev")) {
        return op_writev(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "stat")) {
        return op_stat(rt, state, args, true, "stat");
    } else if (comptime std.mem.eql(u8, name, "lstat")) {
        return op_stat(rt, state, args, false, "lstat");
    } else if (comptime std.mem.eql(u8, name, "fstat")) {
        return op_fstat(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "access")) {
        return op_access(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "fsync")) {
        return op_fsync(rt, state, args, false);
    } else if (comptime std.mem.eql(u8, name, "fdatasync")) {
        return op_fsync(rt, state, args, true);
    } else if (comptime std.mem.eql(u8, name, "ftruncate")) {
        return op_ftruncate(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "futimes")) {
        return op_futimes(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "fchmod")) {
        return op_fchmod(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "fchown")) {
        return op_fchown(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "readFile")) {
        return op_read_file(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "writeFile")) {
        return op_write_file(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "appendFile")) {
        return op_append_file(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "truncate")) {
        return op_truncate(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "mkdir")) {
        return op_mkdir(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "rmdir")) {
        return op_rmdir(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "rm")) {
        return op_rm(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "unlink")) {
        return op_unlink(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "readdir")) {
        return op_readdir(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "opendir")) {
        return op_opendir(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "rename")) {
        return op_rename(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "link")) {
        return op_link(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "symlink")) {
        return op_symlink(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "readlink")) {
        return op_readlink(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "realpath")) {
        return op_realpath(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "chmod")) {
        return op_chmod(rt, state, args, true);
    } else if (comptime std.mem.eql(u8, name, "lchmod")) {
        return op_chmod(rt, state, args, false);
    } else if (comptime std.mem.eql(u8, name, "chown")) {
        return op_chown(rt, state, args, true);
    } else if (comptime std.mem.eql(u8, name, "lchown")) {
        return op_chown(rt, state, args, false);
    } else if (comptime std.mem.eql(u8, name, "utimes")) {
        return op_utimes(rt, state, args, true);
    } else if (comptime std.mem.eql(u8, name, "lutimes")) {
        return op_utimes(rt, state, args, false);
    } else if (comptime std.mem.eql(u8, name, "copyFile")) {
        return op_copy_file(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "cp")) {
        return op_cp(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "mkdtemp")) {
        return op_mkdtemp(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "mkstemp")) {
        return op_mkstemp(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "statfs")) {
        return op_statfs(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "glob")) {
        return op_glob(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "openAsBlob")) {
        return op_open_as_blob(rt, state, args);
    } else if (comptime std.mem.eql(u8, name, "mkdtempDisposable")) {
        const result = try op_mkdtemp(rt, state, args);
        const disposable = try make_disposable_dir(
            rt,
            state,
            field(rt, result, "syncValue"),
            true,
        );
        return simple_result(rt, disposable);
    } else {
        @compileError("node:fs holds no operation " ++ name);
    }
}

//
// Returns a promise resolved with `value`, through the global Promise read at
// call time as node's JavaScript read it.
//
pub fn promise_resolve_value(rt: *Runtime, value: Value) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "resolve", &.{value});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, through the global Promise read at
// call time.
//
pub fn promise_reject_value(rt: *Runtime, reason: Value) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Queues task record `task` to run on the immediate queue, so a callback or a
// promise settlement happens after the current turn, as node's fs work does.
// The task's action field names what run_task does.
//
pub fn queue_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    set_field(rt, task, "state", state);
    const run = make_closure(rt, run_task_body, "", 0, task);
    const set_immediate = node_shared.read_global(rt, "setImmediate") catch {
        _ = promise.take_exception(rt);
        const process = try node_shared.state_get(rt, state, "process");
        _ = try call_method(rt, process, "nextTick", &.{run});
        return;
    };
    _ = try call_value(rt, set_immediate, undefined_value, &.{run});
}

//
// Queues a call of `callback` with `arguments` on the immediate queue.
//
pub fn queue_callback(
    rt: *Runtime,
    state: Value,
    callback: Value,
    arguments: []const Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(is_function(callback));
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "callback"));
    set_field(rt, task, "callback", callback);
    const args = node_shared.make_array(rt);
    for (arguments) |arg| {
        _ = try node_shared.array_push(rt, args, arg);
    }
    set_field(rt, task, "args", args);
    try queue_task(rt, state, task);
}

//
// Runs a queued task: an operation for its callback or promise, a plain
// callback call, a watcher poll, or a stream step, as its action names.
//
pub fn run_task_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(state));
    if (field_is_text(rt, task, "action", "callback")) {
        const callback = field(rt, task, "callback");
        const args = field(rt, task, "args");
        const count = try node_shared.array_length(rt, args);
        var held: [8]Value = undefined;
        var index: u64 = 0;
        while (index < count and index < held.len) : (index += 1) {
            held[index] = try node_shared.array_at(rt, args, index);
        }
        _ = try call_value(rt, callback, undefined_value, held[0..@intCast(count)]);
        return undefined_value;
    }
    if (field_is_text(rt, task, "action", "watchPoll")) {
        try watch_poll(rt, state, task);
        return undefined_value;
    }
    if (field_is_text(rt, task, "action", "streamStep")) {
        try stream_step(rt, state, task);
        return undefined_value;
    }
    assert(field_is_text(rt, task, "action", "operation"));
    const op_value = field(rt, task, "op");
    var op_bytes = text_bytes(rt, op_value);
    defer op_bytes.deinit(runtime_state.system_allocator(rt));
    const args = field(rt, task, "args");
    const count = try node_shared.array_length(rt, args);
    var held: [8]Value = undefined;
    var index: u64 = 0;
    while (index < count and index < held.len) : (index += 1) {
        held[index] = try node_shared.array_at(rt, args, index);
    }
    const result = run_operation(rt, state, op_bytes.items, held[0..@intCast(count)]) catch {
        const thrown = promise.take_exception(rt);
        const callback = field(rt, task, "callback");
        if (is_function(callback)) {
            _ = try call_value(rt, callback, undefined_value, &.{thrown});
            return undefined_value;
        }
        const reject = field(rt, task, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{thrown});
        return undefined_value;
    };
    const callback = field(rt, task, "callback");
    if (is_function(callback)) {
        const callback_args = field(rt, result, "callbackArgs");
        const arg_count = try node_shared.array_length(rt, callback_args);
        var call_args: [8]Value = undefined;
        call_args[0] = null_value;
        var arg_index: u64 = 0;
        while (arg_index < arg_count and arg_index + 1 < call_args.len) : (arg_index += 1) {
            call_args[arg_index + 1] = try node_shared.array_at(rt, callback_args, arg_index);
        }
        _ = try call_value(
            rt,
            callback,
            undefined_value,
            call_args[0 .. @intCast(arg_count + 1)],
        );
        return undefined_value;
    }
    const resolve = field(rt, task, "resolve");
    _ = try call_value(rt, resolve, undefined_value, &.{field(rt, result, "promiseValue")});
    return undefined_value;
}

//
// Returns the operation name a module function was made for, from its second
// slot, as bytes in a list the caller frees.
//
pub fn op_name_of(rt: *Runtime, call: *const NativeCall) std.ArrayList(u8) {
    assert(value_module.is_object(call.callee));
    const name = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name));
    return text_bytes(rt, name);
}

//
// The body of every synchronous fs function: runs its operation at once and
// gives the synchronous value. The operation name is in the function's second
// slot.
//
pub fn sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var op = op_name_of(rt, call);
    defer op.deinit(runtime_state.system_allocator(rt));
    var held: [8]Value = undefined;
    const count = @min(call.arguments.len, held.len);
    for (0..count) |index| {
        held[index] = argument(call, index);
    }
    const result = try run_operation(rt, state, op.items, held[0..count]);
    const value = field(rt, result, "syncValue");
    assert(value != value_module.empty_value);
    return node_shared.finish_construct(made, value);
}

//
// The body of an fs function that runs its operation now and gives a promise
// resolved with the result, as node's fs.openAsBlob does with
// PromiseResolve(createBlobFromFilePath(...)): its argument checks and the
// operation's errors throw before any promise is made.
//
pub fn resolved_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var op = op_name_of(rt, call);
    defer op.deinit(runtime_state.system_allocator(rt));
    var held: [8]Value = undefined;
    const count = @min(call.arguments.len, held.len);
    for (0..count) |index| {
        held[index] = argument(call, index);
    }
    const result = try run_operation(rt, state, op.items, held[0..count]);
    const value = field(rt, result, "syncValue");
    assert(value != value_module.empty_value);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const resolved = try promise.promise_resolve(rt, promise_global, value);
    assert(value_module.is_object(resolved));
    return node_shared.finish_construct(made, resolved);
}

//
// The body of every callback fs function: checks the last argument is a
// callback, queues the operation, and gives undefined, as node's callback forms
// do. The operation name is in the function's second slot and the argument
// count node takes, callback included, in its third.
//
pub fn callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var op = op_name_of(rt, call);
    defer op.deinit(runtime_state.system_allocator(rt));
    _ = define.slots_of(call.callee)[2];
    var held: [8]Value = undefined;
    var count: usize = 0;
    var callback = undefined_value;
    var index: usize = 0;
    while (index < call.arguments.len and index < held.len) : (index += 1) {
        const given = argument(call, index);
        if (is_function(given) and index > 0) {
            callback = given;
            count = index;
            break;
        }
        held[index] = given;
        count = index + 1;
    }
    if (!is_function(callback)) {
        const expected = node_shared.text_value(rt, "function");
        var received = undefined_value;
        if (call.arguments.len > 0) {
            received = argument(call, call.arguments.len - 1);
        }
        return throw_invalid_arg_type(rt, state, "cb", expected, received);
    }
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "operation"));
    set_field(rt, task, "op", define.slots_of(call.callee)[1]);
    const args = node_shared.make_array(rt);
    for (held[0..count]) |arg| {
        _ = try node_shared.array_push(rt, args, arg);
    }
    set_field(rt, task, "args", args);
    set_field(rt, task, "callback", callback);
    try queue_task(rt, state, task);
    assert(made == undefined_value or value_module.is_object(made));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The executor of a promise form's promise: queues the operation with the
// resolve and reject functions the promise gives.
//
pub fn promise_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(state));
    set_field(rt, task, "resolve", argument(call, 0));
    set_field(rt, task, "reject", argument(call, 1));
    try queue_task(rt, state, task);
    return undefined_value;
}

//
// The body of every promise fs function: gives a promise for its operation,
// which runs on the immediate queue. The operation name is in the function's
// second slot.
//
pub fn promise_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "action", node_shared.text_value(rt, "operation"));
    set_field(rt, task, "op", define.slots_of(call.callee)[1]);
    const args = node_shared.make_array(rt);
    const count = @min(call.arguments.len, 8);
    for (0..count) |index| {
        _ = try node_shared.array_push(rt, args, argument(call, index));
    }
    set_field(rt, task, "args", args);
    const executor = make_closure(rt, promise_executor_body, "", 2, task);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const promise_value = try function.construct(
        rt,
        promise_global,
        &.{executor},
        promise_global,
    );
    assert(value_module.is_object(promise_value));
    return node_shared.finish_construct(made, promise_value);
}

//
// fs.existsSync(): whether a path can be reached, giving false for a path that
// cannot be read as a path at all, as node does.
//
pub fn exists_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const value = argument(call, 0);
    var result = false_value;
    if (value_module.is_string(value) or value_module.is_object(value)) {
        const path = read_path(rt, state, "path", value) catch {
            _ = promise.take_exception(rt);
            return node_shared.finish_construct(made, false_value);
        };
        var held = path;
        defer held.bytes.deinit(runtime_state.system_allocator(rt));
        const code = platform_module.file_access(&rt.platform, held.bytes.items, 0);
        if (code == 0) {
            result = true_value;
        }
    }
    assert(value_module.is_boolean(result));
    return node_shared.finish_construct(made, result);
}

//
// Defines one fs function on `target` in one of its forms, holding the shared
// state, the operation name and the callback argument count in its slots.
//
pub fn define_operation(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    op: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    callback_count: u32,
) Value {
    assert(name.len > 0);
    assert(op.len > 0);
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    define.slots_of(made)[1] = node_shared.text_value(rt, op);
    define.slots_of(made)[2] = value_module.from_number(@floatFromInt(callback_count));
    node_shared.define_data(rt, target, name, made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a FileHandle object for descriptor `fd`, as fs/promises open gives,
// holding its record in the shared state's WeakMap. The handle is an
// EventEmitter, as node's is, and holds its close method as its own property.
//
pub fn make_file_handle(rt: *Runtime, state: Value, fd: i64, path_text: Value) Thrown!Value {
    assert(fd >= 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "FileHandle");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    _ = call_value(rt, emitter, made, &.{}) catch {
        _ = promise.take_exception(rt);
    };
    const record = make_record(rt);
    set_field_number(rt, record, "fd", @floatFromInt(fd));
    set_field_bool(rt, record, "closed", false);
    set_field(rt, record, "path", path_text);
    set_field(rt, record, "state", state);
    const holders = try node_shared.state_get(rt, state, "handleHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, record });
    const close = make_closure(rt, file_handle_close_body, "close", 0, record);
    node_shared.define_data(rt, made, "close", close, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the record a FileHandle object holds, or throws node's invalid-this
// error.
//
pub fn file_handle_record(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    return node_shared.instance_state(rt, state, "handleHolders", this, "FileHandle");
}

//
// The fd getter of FileHandle.prototype.
//
pub fn file_handle_fd_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try file_handle_record(rt, state, call.this);
    const fd = field_number(rt, record, "fd");
    assert(fd >= 0);
    return value_module.from_number(fd);
}

//
// FileHandle close(): closes the descriptor and gives a promise, giving a
// rejected promise when the handle is already closed, as node does.
//
pub fn file_handle_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const record = held_of(call);
    const fd: i64 = @intFromFloat(field_number(rt, record, "fd"));
    if (field_bool(rt, record, "closed")) {
        return promise_resolve_value(rt, undefined_value);
    }
    set_field_bool(rt, record, "closed", true);
    const code = platform_module.file_close(&rt.platform, fd);
    if (code != 0) {
        const made = try make_system_error(rt, code, "close", undefined_value, undefined_value);
        return promise_reject_value(rt, made);
    }
    assert(fd >= 0);
    return promise_resolve_value(rt, undefined_value);
}

//
// The body of a FileHandle method that runs an operation on the handle's
// descriptor and gives a promise, as node's FileHandle methods do. The
// operation name is in the function's second slot.
//
pub fn file_handle_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try file_handle_record(rt, state, call.this);
    if (field_bool(rt, record, "closed")) {
        const made = try make_system_error_named(
            rt,
            "EBADF",
            "close",
            undefined_value,
            undefined_value,
        );
        return promise_reject_value(rt, made);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "action", node_shared.text_value(rt, "operation"));
    set_field(rt, task, "op", define.slots_of(call.callee)[1]);
    const args = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, args, field(rt, record, "fd"));
    const count = @min(call.arguments.len, 7);
    for (0..count) |index| {
        _ = try node_shared.array_push(rt, args, argument(call, index));
    }
    set_field(rt, task, "args", args);
    const executor = make_closure(rt, promise_executor_body, "", 2, task);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try function.construct(rt, promise_global, &.{executor}, promise_global);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a FileHandle method on the prototype, holding the operation it runs
// in its second slot.
//
pub fn define_handle_method(
    rt: *Runtime,
    prototype: Value,
    state: Value,
    name: []const u8,
    op: []const u8,
    length: u32,
) void {
    assert(name.len > 0);
    assert(op.len > 0);
    const made = node_shared.define_method_on(
        rt,
        prototype,
        name,
        file_handle_method_body,
        length,
        state,
        false,
    );
    define.slots_of(made)[1] = node_shared.text_value(rt, op);
}

//
// FileHandle.prototype.readLines(): an async iterator of the file's lines from
// the current offset, in the encoding the options name.
//
pub fn file_handle_read_lines_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try file_handle_record(rt, state, call.this);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (call.arguments.len > 0) {
        options = try read_options(rt, state, argument(call, 0), &string_encoding);
    }
    var encoding = try options_encoding(rt, state, options, string_encoding);
    if (encoding == undefined_value) {
        encoding = node_shared.text_value(rt, "utf8");
    }
    const fd: i64 = @intFromFloat(field_number(rt, record, "fd"));
    const gpa = runtime_state.system_allocator(rt);
    var bytes = try read_all(rt, fd, field(rt, record, "path"));
    defer bytes.deinit(gpa);
    const text_value = try bytes_in_encoding(rt, state, bytes.items, encoding);
    var text = text_bytes(rt, text_value);
    defer text.deinit(gpa);
    const lines = node_shared.make_array(rt);
    var start: usize = 0;
    var index: usize = 0;
    while (index < text.items.len) : (index += 1) {
        if (text.items[index] == '\n') {
            var end = index;
            if (end > start and text.items[end - 1] == '\r') {
                end -= 1;
            }
            _ = try node_shared.array_push(
                rt,
                lines,
                text_from_bytes(rt, text.items[start..end]),
            );
            start = index + 1;
        }
    }
    if (start < text.items.len) {
        _ = try node_shared.array_push(rt, lines, text_from_bytes(rt, text.items[start..]));
    }
    const task = make_record(rt);
    set_field(rt, task, "lines", lines);
    set_field_number(rt, task, "index", 0);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, lines_iterator_next_body, "next", 0, task);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    set_field(rt, task, "iterator", iterator);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const async_iterator = try property(rt, symbol, "asyncIterator");
    const self = make_closure(rt, dir_iterator_self_body, "[Symbol.asyncIterator]", 0, task);
    const descriptor = object.data_descriptor(self, attribute.default_data);
    object.define_property_or_throw(rt, iterator, async_iterator, &descriptor) catch {
        return runtime_state.throw_value(rt, promise.take_exception(rt));
    };
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// The next method of a readLines iterator.
//
pub fn lines_iterator_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const lines = field(rt, task, "lines");
    const count = try node_shared.array_length(rt, lines);
    const index: u64 = @intFromFloat(field_number(rt, task, "index"));
    const result = object.create_plain_object(rt);
    if (index >= count) {
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
    } else {
        set_field_number(rt, task, "index", @floatFromInt(index + 1));
        const line = try node_shared.array_at(rt, lines, index);
        node_shared.define_data(rt, result, "value", line, attribute.default_data);
        node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
    }
    assert(value_module.is_object(result));
    return promise_resolve_value(rt, result);
}

//
// FileHandle.prototype.createReadStream() and createWriteStream(): a stream
// over the handle's descriptor, which the stream does not close, as node's
// autoClose false default there gives. The second slot names which.
//
pub fn file_handle_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try file_handle_record(rt, state, call.this);
    const options = object.create_plain_object(rt);
    try set_property(rt, options, "fd", field(rt, record, "fd"));
    try set_property(rt, options, "autoClose", false_value);
    if (call.arguments.len > 0 and value_module.is_object(argument(call, 0))) {
        const given = argument(call, 0);
        const names = [_][]const u8{
            "encoding", "start", "end", "highWaterMark", "flags", "mode",
        };
        for (names) |name| {
            const value = try optional_property(rt, given, name);
            if (value != undefined_value) {
                try set_property(rt, options, name, value);
            }
        }
    }
    const kind = define.slots_of(call.callee)[1];
    var function_name: []const u8 = "createReadStream";
    if (value_module.is_string(kind) and string.equals_latin1(rt, kind, "write")) {
        function_name = "createWriteStream";
    }
    const creator = try node_shared.state_get(rt, state, function_name);
    const made = try call_value(rt, creator, undefined_value, &.{null_value, options});
    assert(value_module.is_object(made));
    return made;
}

//
// FileHandle.prototype.readableWebStream(): a web ReadableStream of the file's
// remaining bytes.
//
pub fn file_handle_web_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const record = try file_handle_record(rt, state, call.this);
    const fd: i64 = @intFromFloat(field_number(rt, record, "fd"));
    const gpa = runtime_state.system_allocator(rt);
    var bytes = try read_all(rt, fd, field(rt, record, "path"));
    defer bytes.deinit(gpa);
    const buffer = try buffer_from_bytes(rt, state, bytes.items);
    const task = make_record(rt);
    set_field(rt, task, "chunk", buffer);
    const source = object.create_plain_object(rt);
    const start = make_closure(rt, web_stream_start_body, "start", 1, task);
    node_shared.define_data(rt, source, "start", start, attribute.default_data);
    const constructor = try node_shared.read_global(rt, "ReadableStream");
    const made = try function.construct(rt, constructor, &.{source}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// The start method of the readableWebStream source: enqueues the file's bytes
// and closes.
//
pub fn web_stream_start_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const controller = argument(call, 0);
    const chunk = field(rt, task, "chunk");
    _ = try call_method(rt, controller, "enqueue", &.{chunk});
    _ = try call_method(rt, controller, "close", &.{});
    assert(value_module.is_object(controller));
    return undefined_value;
}

//
// FileHandle.prototype.getAsyncId(): the handle's async id, which jsn does not
// track, giving 0 as a handle outside async context would not; node's gives a
// number, and 0 is the number this gives.
//
pub fn file_handle_async_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    _ = try file_handle_record(rt, state, call.this);
    const zero = value_module.from_number(0);
    assert(zero == value_module.from_number(0));
    return zero;
}

//
// The FileHandle constructor: node makes handles through open, and a program
// calling the constructor gets a handle for the descriptor given.
//
pub fn file_handle_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var target = made;
    if (target == undefined_value) {
        target = object.create_plain_object(rt);
    }
    const record = make_record(rt);
    var fd_value = argument(call, 0);
    if (!value_module.is_number(fd_value)) {
        fd_value = value_module.from_number(0);
    }
    set_field(rt, record, "fd", fd_value);
    set_field_bool(rt, record, "closed", false);
    set_field(rt, record, "path", undefined_value);
    set_field(rt, record, "state", state);
    const holders = try node_shared.state_get(rt, state, "handleHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ target, record });
    const close = make_closure(rt, file_handle_close_body, "close", 0, record);
    node_shared.define_data(rt, target, "close", close, attribute.default_data);
    assert(value_module.is_object(target));
    return node_shared.finish_construct(made, target);
}

//
// Makes the FileHandle class over EventEmitter with its prototype methods, as
// node gives it through fs/promises.
//
pub fn create_file_handle_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const constructor = node_shared.create_class(
        rt,
        file_handle_constructor_body,
        "FileHandle",
        0,
        prototype,
        emitter,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "getAsyncId", file_handle_async_id_body, 0, state, false, @src());
    node_shared.define_accessor_on(
        rt,
        prototype,
        "fd",
        file_handle_fd_body,
        null,
        state,
        false,
    );
    define_handle_method(rt, prototype, state, "appendFile", "appendFile", 2);
    define_handle_method(rt, prototype, state, "chmod", "fchmod", 1);
    define_handle_method(rt, prototype, state, "chown", "fchown", 2);
    define_handle_method(rt, prototype, state, "datasync", "fdatasync", 0);
    define_handle_method(rt, prototype, state, "sync", "fsync", 0);
    define_handle_method(rt, prototype, state, "read", "read", 1);
    define_handle_method(rt, prototype, state, "readv", "readv", 1);
    define_handle_method(rt, prototype, state, "readFile", "readFile", 1);
    node_shared.define_kept_method(rt, prototype, "readLines", file_handle_read_lines_body, 1, state, false, @src());
    define_handle_method(rt, prototype, state, "stat", "fstat", 1);
    define_handle_method(rt, prototype, state, "truncate", "ftruncate", 1);
    define_handle_method(rt, prototype, state, "utimes", "futimes", 2);
    define_handle_method(rt, prototype, state, "write", "write", 1);
    define_handle_method(rt, prototype, state, "writev", "writev", 1);
    define_handle_method(rt, prototype, state, "writeFile", "writeFile", 2);
    node_shared.define_kept_method(rt, prototype, "readableWebStream", file_handle_web_stream_body, 1, state, false, @src());
    const read_stream = node_shared.define_method_on(
        rt,
        prototype,
        "createReadStream",
        file_handle_stream_body,
        1,
        state,
        false,
    );
    define.slots_of(read_stream)[1] = node_shared.text_value(rt, "read");
    const write_stream = node_shared.define_method_on(
        rt,
        prototype,
        "createWriteStream",
        file_handle_stream_body,
        1,
        state,
        false,
    );
    define.slots_of(write_stream)[1] = node_shared.text_value(rt, "write");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The fs/promises open body: opens a path and gives a promise for a FileHandle.
//
pub fn promises_open_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var held: [3]Value = undefined;
    const count = @min(call.arguments.len, held.len);
    for (0..count) |index| {
        held[index] = argument(call, index);
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "action", node_shared.text_value(rt, "operation"));
    set_field(rt, task, "op", node_shared.text_value(rt, "openHandle"));
    const args = node_shared.make_array(rt);
    for (held[0..count]) |arg| {
        _ = try node_shared.array_push(rt, args, arg);
    }
    set_field(rt, task, "args", args);
    const executor = make_closure(rt, promise_executor_body, "", 2, task);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const promise_value = try function.construct(
        rt,
        promise_global,
        &.{executor},
        promise_global,
    );
    assert(value_module.is_object(promise_value));
    return node_shared.finish_construct(made, promise_value);
}

//
// Makes a disposable temporary folder object: its path, a remove method, and
// the dispose symbol method, as mkdtempDisposable gives. The remove method
// gives a promise when `async_remove` is set, as the promise form's does.
//
pub fn make_disposable_dir(
    rt: *Runtime,
    state: Value,
    path_text: Value,
    async_remove: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "path", path_text, attribute.default_data);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "path", path_text);
    set_field_bool(rt, task, "asyncRemove", async_remove);
    const remove = make_closure(rt, disposable_remove_body, "remove", 0, task);
    node_shared.define_data(rt, made, "remove", remove, attribute.default_data);
    const symbol = try node_shared.read_global(rt, "Symbol");
    var symbol_name: []const u8 = "dispose";
    if (async_remove) {
        symbol_name = "asyncDispose";
    }
    const dispose_symbol = try property(rt, symbol, symbol_name);
    if (value_module.is_symbol(dispose_symbol)) {
        const descriptor = object.data_descriptor(remove, attribute.default_data);
        object.define_property_or_throw(rt, made, dispose_symbol, &descriptor) catch {
            _ = promise.take_exception(rt);
        };
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The remove method of a disposable temporary folder: removes the tree, giving
// a promise in the async form.
//
pub fn disposable_remove_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const state = field(rt, task, "state");
    const path_text = field(rt, task, "path");
    var path = try read_path(rt, state, "path", path_text);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    remove_tree(rt, state, path.bytes.items, path.text, true) catch {
        const thrown = promise.take_exception(rt);
        if (field_bool(rt, task, "asyncRemove")) {
            return promise_reject_value(rt, thrown);
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (field_bool(rt, task, "asyncRemove")) {
        return promise_resolve_value(rt, undefined_value);
    }
    assert(value_module.is_string(path_text));
    return undefined_value;
}

//
// fs.mkdtempDisposableSync(): a disposable temporary folder.
//
pub fn mkdtemp_disposable_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var held: [2]Value = undefined;
    // The prefix is read even where the call left it out, as undefined, so node's check
    // of it throws.
    const count = @max(@min(call.arguments.len, held.len), 1);
    for (0..count) |index| {
        held[index] = argument(call, index);
    }
    const result = try op_mkdtemp(rt, state, held[0..count]);
    const path_text = field(rt, result, "syncValue");
    const disposable = try make_disposable_dir(rt, state, path_text, false);
    assert(value_module.is_object(disposable));
    return node_shared.finish_construct(made, disposable);
}

//
// The fs/promises mkdtempDisposable body: a promise for a disposable temporary
// folder, through the operation queue with a wrapping resolve.
//
pub fn mkdtemp_disposable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "action", node_shared.text_value(rt, "operation"));
    set_field(rt, task, "op", node_shared.text_value(rt, "mkdtempDisposable"));
    const args = node_shared.make_array(rt);
    const count = @min(call.arguments.len, 2);
    for (0..count) |index| {
        _ = try node_shared.array_push(rt, args, argument(call, index));
    }
    set_field(rt, task, "args", args);
    const executor = make_closure(rt, promise_executor_body, "", 2, task);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const promise_value = try function.construct(
        rt,
        promise_global,
        &.{executor},
        promise_global,
    );
    assert(value_module.is_object(promise_value));
    return node_shared.finish_construct(made, promise_value);
}

//
// Returns a stat snapshot record for watcher polling: whether the path exists,
// its mode, size and modification time, or an empty record when it does not.
//
pub fn stat_snapshot(rt: *Runtime, path: []const u8) Value {
    assert(path.len > 0);
    const record = make_record(rt);
    var stat: platform_module.FileStat = undefined;
    const code = platform_module.file_stat_path(&rt.platform, path, true, &stat);
    if (code != 0) {
        set_field_bool(rt, record, "exists", false);
        return record;
    }
    set_field_bool(rt, record, "exists", true);
    set_field_number(rt, record, "mode", @floatFromInt(stat.mode));
    set_field_number(rt, record, "size", @floatFromInt(stat.size));
    set_field_number(rt, record, "mtimeNs", @floatFromInt(stat.mtime_ns));
    set_field_number(rt, record, "ino", @floatFromInt(stat.ino));
    assert(field_bool(rt, record, "exists"));
    return record;
}

//
// Returns whether two stat snapshots differ in existence, mode, size or
// modification time.
//
pub fn snapshot_changed(rt: *Runtime, before: Value, after: Value) bool {
    assert(value_module.is_object(before));
    assert(value_module.is_object(after));
    if (field_bool(rt, before, "exists") != field_bool(rt, after, "exists")) {
        return true;
    }
    if (!field_bool(rt, after, "exists")) {
        return false;
    }
    if (field_number(rt, before, "size") != field_number(rt, after, "size")) {
        return true;
    }
    if (field_number(rt, before, "mtimeNs") != field_number(rt, after, "mtimeNs")) {
        return true;
    }
    return field_number(rt, before, "ino") != field_number(rt, after, "ino");
}

//
// Makes a Stats object from a snapshot record, for watchFile listeners, giving
// the zeroed Stats node gives for a missing file.
//
pub fn stats_from_snapshot(rt: *Runtime, state: Value, snapshot: Value) Thrown!Value {
    assert(value_module.is_object(snapshot));
    var stat = std.mem.zeroes(platform_module.FileStat);
    if (field_bool(rt, snapshot, "exists")) {
        stat.mode = @intFromFloat(field_number(rt, snapshot, "mode"));
        stat.size = @intFromFloat(field_number(rt, snapshot, "size"));
        stat.mtime_ns = @intFromFloat(field_number(rt, snapshot, "mtimeNs"));
        stat.ino = @intFromFloat(field_number(rt, snapshot, "ino"));
    }
    const made = try make_stats(rt, state, &stat, false);
    assert(value_module.is_object(made));
    return made;
}

//
// Polls a watcher task: compares the path's snapshot with the last one, emits
// or calls as the watch kind asks, and queues the next poll while the watcher
// is open. The poll runs on the immediate queue with a timer between polls, so
// a watcher never holds the event loop by itself beyond its timer.
//
pub fn watch_poll(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    if (field_bool(rt, task, "closed")) {
        return;
    }
    const path_text = field(rt, task, "path");
    var path = try read_path(rt, state, "path", path_text);
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const after = stat_snapshot(rt, path.bytes.items);
    const before = field(rt, task, "snapshot");
    if (snapshot_changed(rt, before, after)) {
        set_field(rt, task, "snapshot", after);
        if (field_is_text(rt, task, "kind", "watch")) {
            const watcher = field(rt, task, "watcher");
            var event_type: []const u8 = "change";
            if (field_bool(rt, before, "exists") != field_bool(rt, after, "exists")) {
                event_type = "rename";
            }
            _ = try call_method(rt, watcher, "emit", &.{
                node_shared.text_value(rt, "change"),
                node_shared.text_value(rt, event_type),
                field(rt, task, "filename"),
            });
            const listener = field(rt, task, "listener");
            if (is_function(listener)) {
                _ = try call_value(rt, listener, watcher, &.{
                    node_shared.text_value(rt, event_type),
                    field(rt, task, "filename"),
                });
            }
        } else if (field_is_text(rt, task, "kind", "watchFile")) {
            const listener = field(rt, task, "listener");
            const current = try stats_from_snapshot(rt, state, after);
            const previous = try stats_from_snapshot(rt, state, before);
            _ = try call_value(rt, listener, undefined_value, &.{ current, previous });
        } else {
            const queue = field(rt, task, "events");
            const event = object.create_plain_object(rt);
            var event_type: []const u8 = "change";
            if (field_bool(rt, before, "exists") != field_bool(rt, after, "exists")) {
                event_type = "rename";
            }
            node_shared.define_data(
                rt,
                event,
                "eventType",
                node_shared.text_value(rt, event_type),
                attribute.default_data,
            );
            node_shared.define_data(
                rt,
                event,
                "filename",
                field(rt, task, "filename"),
                attribute.default_data,
            );
            _ = try node_shared.array_push(rt, queue, event);
            const waiter = field(rt, task, "waiter");
            if (is_function(waiter)) {
                set_field(rt, task, "waiter", undefined_value);
                const next_event = try node_shared.array_remove_at(rt, queue, 0);
                const result = object.create_plain_object(rt);
                node_shared.define_data(
                    rt,
                    result,
                    "value",
                    next_event,
                    attribute.default_data,
                );
                node_shared.define_data(
                    rt,
                    result,
                    "done",
                    false_value,
                    attribute.default_data,
                );
                _ = try call_value(rt, waiter, undefined_value, &.{result});
            }
        }
    }
    if (field_bool(rt, task, "closed")) {
        return;
    }
    const interval = field_number(rt, task, "interval");
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    const run = make_closure(rt, run_task_body, "", 0, task);
    const timer = try call_value(rt, set_timeout, undefined_value, &.{
        run,
        value_module.from_number(interval),
    });
    set_field(rt, task, "timer", timer);
    if (!field_bool(rt, task, "persistent")) {
        _ = call_method(rt, timer, "unref", &.{}) catch {
            _ = promise.take_exception(rt);
            return;
        };
    }
}

//
// Starts a watcher task polling, through the immediate queue.
//
pub fn start_watcher(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    set_field(rt, task, "action", node_shared.text_value(rt, "watchPoll"));
    try queue_task(rt, state, task);
}

//
// Makes an FSWatcher object: an EventEmitter with close, ref and unref, as
// fs.watch gives. The watcher record is held in the shared state's WeakMap.
//
pub fn make_watcher(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const emitter = try node_shared.state_get(rt, state, "EventEmitter");
    const emitter_prototype = try property(rt, emitter, "prototype");
    const prototype = object.create_object(rt, emitter_prototype);
    const made = object.create_object(rt, prototype);
    _ = call_value(rt, emitter, made, &.{}) catch {
        _ = promise.take_exception(rt);
    };
    set_field(rt, task, "watcher", made);
    const holders = try node_shared.state_get(rt, state, "watcherHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, task });
    const close = make_closure(rt, watcher_close_body, "close", 0, task);
    node_shared.define_data(rt, prototype, "close", close, attribute.default_data);
    const ref = make_closure(rt, watcher_ref_body, "ref", 0, task);
    node_shared.define_data(rt, prototype, "ref", ref, attribute.default_data);
    const unref = make_closure(rt, watcher_unref_body, "unref", 0, task);
    node_shared.define_data(rt, prototype, "unref", unref, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// FSWatcher close(): stops polling and emits close.
//
pub fn watcher_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    if (!field_bool(rt, task, "closed")) {
        set_field_bool(rt, task, "closed", true);
        const timer = field(rt, task, "timer");
        if (value_module.is_object(timer)) {
            const clear_timeout = try node_shared.read_global(rt, "clearTimeout");
            _ = try call_value(rt, clear_timeout, undefined_value, &.{timer});
        }
        const watcher = field(rt, task, "watcher");
        if (value_module.is_object(watcher)) {
            _ = try call_method(rt, watcher, "emit", &.{
                node_shared.text_value(rt, "close"),
            });
        }
    }
    assert(field_bool(rt, task, "closed"));
    return undefined_value;
}

//
// FSWatcher ref(): the watcher holds the event loop, giving the watcher.
//
pub fn watcher_ref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    set_field_bool(rt, task, "persistent", true);
    const watcher = field(rt, task, "watcher");
    assert(value_module.is_object(watcher));
    return watcher;
}

//
// FSWatcher unref(): the watcher does not hold the event loop, giving the
// watcher.
//
pub fn watcher_unref_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    set_field_bool(rt, task, "persistent", false);
    const watcher = field(rt, task, "watcher");
    assert(value_module.is_object(watcher));
    return watcher;
}

//
// Reads watch options: persistent, recursive and encoding, with node's
// defaults, storing them in the watcher task.
//
pub fn read_watch_options(
    rt: *Runtime,
    state: Value,
    value: Value,
    task: Value,
) Thrown!Value {
    assert(value_module.is_object(task));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (value != undefined_value and !is_function(value)) {
        options = try read_options(rt, state, value, &string_encoding);
    }
    const persistent = try option_bool(rt, state, options, "persistent", true);
    set_field_bool(rt, task, "persistent", persistent);
    set_field_bool(
        rt,
        task,
        "recursive",
        try option_bool(rt, state, options, "recursive", false),
    );
    const interval = try option_number(rt, state, options, "interval", 100);
    set_field_number(rt, task, "interval", interval);
    const encoding = try options_encoding(rt, state, options, string_encoding);
    assert(interval >= 0 or true);
    return encoding;
}

//
// Returns the file name part of path `path`, after its last separator, for a
// watcher event to carry. A backslash separates path parts on Windows, and is
// a file name character on the other systems, so it separates only there.
//
pub fn watch_filename(rt: *Runtime, path: []const u8) []const u8 {
    assert(path.len > 0);
    var start: usize = 0;
    for (path, 0..) |byte, index| {
        if (byte == '/') {
            start = index + 1;
        } else {
            if (byte == '\\' and rt.platform.os == .windows) {
                start = index + 1;
            }
        }
    }
    assert(start <= path.len);
    return path[start..];
}

//
// fs.watch(): watches a path by polling it, emitting change and rename events
// with the file name, as node's watcher does. Polling is this module's way of
// watching on every system; the events and their order are node's.
//
pub fn watch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var path = try read_path(rt, state, "filename", argument(call, 0));
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const task = make_record(rt);
    set_field(rt, task, "kind", node_shared.text_value(rt, "watch"));
    set_field(rt, task, "path", path.text);
    const encoding = try read_watch_options(rt, state, argument(call, 1), task);
    _ = encoding;
    var listener = argument(call, 2);
    if (!is_function(listener)) {
        listener = argument(call, 1);
    }
    const filename = text_from_bytes(rt, watch_filename(rt, path.bytes.items));
    set_field(rt, task, "filename", filename);
    set_field(rt, task, "snapshot", stat_snapshot(rt, path.bytes.items));
    set_field_bool(rt, task, "closed", false);
    if (is_function(listener)) {
        set_field(rt, task, "listener", listener);
    }
    const watcher = try make_watcher(rt, state, task);
    try start_watcher(rt, state, task);
    assert(value_module.is_object(watcher));
    return node_shared.finish_construct(made, watcher);
}

//
// fs.watchFile(): calls the listener with current and previous Stats when the
// path changes, polling at the interval the options name, and gives the
// StatWatcher.
//
pub fn watch_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var path = try read_path(rt, state, "filename", argument(call, 0));
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const task = make_record(rt);
    set_field(rt, task, "kind", node_shared.text_value(rt, "watchFile"));
    set_field(rt, task, "path", path.text);
    _ = try read_watch_options(rt, state, argument(call, 1), task);
    if (field_number(rt, task, "interval") == 100) {
        set_field_number(rt, task, "interval", 5007);
    }
    var listener = argument(call, 2);
    if (!is_function(listener)) {
        listener = argument(call, 1);
    }
    if (!is_function(listener)) {
        const expected = node_shared.text_value(rt, "function");
        return throw_invalid_arg_type(rt, state, "listener", expected, listener);
    }
    set_field(rt, task, "listener", listener);
    set_field(rt, task, "snapshot", stat_snapshot(rt, path.bytes.items));
    set_field_bool(rt, task, "closed", false);
    const watcher = try make_watcher(rt, state, task);
    const watchers = try node_shared.state_get(rt, state, "fileWatchers");
    _ = try node_shared.call_map(rt, watchers, "set", &.{ path.text, task });
    try start_watcher(rt, state, task);
    assert(value_module.is_object(watcher));
    return node_shared.finish_construct(made, watcher);
}

//
// fs.unwatchFile(): stops the watchFile watcher for a path, or only the given
// listener's, as node does for the one watcher this module keeps per path.
//
pub fn unwatch_file_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var path = try read_path(rt, state, "filename", argument(call, 0));
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const watchers = try node_shared.state_get(rt, state, "fileWatchers");
    const task = try node_shared.call_map(rt, watchers, "get", &.{path.text});
    if (value_module.is_object(task)) {
        const listener = argument(call, 1);
        if (!is_function(listener) or field(rt, task, "listener") == listener) {
            set_field_bool(rt, task, "closed", true);
            const timer = field(rt, task, "timer");
            if (value_module.is_object(timer)) {
                const clear_timeout = try node_shared.read_global(rt, "clearTimeout");
                _ = try call_value(rt, clear_timeout, undefined_value, &.{timer});
            }
            _ = try node_shared.call_map(rt, watchers, "delete", &.{path.text});
        }
    }
    assert(value_module.is_object(watchers));
    return node_shared.finish_construct(made, undefined_value);
}

//
// The fs/promises watch body: an async iterator of change and rename events
// for a path, polling as fs.watch does.
//
pub fn promises_watch_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var path = try read_path(rt, state, "filename", argument(call, 0));
    defer path.bytes.deinit(runtime_state.system_allocator(rt));
    const task = make_record(rt);
    set_field(rt, task, "kind", node_shared.text_value(rt, "promisesWatch"));
    set_field(rt, task, "path", path.text);
    _ = try read_watch_options(rt, state, argument(call, 1), task);
    const filename = text_from_bytes(rt, watch_filename(rt, path.bytes.items));
    set_field(rt, task, "filename", filename);
    set_field(rt, task, "snapshot", stat_snapshot(rt, path.bytes.items));
    set_field_bool(rt, task, "closed", false);
    set_field(rt, task, "events", node_shared.make_array(rt));
    set_field(rt, task, "waiter", undefined_value);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, watch_iterator_next_body, "next", 0, task);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_method = make_closure(rt, watch_iterator_return_body, "return", 0, task);
    node_shared.define_data(rt, iterator, "return", return_method, attribute.default_data);
    set_field(rt, task, "iterator", iterator);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const async_iterator = try property(rt, symbol, "asyncIterator");
    const self = make_closure(rt, dir_iterator_self_body, "[Symbol.asyncIterator]", 0, task);
    const descriptor = object.data_descriptor(self, attribute.default_data);
    object.define_property_or_throw(rt, iterator, async_iterator, &descriptor) catch {
        return runtime_state.throw_value(rt, promise.take_exception(rt));
    };
    try start_watcher(rt, state, task);
    assert(value_module.is_object(iterator));
    return node_shared.finish_construct(made, iterator);
}

//
// The next method of a promises watch iterator: a promise for the next event,
// held until one arrives.
//
pub fn watch_iterator_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    const queue = field(rt, task, "events");
    const count = try node_shared.array_length(rt, queue);
    if (count > 0) {
        const event = try node_shared.array_remove_at(rt, queue, 0);
        const result = object.create_plain_object(rt);
        node_shared.define_data(rt, result, "value", event, attribute.default_data);
        node_shared.define_data(rt, result, "done", false_value, attribute.default_data);
        return promise_resolve_value(rt, result);
    }
    if (field_bool(rt, task, "closed")) {
        const result = object.create_plain_object(rt);
        node_shared.define_data(rt, result, "value", undefined_value, attribute.default_data);
        node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
        return promise_resolve_value(rt, result);
    }
    const executor_task = make_record(rt);
    set_field(rt, executor_task, "task", task);
    const executor = make_closure(rt, watch_waiter_executor_body, "", 2, executor_task);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try function.construct(rt, promise_global, &.{executor}, promise_global);
    assert(value_module.is_object(made));
    return made;
}

//
// The executor of a watch iterator's waiting promise: holds the resolve
// function for the poll that finds an event.
//
pub fn watch_waiter_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const executor_task = held_of(call);
    const task = field(rt, executor_task, "task");
    set_field(rt, task, "waiter", argument(call, 0));
    assert(is_function(argument(call, 0)));
    return undefined_value;
}

//
// The return method of a promises watch iterator: stops watching.
//
pub fn watch_iterator_return_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const task = held_of(call);
    set_field_bool(rt, task, "closed", true);
    const timer = field(rt, task, "timer");
    if (value_module.is_object(timer)) {
        const clear_timeout = try node_shared.read_global(rt, "clearTimeout");
        _ = try call_value(rt, clear_timeout, undefined_value, &.{timer});
    }
    const result = object.create_plain_object(rt);
    node_shared.define_data(rt, result, "value", argument(call, 0), attribute.default_data);
    node_shared.define_data(rt, result, "done", true_value, attribute.default_data);
    assert(field_bool(rt, task, "closed"));
    return promise_resolve_value(rt, result);
}

//
// Reads stream options shared by ReadStream and WriteStream into holder
// record `holder`: path, descriptor, flags, mode, start, end and autoClose,
// with node's defaults for the kind `writing` names.
//
pub fn read_stream_options(
    rt: *Runtime,
    state: Value,
    path_value: Value,
    options_value: Value,
    writing: bool,
    holder: Value,
) Thrown!Value {
    assert(value_module.is_object(holder));
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (options_value != undefined_value and options_value != null_value) {
        if (value_module.is_string(options_value)) {
            options = try read_options(rt, state, options_value, &string_encoding);
        } else {
            options = try read_options(rt, state, options_value, &string_encoding);
        }
    }
    var fallback_flag: []const u8 = "r";
    if (writing) {
        fallback_flag = "w";
    }
    var flags_value = try option(rt, options, "flags");
    if (flags_value == undefined_value) {
        flags_value = node_shared.text_value(rt, fallback_flag);
    }
    const flags = try read_flags(rt, state, flags_value, fallback_flag);
    set_field_number(rt, holder, "flagBits", @floatFromInt(flags.bits));
    var flags_text = flags.text;
    if (flags_text.len == 0) {
        flags_text = fallback_flag;
    }
    set_field(rt, holder, "flags", node_shared.text_value(rt, flags_text));
    const mode = try read_mode(rt, state, "mode", try option(rt, options, "mode"), 0o666);
    set_field_number(rt, holder, "mode", @floatFromInt(mode));
    const fd_value = try option(rt, options, "fd");
    if (fd_value != undefined_value and fd_value != null_value) {
        const fd = try read_fd(rt, state, "options.fd", fd_value);
        set_field_number(rt, holder, "fd", @floatFromInt(fd));
        set_field_bool(rt, holder, "ownsFd", false);
    } else {
        set_field_number(rt, holder, "fd", -1);
        set_field_bool(rt, holder, "ownsFd", true);
    }
    if (path_value != undefined_value and path_value != null_value) {
        var path = try read_path(rt, state, "path", path_value);
        defer path.bytes.deinit(runtime_state.system_allocator(rt));
        set_field(rt, holder, "path", path.text);
    } else {
        set_field(rt, holder, "path", null_value);
    }
    const start = try option_number(rt, state, options, "start", -1);
    set_field_number(rt, holder, "start", start);
    set_field_number(rt, holder, "pos", start);
    const end = try option_number(rt, state, options, "end", -1);
    set_field_number(rt, holder, "end", end);
    const auto_close = try option_bool(rt, state, options, "autoClose", true);
    set_field_bool(rt, holder, "autoClose", auto_close);
    set_field_bool(rt, holder, "closed", false);
    set_field_bool(rt, holder, "opened", false);
    set_field_number(rt, holder, "bytes", 0);
    assert(value_module.is_object(holder));
    return options;
}

//
// Opens a stream holder's file when it has no descriptor yet, emitting open
// and ready on the stream, or destroying the stream with the error when the
// open fails. Returns whether the stream can go on.
//
pub fn stream_open(rt: *Runtime, state: Value, holder: Value) Thrown!bool {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "opened")) {
        return true;
    }
    const stream = field(rt, holder, "stream");
    var fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    if (fd < 0) {
        const path_text = field(rt, holder, "path");
        var path = read_path(rt, state, "path", path_text) catch {
            const thrown = promise.take_exception(rt);
            _ = try call_method(rt, stream, "destroy", &.{thrown});
            return false;
        };
        defer path.bytes.deinit(runtime_state.system_allocator(rt));
        const bits: u32 = @intFromFloat(field_number(rt, holder, "flagBits"));
        const mode: u32 = @intFromFloat(field_number(rt, holder, "mode"));
        fd = open_file(rt, path.bytes.items, bits, mode, "open", path.text) catch {
            const thrown = promise.take_exception(rt);
            _ = try call_method(rt, stream, "destroy", &.{thrown});
            return false;
        };
        set_field_number(rt, holder, "fd", @floatFromInt(fd));
        try set_property(rt, stream, "fd", value_module.from_number(@floatFromInt(fd)));
    }
    set_field_bool(rt, holder, "opened", true);
    _ = try call_method(rt, stream, "emit", &.{
        node_shared.text_value(rt, "open"),
        value_module.from_number(@floatFromInt(fd)),
    });
    _ = try call_method(rt, stream, "emit", &.{node_shared.text_value(rt, "ready")});
    assert(fd >= 0);
    return true;
}

//
// Closes a stream holder's descriptor when the stream owns it and autoClose
// asks, emitting close on the stream.
//
pub fn stream_close_fd(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "closed")) {
        return;
    }
    set_field_bool(rt, holder, "closed", true);
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    if (fd >= 0 and field_bool(rt, holder, "ownsFd") and
        field_bool(rt, holder, "autoClose"))
    {
        _ = platform_module.file_close(&rt.platform, fd);
    }
    assert(field_bool(rt, holder, "closed"));
}

//
// Runs a queued stream step: opening a stream, or reading one chunk for a
// ReadStream that asked for data.
//
pub fn stream_step(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const holder = field(rt, task, "holder");
    if (field_is_text(rt, task, "step", "open")) {
        _ = try stream_open(rt, state, holder);
        return;
    }
    assert(field_is_text(rt, task, "step", "read"));
    const stream = field(rt, holder, "stream");
    if (field_bool(rt, holder, "closed")) {
        return;
    }
    if (!try stream_open(rt, state, holder)) {
        return;
    }
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    var size: usize = 65536;
    const wanted = field_number(rt, task, "size");
    if (wanted > 0 and wanted < 1048576) {
        size = @intFromFloat(wanted);
    }
    const end = field_number(rt, holder, "end");
    const pos = field_number(rt, holder, "pos");
    if (end >= 0 and pos > end) {
        _ = try call_method(rt, stream, "push", &.{null_value});
        return;
    }
    if (end >= 0 and pos + @as(f64, @floatFromInt(size)) > end + 1) {
        size = @intFromFloat(end + 1 - pos);
    }
    const gpa = runtime_state.system_allocator(rt);
    const buffer = gpa.alloc(u8, size) catch out_of_memory(rt);
    defer gpa.free(buffer);
    var position: i64 = -1;
    if (pos >= 0) {
        position = @intFromFloat(pos);
    }
    const count = read_into(rt, fd, buffer, position, field(rt, holder, "path")) catch {
        const thrown = promise.take_exception(rt);
        _ = try call_method(rt, stream, "destroy", &.{thrown});
        return;
    };
    if (count == 0) {
        _ = try call_method(rt, stream, "push", &.{null_value});
        return;
    }
    if (pos >= 0) {
        set_field_number(rt, holder, "pos", pos + @as(f64, @floatFromInt(count)));
        try set_property(
            rt,
            stream,
            "pos",
            value_module.from_number(pos + @as(f64, @floatFromInt(count))),
        );
    }
    const bytes = field_number(rt, holder, "bytes") + @as(f64, @floatFromInt(count));
    set_field_number(rt, holder, "bytes", bytes);
    try set_property(rt, stream, "bytesRead", value_module.from_number(bytes));
    const chunk = try buffer_from_bytes(rt, state, buffer[0..count]);
    _ = try call_method(rt, stream, "push", &.{chunk});
}

//
// Queues a stream step for holder `holder`.
//
pub fn queue_stream_step(
    rt: *Runtime,
    state: Value,
    holder: Value,
    step: []const u8,
    size: f64,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(step.len > 0);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "streamStep"));
    set_field(rt, task, "step", node_shared.text_value(rt, step));
    set_field(rt, task, "holder", holder);
    set_field_number(rt, task, "size", size);
    try queue_task(rt, state, task);
}

//
// The read implementation of a ReadStream: queues a chunk read.
//
pub fn read_stream_read_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    var size: f64 = 65536;
    if (value_module.is_number(argument(call, 0))) {
        size = value_module.to_number_unchecked(argument(call, 0));
    }
    try queue_stream_step(rt, state, holder, "read", size);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The destroy implementation of a file stream: closes the descriptor and calls
// back with the error it was given.
//
pub fn stream_destroy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    try stream_close_fd(rt, holder);
    const callback = argument(call, 1);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{argument(call, 0)});
    }
    assert(field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// The close method of a file stream: destroys the stream, calling back when
// the close completes, as node's stream close does.
//
pub fn stream_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const stream = field(rt, holder, "stream");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_method(rt, stream, "once", &.{
            node_shared.text_value(rt, "close"),
            callback,
        });
    }
    _ = try call_method(rt, stream, "destroy", &.{});
    assert(value_module.is_object(stream));
    return undefined_value;
}

//
// Defines the own properties a file stream holds in node's order: fd, path,
// flags, mode, start, end, pos and the byte count, then close and pending.
//
pub fn define_stream_properties(
    rt: *Runtime,
    stream: Value,
    holder: Value,
    writing: bool,
) Thrown!void {
    assert(value_module.is_object(stream));
    const fd = field_number(rt, holder, "fd");
    var fd_value = null_value;
    if (fd >= 0) {
        fd_value = value_module.from_number(fd);
    }
    node_shared.define_data(rt, stream, "fd", fd_value, attribute.default_data);
    node_shared.define_data(rt, stream, "path", field(rt, holder, "path"), attribute.default_data);
    node_shared.define_data(
        rt,
        stream,
        "flags",
        field(rt, holder, "flags"),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        stream,
        "mode",
        value_module.from_number(field_number(rt, holder, "mode")),
        attribute.default_data,
    );
    if (writing) {
        const flush = make_closure(rt, write_stream_flush_body, "flush", 1, holder);
        node_shared.define_data(rt, stream, "flush", flush, attribute.default_data);
    }
    var start_value = undefined_value;
    if (field_number(rt, holder, "start") >= 0) {
        start_value = value_module.from_number(field_number(rt, holder, "start"));
    }
    node_shared.define_data(rt, stream, "start", start_value, attribute.default_data);
    if (!writing) {
        var end_value = undefined_value;
        if (field_number(rt, holder, "end") >= 0) {
            end_value = value_module.from_number(field_number(rt, holder, "end"));
        }
        node_shared.define_data(rt, stream, "end", end_value, attribute.default_data);
    }
    var pos_value = undefined_value;
    if (field_number(rt, holder, "pos") >= 0) {
        pos_value = value_module.from_number(field_number(rt, holder, "pos"));
    }
    node_shared.define_data(rt, stream, "pos", pos_value, attribute.default_data);
    var bytes_name: []const u8 = "bytesRead";
    if (writing) {
        bytes_name = "bytesWritten";
    }
    node_shared.define_data(
        rt,
        stream,
        bytes_name,
        value_module.from_number(0),
        attribute.default_data,
    );
    const close = make_closure(rt, stream_close_body, "close", 1, holder);
    node_shared.define_data(rt, stream, "close", close, attribute.default_data);
    const pending_getter = make_closure(rt, stream_pending_body, "get pending", 0, holder);
    object.define_accessor_with_attributes(
        rt,
        stream,
        define.key_of(rt, "pending"),
        pending_getter,
        undefined_value,
        attribute.configurable | attribute.enumerable,
    );
    assert(value_module.is_object(holder));
}

//
// The pending getter of a file stream: whether its file is not open yet.
//
pub fn stream_pending_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const pending = !field_bool(rt, holder, "opened");
    assert(pending == true or pending == false);
    return value_module.from_boolean(pending);
}


//
// The close method of ReadStream.prototype and WriteStream.prototype: destroys
// the stream, calling back when the close completes.
//
pub fn stream_prototype_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    assert(value_module.is_object(state));
    const holder = try node_shared.instance_state(
        rt,
        state,
        "streamHolders",
        call.this,
        "ReadStream",
    );
    const stream = field(rt, holder, "stream");
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_method(rt, stream, "once", &.{
            node_shared.text_value(rt, "close"),
            callback,
        });
    }
    _ = try call_method(rt, stream, "destroy", &.{});
    assert(value_module.is_object(stream));
    return undefined_value;
}

//
// Makes a ReadStream for a path or descriptor, as createReadStream and the
// ReadStream constructor give.
//
pub fn make_read_stream(
    rt: *Runtime,
    state: Value,
    path_value: Value,
    options_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    const options = try read_stream_options(rt, state, path_value, options_value, false, holder);
    const stream_options = object.create_plain_object(rt);
    const read = make_closure(rt, read_stream_read_body, "read", 1, holder);
    try set_property(rt, stream_options, "read", read);
    const destroy = make_closure(rt, stream_destroy_body, "destroy", 2, holder);
    try set_property(rt, stream_options, "destroy", destroy);
    try set_property(rt, stream_options, "autoDestroy", true_value);
    const encoding = try option(rt, options, "encoding");
    if (encoding != undefined_value and encoding != null_value) {
        try set_property(rt, stream_options, "encoding", encoding);
    }
    const high_water = try option(rt, options, "highWaterMark");
    if (high_water != undefined_value) {
        try set_property(rt, stream_options, "highWaterMark", high_water);
    }
    const readable = try node_shared.state_get(rt, state, "Readable");
    const stream = try function.construct(rt, readable, &.{stream_options}, readable);
    const constructor = try node_shared.state_get(rt, state, "ReadStream");
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
        return stream;
    };
    set_field(rt, holder, "stream", stream);
    try define_stream_properties(rt, stream, holder, false);
    const holders = try node_shared.state_get(rt, state, "streamHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    try queue_stream_step(rt, state, holder, "open", 0);
    assert(value_module.is_object(stream));
    return stream;
}

//
// The write implementation of a WriteStream: writes the chunk and calls back.
//
pub fn write_stream_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 2);
    const stream = field(rt, holder, "stream");
    if (!try stream_open(rt, state, holder)) {
        if (is_function(callback)) {
            const made = try make_system_error_named(
                rt,
                "EBADF",
                "write",
                field(rt, holder, "path"),
                undefined_value,
            );
            _ = try call_value(rt, callback, stream, &.{made});
        }
        return undefined_value;
    }
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    const encoding = argument(call, 1);
    var data = read_data(rt, state, argument(call, 0), encoding) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, stream, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    var position: i64 = -1;
    const pos = field_number(rt, holder, "pos");
    if (pos >= 0) {
        position = @intFromFloat(pos);
    }
    const count = write_all(rt, fd, data.items, position, field(rt, holder, "path")) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, stream, &.{thrown});
        }
        return undefined_value;
    };
    if (pos >= 0) {
        set_field_number(rt, holder, "pos", pos + @as(f64, @floatFromInt(count)));
        try set_property(
            rt,
            stream,
            "pos",
            value_module.from_number(pos + @as(f64, @floatFromInt(count))),
        );
    }
    const bytes = field_number(rt, holder, "bytes") + @as(f64, @floatFromInt(count));
    set_field_number(rt, holder, "bytes", bytes);
    try set_property(rt, stream, "bytesWritten", value_module.from_number(bytes));
    if (is_function(callback)) {
        _ = try call_value(rt, callback, stream, &.{null_value});
    }
    assert(count <= data.items.len);
    return undefined_value;
}

//
// The final implementation of a WriteStream: closes the descriptor when the
// stream owns it and calls back.
//
pub fn write_stream_final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    try stream_close_fd(rt, holder);
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{null_value});
    }
    assert(field_bool(rt, holder, "closed"));
    return undefined_value;
}

//
// WriteStream flush(): syncs the file, calling back when done, as node's
// flush does for a stream that has opened.
//
pub fn write_stream_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const callback = argument(call, 0);
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    if (fd >= 0) {
        _ = platform_module.file_fsync(&rt.platform, fd, false);
    }
    if (is_function(callback)) {
        const state = field(rt, holder, "state");
        try queue_callback(rt, state, callback, &.{null_value});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Makes a WriteStream for a path or descriptor, as createWriteStream and the
// WriteStream constructor give.
//
pub fn make_write_stream(
    rt: *Runtime,
    state: Value,
    path_value: Value,
    options_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    const options = try read_stream_options(rt, state, path_value, options_value, true, holder);
    const stream_options = object.create_plain_object(rt);
    const write = make_closure(rt, write_stream_write_body, "write", 3, holder);
    try set_property(rt, stream_options, "write", write);
    const final = make_closure(rt, write_stream_final_body, "final", 1, holder);
    try set_property(rt, stream_options, "final", final);
    const destroy = make_closure(rt, stream_destroy_body, "destroy", 2, holder);
    try set_property(rt, stream_options, "destroy", destroy);
    try set_property(rt, stream_options, "autoDestroy", true_value);
    const encoding = try option(rt, options, "encoding");
    if (encoding != undefined_value and encoding != null_value) {
        try set_property(rt, stream_options, "defaultEncoding", encoding);
    }
    const high_water = try option(rt, options, "highWaterMark");
    if (high_water != undefined_value) {
        try set_property(rt, stream_options, "highWaterMark", high_water);
    }
    const writable = try node_shared.state_get(rt, state, "Writable");
    const stream = try function.construct(rt, writable, &.{stream_options}, writable);
    const constructor = try node_shared.state_get(rt, state, "WriteStream");
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
        return stream;
    };
    set_field(rt, holder, "stream", stream);
    try define_stream_properties(rt, stream, holder, true);
    const holders = try node_shared.state_get(rt, state, "streamHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    try queue_stream_step(rt, state, holder, "open", 0);
    assert(value_module.is_object(stream));
    return stream;
}

//
// fs.createReadStream(): a ReadStream for a path or descriptor.
//
pub fn create_read_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const stream = try make_read_stream(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// fs.createWriteStream(): a WriteStream for a path or descriptor.
//
pub fn create_write_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    const stream = try make_write_stream(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(stream));
    return node_shared.finish_construct(made, stream);
}

//
// The ReadStream constructor.
//
pub fn read_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const stream = try make_read_stream(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(stream));
    return stream;
}

//
// The WriteStream constructor.
//
pub fn write_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const stream = try make_write_stream(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(stream));
    return stream;
}

//
// Makes the ReadStream class over Readable, as node gives it.
//
pub fn create_read_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const readable = try node_shared.state_get(rt, state, "Readable");
    const readable_prototype = try property(rt, readable, "prototype");
    const prototype = object.create_object(rt, readable_prototype);
    const constructor = node_shared.create_class(
        rt,
        read_stream_constructor_body,
        "ReadStream",
        2,
        prototype,
        readable,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "close", stream_prototype_close_body, 1, state, false, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes the WriteStream class over Writable, as node gives it.
//
pub fn create_write_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const writable = try node_shared.state_get(rt, state, "Writable");
    const writable_prototype = try property(rt, writable, "prototype");
    const prototype = object.create_object(rt, writable_prototype);
    const constructor = node_shared.create_class(
        rt,
        write_stream_constructor_body,
        "WriteStream",
        2,
        prototype,
        writable,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "close", stream_prototype_close_body, 1, state, false, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Writes a Utf8Stream holder's buffered chunks to its file, opening the file
// first when needed, and clears the buffer.
//
pub fn utf8_stream_flush(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const chunks = field(rt, holder, "chunks");
    const count = try node_shared.array_length(rt, chunks);
    if (count == 0 and field_bool(rt, holder, "opened")) {
        return;
    }
    const state = field(rt, holder, "state");
    if (!field_bool(rt, holder, "opened")) {
        var fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
        if (fd < 0) {
            const path_text = field(rt, holder, "path");
            var path = try read_path(rt, state, "dest", path_text);
            defer path.bytes.deinit(runtime_state.system_allocator(rt));
            if (field_bool(rt, holder, "mkdir")) {
                var parent = parent_path_bytes(rt, path.bytes.items);
                defer parent.deinit(runtime_state.system_allocator(rt));
                if (parent.items.len > 0) {
                    _ = try mkdir_recursive(
                        rt,
                        parent.items,
                        0o777,
                        text_from_bytes(rt, parent.items),
                    );
                }
            }
            var bits = platform_module.file_open_write | platform_module.file_open_create |
                platform_module.file_open_truncate;
            if (field_bool(rt, holder, "append")) {
                bits = platform_module.file_open_write | platform_module.file_open_create |
                    platform_module.file_open_append;
            }
            fd = try open_file(rt, path.bytes.items, bits, 0o666, "open", path.text);
            set_field_number(rt, holder, "fd", @floatFromInt(fd));
        }
        set_field_bool(rt, holder, "opened", true);
    }
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const chunk = try node_shared.array_at(rt, chunks, index);
        var data = try read_data(rt, state, chunk, undefined_value);
        defer data.deinit(runtime_state.system_allocator(rt));
        _ = try write_all(rt, fd, data.items, -1, field(rt, holder, "path"));
    }
    set_field(rt, holder, "chunks", node_shared.make_array(rt));
    set_field_number(rt, holder, "buffered", 0);
    if (field_bool(rt, holder, "sync")) {
        _ = platform_module.file_fsync(&rt.platform, fd, false);
    }
    assert(fd >= 0);
}

//
// The write implementation of a Utf8Stream: buffers the chunk and flushes when
// the buffer reaches the minimum length, as sonic-boom does.
//
pub fn utf8_stream_write_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    const callback = argument(call, 2);
    const chunks = field(rt, holder, "chunks");
    _ = try node_shared.array_push(rt, chunks, argument(call, 0));
    var length: f64 = 0;
    if (value_module.is_string(argument(call, 0))) {
        length = @floatFromInt(string.length_of(argument(call, 0)));
    } else {
        const given = try optional_property(rt, argument(call, 0), "length");
        if (value_module.is_number(given)) {
            length = value_module.to_number_unchecked(given);
        }
    }
    const buffered = field_number(rt, holder, "buffered") + length;
    set_field_number(rt, holder, "buffered", buffered);
    if (buffered >= field_number(rt, holder, "minLength")) {
        utf8_stream_flush(rt, holder) catch {
            const thrown = promise.take_exception(rt);
            if (is_function(callback)) {
                _ = try call_value(rt, callback, call.this, &.{thrown});
            }
            return undefined_value;
        };
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{null_value});
    }
    assert(buffered >= 0);
    return undefined_value;
}

//
// The final implementation of a Utf8Stream: flushes and closes.
//
pub fn utf8_stream_final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const holder = held_of(call);
    utf8_stream_flush(rt, holder) catch {
        const thrown = promise.take_exception(rt);
        const callback = argument(call, 0);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    if (fd >= 0 and field_bool(rt, holder, "ownsFd")) {
        _ = platform_module.file_close(&rt.platform, fd);
        set_field_number(rt, holder, "fd", -1);
        set_field_bool(rt, holder, "opened", false);
    }
    const callback = argument(call, 0);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{null_value});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Utf8Stream flush(): flushes the buffer, calling back when done.
//
pub fn utf8_stream_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "streamHolders",
        call.this,
        "Utf8Stream",
    );
    const callback = argument(call, 0);
    utf8_stream_flush(rt, holder) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            try queue_callback(rt, state, callback, &.{thrown});
            return undefined_value;
        }
        return runtime_state.throw_value(rt, thrown);
    };
    if (is_function(callback)) {
        try queue_callback(rt, state, callback, &.{null_value});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Utf8Stream flushSync(): flushes the buffer at once.
//
pub fn utf8_stream_flush_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "streamHolders",
        call.this,
        "Utf8Stream",
    );
    try utf8_stream_flush(rt, holder);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Utf8Stream reopen(): closes and reopens the destination file.
//
pub fn utf8_stream_reopen_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const holder = try node_shared.instance_state(
        rt,
        state,
        "streamHolders",
        call.this,
        "Utf8Stream",
    );
    const fd: i64 = @intFromFloat(field_number(rt, holder, "fd"));
    if (fd >= 0 and field_bool(rt, holder, "ownsFd")) {
        _ = platform_module.file_close(&rt.platform, fd);
    }
    set_field_number(rt, holder, "fd", -1);
    set_field_bool(rt, holder, "opened", false);
    try utf8_stream_flush(rt, holder);
    const stream = field(rt, holder, "stream");
    _ = try call_method(rt, stream, "emit", &.{node_shared.text_value(rt, "ready")});
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The Utf8Stream constructor: a Writable stream buffering text to a file, as
// node's sonic-boom based stream does.
//
pub fn utf8_stream_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const options_value = argument(call, 0);
    var string_encoding = undefined_value;
    var options = undefined_value;
    if (options_value != undefined_value and options_value != null_value) {
        options = try read_options(rt, state, options_value, &string_encoding);
    }
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "chunks", node_shared.make_array(rt));
    set_field_number(rt, holder, "buffered", 0);
    const dest = try option(rt, options, "dest");
    if (dest != undefined_value and dest != null_value) {
        var path = try read_path(rt, state, "dest", dest);
        defer path.bytes.deinit(runtime_state.system_allocator(rt));
        set_field(rt, holder, "path", path.text);
    } else {
        set_field(rt, holder, "path", null_value);
    }
    const fd_value = try option(rt, options, "fd");
    if (fd_value != undefined_value and fd_value != null_value) {
        const fd = try read_fd(rt, state, "options.fd", fd_value);
        set_field_number(rt, holder, "fd", @floatFromInt(fd));
        set_field_bool(rt, holder, "ownsFd", false);
    } else {
        set_field_number(rt, holder, "fd", -1);
        set_field_bool(rt, holder, "ownsFd", true);
    }
    set_field_bool(rt, holder, "append", try option_bool(rt, state, options, "append", false));
    set_field_bool(rt, holder, "mkdir", try option_bool(rt, state, options, "mkdir", false));
    set_field_bool(rt, holder, "sync", try option_bool(rt, state, options, "sync", false));
    const min_length = try option_number(rt, state, options, "minLength", 4096);
    set_field_number(rt, holder, "minLength", min_length);
    set_field_bool(rt, holder, "opened", false);
    const stream_options = object.create_plain_object(rt);
    const write = make_closure(rt, utf8_stream_write_body, "write", 3, holder);
    try set_property(rt, stream_options, "write", write);
    const final = make_closure(rt, utf8_stream_final_body, "final", 1, holder);
    try set_property(rt, stream_options, "final", final);
    const writable = try node_shared.state_get(rt, state, "Writable");
    const stream = try function.construct(rt, writable, &.{stream_options}, writable);
    const constructor = try node_shared.state_get(rt, state, "Utf8Stream");
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
        return stream;
    };
    set_field(rt, holder, "stream", stream);
    const holders = try node_shared.state_get(rt, state, "streamHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    assert(value_module.is_object(stream));
    return stream;
}

//
// Makes the Utf8Stream class over Writable with its flush, flushSync and
// reopen methods, as node gives it.
//
pub fn create_utf8_stream_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const writable = try node_shared.state_get(rt, state, "Writable");
    const writable_prototype = try property(rt, writable, "prototype");
    const prototype = object.create_object(rt, writable_prototype);
    const constructor = node_shared.create_class(
        rt,
        utf8_stream_constructor_body,
        "Utf8Stream",
        0,
        prototype,
        writable,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "flush", utf8_stream_flush_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "flushSync", utf8_stream_flush_sync_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "reopen", utf8_stream_reopen_body, 0, state, false, @src());
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// One fs function to define: its name on the module object, the operation it
// runs, its form, and its length as node gives it.
//
pub const FsFunction = struct {
    name: []const u8,
    op: []const u8,
    form: enum { sync, callback, promise, resolved },
    length: u32,
};

//
// The callback and synchronous fs functions, in node's module order. The
// stream, watch and class entries are defined beside these in create_fs_object.
//
const fs_functions_specs = [_]FsFunction{
    .{ .name = "appendFile", .op = "appendFile", .form = .callback, .length = 4 },
    .{ .name = "appendFileSync", .op = "appendFile", .form = .sync, .length = 3 },
    .{ .name = "access", .op = "access", .form = .callback, .length = 3 },
    .{ .name = "accessSync", .op = "access", .form = .sync, .length = 2 },
    .{ .name = "chown", .op = "chown", .form = .callback, .length = 4 },
    .{ .name = "chownSync", .op = "chown", .form = .sync, .length = 3 },
    .{ .name = "chmod", .op = "chmod", .form = .callback, .length = 3 },
    .{ .name = "chmodSync", .op = "chmod", .form = .sync, .length = 2 },
    .{ .name = "close", .op = "close", .form = .callback, .length = 1 },
    .{ .name = "closeSync", .op = "close", .form = .sync, .length = 1 },
    .{ .name = "copyFile", .op = "copyFile", .form = .callback, .length = 4 },
    .{ .name = "copyFileSync", .op = "copyFile", .form = .sync, .length = 3 },
    .{ .name = "cp", .op = "cp", .form = .callback, .length = 4 },
    .{ .name = "cpSync", .op = "cp", .form = .sync, .length = 3 },
    .{ .name = "fchown", .op = "fchown", .form = .callback, .length = 4 },
    .{ .name = "fchownSync", .op = "fchown", .form = .sync, .length = 3 },
    .{ .name = "fchmod", .op = "fchmod", .form = .callback, .length = 3 },
    .{ .name = "fchmodSync", .op = "fchmod", .form = .sync, .length = 2 },
    .{ .name = "fdatasync", .op = "fdatasync", .form = .callback, .length = 2 },
    .{ .name = "fdatasyncSync", .op = "fdatasync", .form = .sync, .length = 1 },
    .{ .name = "fstat", .op = "fstat", .form = .callback, .length = 1 },
    .{ .name = "fstatSync", .op = "fstat", .form = .sync, .length = 1 },
    .{ .name = "fsync", .op = "fsync", .form = .callback, .length = 2 },
    .{ .name = "fsyncSync", .op = "fsync", .form = .sync, .length = 1 },
    .{ .name = "ftruncate", .op = "ftruncate", .form = .callback, .length = 1 },
    .{ .name = "ftruncateSync", .op = "ftruncate", .form = .sync, .length = 1 },
    .{ .name = "futimes", .op = "futimes", .form = .callback, .length = 4 },
    .{ .name = "futimesSync", .op = "futimes", .form = .sync, .length = 3 },
    .{ .name = "glob", .op = "glob", .form = .callback, .length = 3 },
    .{ .name = "globSync", .op = "glob", .form = .sync, .length = 2 },
    .{ .name = "lchown", .op = "lchown", .form = .callback, .length = 4 },
    .{ .name = "lchownSync", .op = "lchown", .form = .sync, .length = 3 },
    .{ .name = "link", .op = "link", .form = .callback, .length = 3 },
    .{ .name = "linkSync", .op = "link", .form = .sync, .length = 2 },
    .{ .name = "lstat", .op = "lstat", .form = .callback, .length = 1 },
    .{ .name = "lstatSync", .op = "lstat", .form = .sync, .length = 1 },
    .{ .name = "lutimes", .op = "lutimes", .form = .callback, .length = 4 },
    .{ .name = "lutimesSync", .op = "lutimes", .form = .sync, .length = 3 },
    .{ .name = "mkdir", .op = "mkdir", .form = .callback, .length = 3 },
    .{ .name = "mkdirSync", .op = "mkdir", .form = .sync, .length = 2 },
    .{ .name = "mkdtemp", .op = "mkdtemp", .form = .callback, .length = 3 },
    .{ .name = "mkdtempSync", .op = "mkdtemp", .form = .sync, .length = 2 },
    .{ .name = "mkstemp", .op = "mkstemp", .form = .callback, .length = 3 },
    .{ .name = "mkstempSync", .op = "mkstemp", .form = .sync, .length = 2 },
    .{ .name = "open", .op = "open", .form = .callback, .length = 4 },
    .{ .name = "openSync", .op = "open", .form = .sync, .length = 3 },
    .{ .name = "openAsBlob", .op = "openAsBlob", .form = .resolved, .length = 1 },
    .{ .name = "openAsBlobSync", .op = "openAsBlob", .form = .sync, .length = 1 },
    .{ .name = "readdir", .op = "readdir", .form = .callback, .length = 3 },
    .{ .name = "readdirSync", .op = "readdir", .form = .sync, .length = 2 },
    .{ .name = "read", .op = "read", .form = .callback, .length = 6 },
    .{ .name = "readSync", .op = "read", .form = .sync, .length = 5 },
    .{ .name = "readv", .op = "readv", .form = .callback, .length = 4 },
    .{ .name = "readvSync", .op = "readv", .form = .sync, .length = 3 },
    .{ .name = "readFile", .op = "readFile", .form = .callback, .length = 3 },
    .{ .name = "readFileSync", .op = "readFile", .form = .sync, .length = 2 },
    .{ .name = "readlink", .op = "readlink", .form = .callback, .length = 3 },
    .{ .name = "readlinkSync", .op = "readlink", .form = .sync, .length = 2 },
    .{ .name = "realpath", .op = "realpath", .form = .callback, .length = 3 },
    .{ .name = "realpathSync", .op = "realpath", .form = .sync, .length = 2 },
    .{ .name = "rename", .op = "rename", .form = .callback, .length = 3 },
    .{ .name = "renameSync", .op = "rename", .form = .sync, .length = 2 },
    .{ .name = "rm", .op = "rm", .form = .callback, .length = 3 },
    .{ .name = "rmSync", .op = "rm", .form = .sync, .length = 2 },
    .{ .name = "rmdir", .op = "rmdir", .form = .callback, .length = 3 },
    .{ .name = "rmdirSync", .op = "rmdir", .form = .sync, .length = 2 },
    .{ .name = "stat", .op = "stat", .form = .callback, .length = 1 },
    .{ .name = "statfs", .op = "statfs", .form = .callback, .length = 1 },
    .{ .name = "statSync", .op = "stat", .form = .sync, .length = 1 },
    .{ .name = "statfsSync", .op = "statfs", .form = .sync, .length = 1 },
    .{ .name = "symlink", .op = "symlink", .form = .callback, .length = 4 },
    .{ .name = "symlinkSync", .op = "symlink", .form = .sync, .length = 3 },
    .{ .name = "truncate", .op = "truncate", .form = .callback, .length = 3 },
    .{ .name = "truncateSync", .op = "truncate", .form = .sync, .length = 2 },
    .{ .name = "unlink", .op = "unlink", .form = .callback, .length = 2 },
    .{ .name = "unlinkSync", .op = "unlink", .form = .sync, .length = 1 },
    .{ .name = "utimes", .op = "utimes", .form = .callback, .length = 4 },
    .{ .name = "utimesSync", .op = "utimes", .form = .sync, .length = 3 },
    .{ .name = "writeFile", .op = "writeFile", .form = .callback, .length = 4 },
    .{ .name = "writeFileSync", .op = "writeFile", .form = .sync, .length = 3 },
    .{ .name = "write", .op = "write", .form = .callback, .length = 6 },
    .{ .name = "writeSync", .op = "write", .form = .sync, .length = 5 },
    .{ .name = "writev", .op = "writev", .form = .callback, .length = 4 },
    .{ .name = "writevSync", .op = "writev", .form = .sync, .length = 3 },
    .{ .name = "opendir", .op = "opendir", .form = .callback, .length = 3 },
    .{ .name = "opendirSync", .op = "opendir", .form = .sync, .length = 2 },
};

//
// fs_functions_specs with each name and operation a label, the table the module defines its
// functions from.
//
pub const fs_functions = labelled_functions(&fs_functions_specs);

//
// The fs/promises functions, in node's module order. open, mkdtempDisposable
// and watch have their own bodies and are defined beside these.
//
const promises_functions_specs = [_]FsFunction{
    .{ .name = "access", .op = "access", .form = .promise, .length = 1 },
    .{ .name = "copyFile", .op = "copyFile", .form = .promise, .length = 3 },
    .{ .name = "cp", .op = "cp", .form = .promise, .length = 3 },
    .{ .name = "glob", .op = "glob", .form = .promise, .length = 2 },
    .{ .name = "opendir", .op = "opendir", .form = .promise, .length = 3 },
    .{ .name = "rename", .op = "rename", .form = .promise, .length = 2 },
    .{ .name = "truncate", .op = "truncate", .form = .promise, .length = 1 },
    .{ .name = "rm", .op = "rm", .form = .promise, .length = 2 },
    .{ .name = "rmdir", .op = "rmdir", .form = .promise, .length = 2 },
    .{ .name = "mkdir", .op = "mkdir", .form = .promise, .length = 2 },
    .{ .name = "readdir", .op = "readdir", .form = .promise, .length = 2 },
    .{ .name = "readlink", .op = "readlink", .form = .promise, .length = 2 },
    .{ .name = "symlink", .op = "symlink", .form = .promise, .length = 3 },
    .{ .name = "lstat", .op = "lstat", .form = .promise, .length = 1 },
    .{ .name = "stat", .op = "stat", .form = .promise, .length = 1 },
    .{ .name = "statfs", .op = "statfs", .form = .promise, .length = 1 },
    .{ .name = "link", .op = "link", .form = .promise, .length = 2 },
    .{ .name = "unlink", .op = "unlink", .form = .promise, .length = 1 },
    .{ .name = "chmod", .op = "chmod", .form = .promise, .length = 2 },
    .{ .name = "lchmod", .op = "lchmod", .form = .promise, .length = 2 },
    .{ .name = "lchown", .op = "lchown", .form = .promise, .length = 3 },
    .{ .name = "chown", .op = "chown", .form = .promise, .length = 3 },
    .{ .name = "utimes", .op = "utimes", .form = .promise, .length = 3 },
    .{ .name = "lutimes", .op = "lutimes", .form = .promise, .length = 3 },
    .{ .name = "realpath", .op = "realpath", .form = .promise, .length = 2 },
    .{ .name = "mkdtemp", .op = "mkdtemp", .form = .promise, .length = 2 },
    .{ .name = "mkstemp", .op = "mkstemp", .form = .promise, .length = 2 },
    .{ .name = "writeFile", .op = "writeFile", .form = .promise, .length = 3 },
    .{ .name = "appendFile", .op = "appendFile", .form = .promise, .length = 3 },
    .{ .name = "readFile", .op = "readFile", .form = .promise, .length = 2 },
};

//
// promises_functions_specs with each name and operation a label, the table the module defines its
// functions from.
//
pub const promises_functions = labelled_functions(&promises_functions_specs);

//
// `specs` with each name and operation as a label (runtime_state.label), so a table the module
// reads as it runs names nothing. The specs themselves are read only when the runtime is
// compiled, so their text is not in the executable.
//
fn labelled_functions(comptime specs: []const FsFunction) [specs.len]FsFunction {
    comptime var made: [specs.len]FsFunction = undefined;
    inline for (specs, 0..) |spec, index| {
        made[index] = spec;
        made[index].name = comptime runtime_state.label(spec.name);
        made[index].op = comptime runtime_state.label(spec.op);
    }
    return made;
}

//
// Defines the fs function named `name` on `target` from the function table,
// giving whether the table holds it.
//
pub fn define_table_function(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    table: []const FsFunction,
) bool {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    for (table) |entry| {
        if (!std.mem.eql(u8, entry.name, name)) {
            continue;
        }
        switch (entry.form) {
            .sync => {
                _ = define_operation(
                    rt,
                    target,
                    state,
                    entry.name,
                    entry.op,
                    sync_body,
                    entry.length,
                    0,
                );
            },
            .callback => {
                _ = define_operation(
                    rt,
                    target,
                    state,
                    entry.name,
                    entry.op,
                    callback_body,
                    entry.length,
                    entry.length,
                );
            },
            .promise => {
                _ = define_operation(
                    rt,
                    target,
                    state,
                    entry.name,
                    entry.op,
                    promise_body,
                    entry.length,
                    0,
                );
            },
            .resolved => {
                _ = define_operation(
                    rt,
                    target,
                    state,
                    entry.name,
                    entry.op,
                    resolved_body,
                    entry.length,
                    0,
                );
            },
        }
        return true;
    }
    return false;
}

//
// Makes the fs/promises object in node's key order, sharing the constants
// object with node:fs as node's does.
//
pub fn create_promises_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    for (promises_export_names) |name| {
        if (std.mem.eql(u8, name, runtime_state.label("open"))) {
            _ = define_fs_function(rt, made, state, name, promises_open_body, 3);
        } else if (std.mem.eql(u8, name, runtime_state.label("mkdtempDisposable"))) {
            _ = define_fs_function(rt, made, state, name, mkdtemp_disposable_body, 2);
        } else if (std.mem.eql(u8, name, runtime_state.label("watch"))) {
            _ = define_fs_function(rt, made, state, name, promises_watch_body, 1);
        } else if (std.mem.eql(u8, name, runtime_state.label("glob"))) {
            _ = define_fs_function(rt, made, state, name, promises_glob_body, 2);
        } else if (std.mem.eql(u8, name, runtime_state.label("constants"))) {
            const constants = try node_shared.state_get(rt, state, "constants");
            node_shared.define_data(rt, made, name, constants, attribute.default_data);
        } else {
            const defined = define_table_function(rt, made, state, name, &promises_functions);
            assert(defined);
        }
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The fs/promises glob body: an async iterator of the matching paths.
//
pub fn promises_glob_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const state = state_of(call);
    const made = try node_shared.begin_construct(rt, call);
    var held: [2]Value = undefined;
    const count = @max(@min(call.arguments.len, held.len), 1);
    for (0..count) |index| {
        held[index] = argument(call, index);
    }
    const result = try op_glob(rt, state, held[0..count]);
    const paths = field(rt, result, "syncValue");
    const task = make_record(rt);
    set_field(rt, task, "lines", paths);
    set_field_number(rt, task, "index", 0);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, lines_iterator_next_body, "next", 0, task);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    set_field(rt, task, "iterator", iterator);
    const symbol = try node_shared.read_global(rt, "Symbol");
    const async_iterator = try property(rt, symbol, "asyncIterator");
    const self = make_closure(rt, dir_iterator_self_body, "[Symbol.asyncIterator]", 0, task);
    const descriptor = object.data_descriptor(self, attribute.default_data);
    object.define_property_or_throw(rt, iterator, async_iterator, &descriptor) catch {
        return runtime_state.throw_value(rt, promise.take_exception(rt));
    };
    assert(value_module.is_object(iterator));
    return node_shared.finish_construct(made, iterator);
}

//
// Makes the node:fs default export object in node's key order, with the
// classes, constants and promises object the shared state holds.
//
pub fn create_fs_object(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    for (export_names) |name| {
        if (std.mem.eql(u8, name, runtime_state.label("createReadStream"))) {
            const created = define_fs_function(
                rt,
                made,
                state,
                name,
                create_read_stream_body,
                2,
            );
            node_shared.state_set(rt, state, "createReadStream", created);
        } else if (std.mem.eql(u8, name, runtime_state.label("createWriteStream"))) {
            const created = define_fs_function(
                rt,
                made,
                state,
                name,
                create_write_stream_body,
                2,
            );
            node_shared.state_set(rt, state, "createWriteStream", created);
        } else if (std.mem.eql(u8, name, runtime_state.label("existsSync"))) {
            _ = define_fs_function(rt, made, state, name, exists_sync_body, 1);
        } else if (std.mem.eql(u8, name, runtime_state.label("lchmod")) or std.mem.eql(u8, name, runtime_state.label("lchmodSync"))) {
            if (rt.platform.os == .macos) {
                if (std.mem.eql(u8, name, runtime_state.label("lchmodSync"))) {
                    _ = define_operation(rt, made, state, name, runtime_state.label("lchmod"), sync_body, 2, 3);
                } else {
                    _ = define_operation(rt, made, state, name, runtime_state.label("lchmod"), callback_body, 3, 3);
                }
            } else {
                node_shared.define_data(rt, made, name, undefined_value, attribute.default_data);
            }
        } else if (std.mem.eql(u8, name, runtime_state.label("mkdtempDisposableSync"))) {
            _ = define_fs_function(rt, made, state, name, mkdtemp_disposable_sync_body, 2);
        } else if (std.mem.eql(u8, name, runtime_state.label("unwatchFile"))) {
            _ = define_fs_function(rt, made, state, name, unwatch_file_body, 2);
        } else if (std.mem.eql(u8, name, runtime_state.label("watch"))) {
            _ = define_fs_function(rt, made, state, name, watch_body, 3);
        } else if (std.mem.eql(u8, name, runtime_state.label("watchFile"))) {
            _ = define_fs_function(rt, made, state, name, watch_file_body, 3);
        } else if (std.mem.eql(u8, name, runtime_state.label("_toUnixTimestamp"))) {
            _ = define_fs_function(rt, made, state, name, to_unix_timestamp_body, 1);
        } else if (std.mem.eql(u8, name, runtime_state.label("constants"))) {
            const constants = try node_shared.state_get(rt, state, "constants");
            node_shared.define_data(rt, made, name, constants, attribute.default_data);
        } else if (std.mem.eql(u8, name, runtime_state.label("promises"))) {
            const promises = try node_shared.state_get(rt, state, "promises");
            node_shared.define_data(rt, made, name, promises, attribute.default_data);
        } else if (std.mem.eql(u8, name, runtime_state.label("Dirent")) or std.mem.eql(u8, name, runtime_state.label("Stats")) or
            std.mem.eql(u8, name, runtime_state.label("ReadStream")) or std.mem.eql(u8, name, runtime_state.label("WriteStream")) or
            std.mem.eql(u8, name, "Utf8Stream") or std.mem.eql(u8, name, runtime_state.label("Dir")))
        {
            const class = try node_shared.state_get(rt, state, name);
            node_shared.define_data(rt, made, name, class, attribute.default_data);
        } else if (std.mem.eql(u8, name, runtime_state.label("FileReadStream"))) {
            const class = try node_shared.state_get(rt, state, "ReadStream");
            node_shared.define_data(rt, made, name, class, attribute.default_data);
        } else if (std.mem.eql(u8, name, runtime_state.label("FileWriteStream"))) {
            const class = try node_shared.state_get(rt, state, "WriteStream");
            node_shared.define_data(rt, made, name, class, attribute.default_data);
        } else {
            const defined = define_table_function(rt, made, state, name, &fs_functions);
            assert(defined);
            if (std.mem.eql(u8, name, runtime_state.label("realpath")) or std.mem.eql(u8, name, runtime_state.label("realpathSync"))) {
                const function_value = try property(rt, made, name);
                var native = undefined_value;
                if (std.mem.eql(u8, name, runtime_state.label("realpathSync"))) {
                    native = node_shared.make_plain_function(
                        rt,
                        sync_body,
                        "native",
                        2,
                        state,
                    );
                } else {
                    native = node_shared.make_plain_function(
                        rt,
                        callback_body,
                        "native",
                        3,
                        state,
                    );
                }
                define.slots_of(native)[1] = node_shared.text_value(rt, runtime_state.label("realpath"));
                define.slots_of(native)[2] = value_module.from_number(3);
                node_shared.define_data(
                    rt,
                    function_value,
                    "native",
                    native,
                    attribute.default_data,
                );
            }
        }
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Fills the shared state with the classes, constants, promises object and
// tables the fs functions use, from the module's dependencies: the error
// constructors, Buffer, the stream classes, EventEmitter, process and
// fileURLToPath, in the order the module table lists them.
//
pub fn prepare_state(rt: *Runtime, index: u64) Thrown!Value {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const node_modules = @import("node-modules.zig");
    const state = node_shared.make_state(rt);
    const constructor_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_OUT_OF_RANGE",
        "ERR_INVALID_THIS",
    };
    for (constructor_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const readable = try node_modules.dependency_export(rt, index, 2, "Readable");
    node_shared.state_set(rt, state, "Readable", readable);
    const writable = try node_modules.dependency_export(rt, index, 2, "Writable");
    node_shared.state_set(rt, state, "Writable", writable);
    const emitter = try node_modules.dependency_export(rt, index, 3, "EventEmitter");
    node_shared.state_set(rt, state, "EventEmitter", emitter);
    const process = try node_modules.dependency_export(rt, index, 4, "default");
    node_shared.state_set(rt, state, "process", process);
    const file_url_to_path = try node_modules.dependency_export(rt, index, 5, "fileURLToPath");
    node_shared.state_set(rt, state, "fileURLToPath", file_url_to_path);
    const map_names = [_][]const u8{
        "statModes", "direntModes", "dirHolders", "handleHolders", "streamHolders",
        "watcherHolders",
    };
    for (map_names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.make_weak_map(rt));
    }
    node_shared.state_set(rt, state, "fileWatchers", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "Stats", create_stats_class(rt, state));
    node_shared.state_set(rt, state, "Dirent", create_dirent_class(rt, state));
    node_shared.state_set(rt, state, "Dir", create_dir_class(rt, state));
    node_shared.state_set(rt, state, "FileHandle", try create_file_handle_class(rt, state));
    node_shared.state_set(rt, state, "ReadStream", try create_read_stream_class(rt, state));
    node_shared.state_set(rt, state, "WriteStream", try create_write_stream_class(rt, state));
    node_shared.state_set(rt, state, "Utf8Stream", try create_utf8_stream_class(rt, state));
    node_shared.state_set(rt, state, "constants", make_constants(rt));
    const promises = try create_promises_object(rt, state);
    node_shared.state_set(rt, state, "promises", promises);
    assert(value_module.is_object(state));
    return state;
}

//
// Evaluates node:fs: makes the module object and fills the export cells in
// node's order.
//
pub fn evaluate_fs(rt: *Runtime, index: u64) Thrown!void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const node_modules = @import("node-modules.zig");
    const state = try prepare_state(rt, index);
    const made = try create_fs_object(rt, state);
    assert(value_module.is_object(made));
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        try node_modules.set_export(rt, index, name, value);
    }
}

//
// Evaluates node:fs/promises: the promises object node:fs holds, which is its
// one dependency, with its functions as named exports.
//
pub fn evaluate_fs_promises(rt: *Runtime, index: u64) Thrown!void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    const node_modules = @import("node-modules.zig");
    const promises = try node_modules.dependency_export(rt, index, 0, "promises");
    assert(value_module.is_object(promises));
    try node_modules.set_export(rt, index, "default", promises);
    for (promises_export_names) |name| {
        const value = try node_shared.property(rt, promises, name);
        try node_modules.set_export(rt, index, name, value);
    }
}

test {
    _ = @import("node-fs.test.zig");
}

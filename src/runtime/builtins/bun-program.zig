//
// Makes the parts of the Bun global about the program itself and the small functions beside
// them: env, argv, main, the versions, which, concatArrayBuffers, allocUnsafe, pathToFileURL,
// fileURLToPath, peek, sleep, sleepSync, nanoseconds, gc, fetch, the random UUIDs and the zlib
// and zstd functions. They are ports of src/jsc/bindings/BunObject.cpp,
// src/runtime/api/BunObject.rs, src/which/lib.rs, src/jsc/uuid.rs and
// src/runtime/webcore/Crypto.rs of Bun 1.4.5. Compression is node:zlib's, which runs zlib and
// zstd themselves. bun-global.zig calls define_program.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const date = @import("date.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const gc = @import("../gc.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const url_parser = @import("node-url-parser.zig");
const node_web_streams = @import("node-web-streams.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The Bun release whose API jsn gives, which scripts/install-bun.sh pins.
//
pub const bun_version = "1.4.5";

//
// The commit that Bun release was built from, which Bun.revision gives.
//
pub const bun_revision = "a7733435cf40429e3b35c36072769df2052b80f1";

//
// The longest path Bun looks up, MAX_PATH_BYTES on Linux.
//
pub const max_path_bytes: usize = 4096;

//
// The largest time a version 7 UUID holds: 48 bits of milliseconds.
//
pub const max_timestamp: u64 = (1 << 48) - 1;

//
// What the compression functions say of data that is neither text nor bytes.
//
pub const data_message = "data must be a string, ArrayBuffer or ArrayBufferView";

//
// A function the module takes from one of its dependencies: the dependency's position in the
// list of src/lib/node-modules.zig, its export's name and the name the state keeps it under.
//
pub const Taken = struct {
    //
    // The position of the module in the dependencies of node:internal/globals/bun.
    //
    position: u64,

    //
    // The name of the export, and of the state's property.
    //
    name: []const u8,
};

//
// Everything the Bun global takes from node's modules.
//
pub const taken_functions = [_]Taken{
    .{
        .position = 1,
        .name = "Buffer",
    },
    .{
        .position = 2,
        .name = "pathToFileURL",
    },
    .{
        .position = 3,
        .name = "gzipSync",
    },
    .{
        .position = 3,
        .name = "gunzipSync",
    },
    .{
        .position = 3,
        .name = "deflateRawSync",
    },
    .{
        .position = 3,
        .name = "inflateRawSync",
    },
    .{
        .position = 3,
        .name = "inflateSync",
    },
    .{
        .position = 3,
        .name = "zstdCompressSync",
    },
    .{
        .position = 3,
        .name = "zstdDecompressSync",
    },
    .{
        .position = 4,
        .name = "ReadableStream",
    },
    .{
        .position = 5,
        .name = "Response",
    },
    .{
        .position = 5,
        .name = "fetch",
    },
};

//
// Makes the state the Bun global's functions share: what they take from node's modules, the
// process and setTimeout, so a program that replaces a global does not change them.
//
pub fn make_program_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    for (taken_functions) |taken| {
        const value = try node_modules.dependency_export(rt, index, taken.position, taken.name);
        node_shared.state_set(rt, state, taken.name, value);
    }
    const process = try node_modules.dependency_export(rt, index, 0, "default");
    node_shared.state_set(rt, state, "process", process);
    const set_timeout = try node_shared.read_global(rt, "setTimeout");
    node_shared.state_set(rt, state, "setTimeout", set_timeout);
    assert(value_module.is_object(state));
    return state;
}

//
// Defines the members of this file on the Bun object.
//
pub fn define_program(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const process = try node_shared.state_get(rt, state, "process");
    const env = try node_shared.property(rt, process, "env");
    const argv = try node_shared.property(rt, process, "argv");
    const fetch = try node_shared.state_get(rt, state, "fetch");
    const read_only = attribute.enumerable;
    define.define_value(rt, bun, "env", env, read_only);
    define_open(rt, bun, "argv", argv);
    define.define_value(rt, bun, "fetch", fetch, read_only);
    define_open(rt, bun, "embeddedFiles", node_shared.make_array(rt));
    define_open(rt, bun, "enableANSIColors", value_module.from_boolean(try colors_enabled(rt, process)));
    const standalone = value_module.from_boolean(true);
    define.define_value(rt, bun, "isStandaloneExecutable", standalone, read_only);
    define.define_value(rt, bun, "isMainThread", value_module.from_boolean(true), read_only);
    const revision = node_shared.text_value(rt, bun_revision);
    define.define_value(rt, bun, "revision", revision, read_only);
    const version = node_shared.text_value(rt, bun_version);
    define.define_value(rt, bun, "version", version, read_only);
    const with_sha = node_shared.text_value(rt, "v" ++ bun_version ++ " (" ++ bun_revision[0..9] ++ ")");
    define.define_value(rt, bun, "version_with_sha", with_sha, 0);
    define.define_value(rt, bun, "main", try main_path(rt, argv), read_only);
    try define_program_functions(rt, bun, state);
}

//
// Defines the functions of this file on the Bun object, with peek.status on peek.
//
pub fn define_program_functions(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    define_function(rt, bun, "which", which_body, 1, state);
    define_function(rt, bun, "concatArrayBuffers", concat_array_buffers_body, 3, state);
    define_function(rt, bun, "allocUnsafe", alloc_unsafe_body, 1, state);
    define_function(rt, bun, "pathToFileURL", path_to_file_url_body, 1, state);
    define_function(rt, bun, "fileURLToPath", file_url_to_path_body, 1, state);
    define_function(rt, bun, "gc", gc_body, 1, state);
    define_function(rt, bun, "nanoseconds", nanoseconds_body, 0, state);
    define_function(rt, bun, "sleep", sleep_body, 1, state);
    define_function(rt, bun, "sleepSync", sleep_sync_body, 1, state);
    define_function(rt, bun, "randomUUIDv7", random_uuid_v7_body, 2, state);
    define_function(rt, bun, "randomUUIDv5", random_uuid_v5_body, 3, state);
    define_function(rt, bun, "gzipSync", gzip_sync_body, 1, state);
    define_function(rt, bun, "gunzipSync", gunzip_sync_body, 1, state);
    define_function(rt, bun, "deflateSync", deflate_sync_body, 1, state);
    define_function(rt, bun, "inflateSync", inflate_sync_body, 1, state);
    define_function(rt, bun, "zstdCompressSync", zstd_compress_sync_body, 1, state);
    define_function(rt, bun, "zstdDecompressSync", zstd_decompress_sync_body, 1, state);
    define_function(rt, bun, "zstdCompress", zstd_compress_body, 1, state);
    define_function(rt, bun, "zstdDecompress", zstd_decompress_body, 1, state);
    const peek = node_shared.make_plain_function(rt, peek_body, "", 1, state);
    const status = node_shared.make_plain_function(rt, peek_status_body, "", 1, state);
    define.define_value(rt, peek, "status", status, attribute.enumerable);
    define_open(rt, bun, "peek", peek);
    assert(value_module.is_object(peek));
}

//
// Defines a member a program may replace but not delete, as most of the Bun object's are.
//
pub fn define_open(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    define.define_value(rt, target, name, value, attribute.writable | attribute.enumerable);
}

//
// Defines a function a program may replace but not delete.
//
pub fn define_function(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
) void {
    define_open(rt, target, name, node_shared.make_plain_function(rt, body, name, length, state));
}

//
// Returns Bun.main, the path of the program's entry: the second of process.argv.
//
pub fn main_path(rt: *Runtime, argv: Value) Thrown!Value {
    if (try node_shared.array_length(rt, argv) < 2) {
        return node_shared.text_value(rt, "");
    }
    return node_shared.array_at(rt, argv, 1);
}

//
// Returns Bun.enableANSIColors: whether standard output or standard error shows colours, which
// Bun reads from NO_COLOR, FORCE_COLOR and whether either is a terminal.
//
pub fn colors_enabled(rt: *Runtime, process: Value) Thrown!bool {
    const env = try node_shared.property(rt, process, "env");
    const forced = try node_shared.property(rt, env, "FORCE_COLOR");
    if (forced != undefined_value) {
        const text = try node_url.text_argument(rt, forced);
        defer node_url.allocator_of(rt).free(text);
        if (text.len == 0 or is_truthy_setting(text)) {
            return true;
        }
    }
    const refused = try node_shared.property(rt, env, "NO_COLOR");
    if (refused != undefined_value) {
        const text = try node_url.text_argument(rt, refused);
        defer node_url.allocator_of(rt).free(text);
        if (is_truthy_setting(text)) {
            return false;
        }
    }
    return platform_module.fd_is_tty(&rt.platform, 1) or platform_module.fd_is_tty(&rt.platform, 2);
}

//
// Returns whether an environment setting's text means yes, as string_is_truthy of
// src/bun_core/env_var.rs reads it.
//
pub fn is_truthy_setting(text: []const u8) bool {
    for ([_][]const u8{ "", "0", "false", "no", "off" }) |refusal| {
        if (std.ascii.eqlIgnoreCase(text, refusal)) {
            return false;
        }
    }
    return true;
}

//
// Throws an error with a code, as Bun's error_with_code makes one.
//
pub fn throw_with_code(rt: *Runtime, kind: errors.ErrorKind, code: []const u8, message: []const u8) Thrown {
    const made = errors.create_error(rt, kind, message);
    define.define_value(rt, made, "code", node_shared.text_value(rt, code), attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Throws an error with a code and a message made from a format.
//
pub fn throw_formatted(
    rt: *Runtime,
    kind: errors.ErrorKind,
    code: []const u8,
    comptime format: []const u8,
    values: anytype,
) Thrown {
    const allocator = node_url.allocator_of(rt);
    const message = std.fmt.allocPrint(allocator, format, values) catch node_url.out_of_memory(rt);
    defer allocator.free(message);
    return throw_with_code(rt, kind, code, message);
}

//
// Returns whether the value is an ArrayBuffer or a view of one.
//
pub fn is_bytes(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return switch (object_layout.class_of(value)) {
        .typed_array, .data_view, .array_buffer => true,
        else => false,
    };
}

//
// Returns the bytes of a string, as UTF-8, or of a buffer, or throws that `name` must be one.
// Owned by the caller.
//
pub fn string_or_bytes(rt: *Runtime, value: Value, comptime name: []const u8) Thrown![]u8 {
    if (value_module.is_string(value)) {
        return node_url.utf8_of_string(rt, value);
    }
    if (!is_bytes(value)) {
        const message = name ++ " must be a string, ArrayBuffer or ArrayBufferView";
        return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
    }
    const bytes = try node_buffer.bytes_argument(rt, value);
    return node_url.allocator_of(rt).dupe(u8, bytes) catch node_url.out_of_memory(rt);
}

//
// Bun.which: the path of the executable `command` names, from PATH or the option of that name,
// or null.
//
pub fn which_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const command_value = argument(call, 0);
    if (value_module.is_nullish(command_value)) {
        return null_value;
    }
    const command = try node_url.text_argument(rt, command_value);
    defer allocator.free(command);
    const options = argument(call, 1);
    const path_option = try which_option(rt, options, "PATH");
    defer if (path_option) |text| allocator.free(text);
    const cwd_option = try which_option(rt, options, "cwd");
    defer if (cwd_option) |text| allocator.free(text);
    if (command.len >= max_path_bytes) {
        return errors.throw_error(rt, .@"error", "bin path is too long");
    }
    const path = path_option orelse try environment_path(rt, node_shared.state_of(call));
    defer if (path_option == null) allocator.free(path);
    var directory_buffer: [max_path_bytes * 2]u8 = undefined;
    const cwd = cwd_option orelse
        (platform_module.current_directory(&rt.platform, &directory_buffer) orelse "");
    const found = find_executable(rt, path, cwd, command) orelse return null_value;
    defer allocator.free(found);
    return node_url.value_of_utf8(rt, found);
}

//
// Reads one option of Bun.which as text, or null when it is not given. Owned by the caller.
//
pub fn which_option(rt: *Runtime, options: Value, name: []const u8) Thrown!?[]u8 {
    if (!node_shared.has_object_type(options)) {
        return null;
    }
    const value = try node_shared.property(rt, options, name);
    if (value == undefined_value) {
        return null;
    }
    return try node_url.text_argument(rt, value);
}

//
// Returns the program's PATH, or empty text when it has none. Owned by the caller.
//
pub fn environment_path(rt: *Runtime, state: Value) Thrown![]u8 {
    const process = try node_shared.state_get(rt, state, "process");
    const env = try node_shared.property(rt, process, "env");
    const value = try node_shared.property(rt, env, "PATH");
    if (value == undefined_value) {
        return node_url.allocator_of(rt).dupe(u8, "") catch node_url.out_of_memory(rt);
    }
    return node_url.text_argument(rt, value);
}

//
// Finds an executable as src/which/lib.rs does: an absolute command as it is, a command with a
// separator against the working directory, and any other in each folder of `path`. Returns its
// path, owned by the caller, or null.
//
pub fn find_executable(rt: *Runtime, path: []const u8, cwd: []const u8, command: []const u8) ?[]u8 {
    if (command.len == 0) {
        return null;
    }
    const windows = rt.platform.os == .windows;
    if (node_url.is_absolute_path(command, windows)) {
        return executable_at(rt, "", "", command);
    }
    const has_folder = std.mem.indexOfScalar(u8, command, '/') != null or
        (windows and std.mem.indexOfScalar(u8, command, '\\') != null);
    if (has_folder) {
        if (cwd.len == 0) {
            return null;
        }
        var relative = command;
        if (std.mem.startsWith(u8, relative, "./")) {
            relative = relative[2..];
        }
        return executable_at(rt, "", cwd, relative);
    }
    var separator: u8 = ':';
    if (windows) {
        separator = ';';
    }
    var folders = std.mem.tokenizeScalar(u8, path, separator);
    while (folders.next()) |folder| {
        var prefix: []const u8 = "";
        if (!windows and !node_url.is_absolute_path(folder, false)) {
            if (node_url.is_absolute_path(cwd, false)) {
                prefix = cwd;
            }
        }
        if (executable_at(rt, prefix, folder, command)) |found| {
            return found;
        }
    }
    return null;
}

//
// Returns the path of `command` in `folder`, itself below `prefix`, when an executable file is
// there: on Windows as it is spelled when it ends in an executable's extension, and with each
// such extension otherwise. Owned by the caller.
//
pub fn executable_at(rt: *Runtime, prefix: []const u8, folder: []const u8, command: []const u8) ?[]u8 {
    const allocator = node_url.allocator_of(rt);
    const windows = rt.platform.os == .windows;
    var separator: u8 = '/';
    if (windows) {
        separator = '\\';
    }
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(allocator);
    for ([_][]const u8{ prefix, folder }) |part| {
        joined.appendSlice(allocator, part) catch node_url.out_of_memory(rt);
        if (part.len > 0 and part[part.len - 1] != '/' and part[part.len - 1] != separator) {
            joined.append(allocator, separator) catch node_url.out_of_memory(rt);
        }
    }
    joined.appendSlice(allocator, command) catch node_url.out_of_memory(rt);
    if (joined.items.len >= max_path_bytes) {
        return null;
    }
    if (!windows) {
        if (is_executable_file(rt, joined.items)) {
            return joined.toOwnedSlice(allocator) catch node_url.out_of_memory(rt);
        }
        return null;
    }
    std.mem.replaceScalar(u8, joined.items, '/', '\\');
    if (ends_with_executable_extension(command)) {
        if (is_executable_file(rt, joined.items)) {
            return joined.toOwnedSlice(allocator) catch node_url.out_of_memory(rt);
        }
        return null;
    }
    const spelled = joined.items.len;
    for (windows_extensions) |extension| {
        joined.shrinkRetainingCapacity(spelled);
        joined.appendSlice(allocator, extension) catch node_url.out_of_memory(rt);
        if (is_executable_file(rt, joined.items)) {
            return joined.toOwnedSlice(allocator) catch node_url.out_of_memory(rt);
        }
    }
    return null;
}

//
// The extensions of an executable on Windows, in the order Bun tries them.
//
pub const windows_extensions = [_][]const u8{ ".exe", ".cmd", ".bat", ".com" };

//
// Returns whether a command ends in one of the executable extensions, in any case.
//
pub fn ends_with_executable_extension(command: []const u8) bool {
    for (windows_extensions) |extension| {
        if (std.ascii.endsWithIgnoreCase(command, extension)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether an ordinary file the program may run is at `path`.
//
pub fn is_executable_file(rt: *Runtime, path: []const u8) bool {
    var found: platform_module.FileStat = undefined;
    if (platform_module.file_stat_path(&rt.platform, path, true, &found) != 0) {
        return false;
    }
    if (found.mode & 0o170000 != 0o100000) {
        return false;
    }
    return platform_module.file_access(&rt.platform, path, 1) == 0;
}

//
// Bun.concatArrayBuffers: one ArrayBuffer, or Uint8Array when the third argument is true, of
// the bytes of an array's buffers and views, cut to the length given.
//
pub fn concat_array_buffers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.arguments.len < 1) {
        return errors.throw_type_error(rt, "Expected at least one argument");
    }
    var max_length: u64 = std.math.maxInt(u64);
    if (value_module.is_number(argument(call, 1))) {
        const number = value_module.to_number_unchecked(argument(call, 1));
        if (std.math.isNan(number) or number < 0) {
            return errors.throw_range_error(rt, "Maximum length must be >= 0");
        }
        if (!std.math.isInf(number)) {
            max_length = conversions.number_to_uint32(number);
        }
    }
    const list = argument(call, 0);
    if (!try object.is_array_or_throw(rt, list)) {
        return errors.throw_type_error(rt, "Argument must be an array");
    }
    const allocator = node_url.allocator_of(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(allocator);
    const count = try node_shared.array_length(rt, list);
    for (0..count) |index| {
        const element = try node_shared.array_at(rt, list, index);
        if (!is_bytes(element)) {
            return errors.throw_type_error(rt, "Expected TypedArray");
        }
        const held = try node_buffer.bytes_argument(rt, element);
        bytes.appendSlice(allocator, held) catch node_url.out_of_memory(rt);
    }
    const length = @min(bytes.items.len, max_length);
    const made = try make_uint8_array_of(rt, bytes.items[0..length]);
    if (conversions.to_boolean(argument(call, 2))) {
        return made;
    }
    return node_shared.property(rt, made, "buffer");
}

//
// Makes a Uint8Array that holds a copy of `bytes`.
//
pub fn make_uint8_array_of(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const made = try node_web_streams.make_uint8_array(rt, bytes.len);
    const held = try node_buffer.bytes_argument(rt, made);
    assert(held.len == bytes.len);
    @memcpy(held, bytes);
    return made;
}

//
// Bun.allocUnsafe: a Uint8Array of a whole number of bytes.
//
pub fn alloc_unsafe_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const size = argument(call, 0);
    if (!value_module.is_number(size)) {
        const allocator = node_url.allocator_of(rt);
        const received = try described_value(rt, size);
        defer allocator.free(received);
        return throw_formatted(
            rt,
            .type_error,
            "ERR_INVALID_ARG_TYPE",
            "The \"size\" argument must be of type number. Received {s}",
            .{received},
        );
    }
    const number = value_module.to_number_unchecked(size);
    const received = try number_text(rt, size);
    defer node_url.allocator_of(rt).free(received);
    if (number != @trunc(number) or std.math.isNan(number)) {
        return throw_formatted(
            rt,
            .range_error,
            "ERR_OUT_OF_RANGE",
            "The value of \"size\" is out of range. It must be an integer. Received {s}",
            .{received},
        );
    }
    if (number < 0 or number > 4294967295) {
        return throw_formatted(
            rt,
            .range_error,
            "ERR_OUT_OF_RANGE",
            "The value of \"size\" is out of range. It must be >= 0 && <= 4294967295. Received {s}",
            .{received},
        );
    }
    return node_web_streams.make_uint8_array(rt, @intFromFloat(number));
}

//
// Returns a number's text as JavaScript prints it. Owned by the caller.
//
pub fn number_text(rt: *Runtime, number: Value) Thrown![]u8 {
    return node_url.text_argument(rt, number);
}

//
// Describes the value an argument's error received, as node's describeReceived does for the
// values these functions refuse. Owned by the caller.
//
pub fn described_value(rt: *Runtime, value: Value) Thrown![]u8 {
    const allocator = node_url.allocator_of(rt);
    if (value_module.is_nullish(value)) {
        return node_url.text_argument(rt, value);
    }
    if (value_module.is_object(value)) {
        const constructor = try node_shared.property(rt, value, "constructor");
        if (node_shared.is_function_value(rt, constructor)) {
            const name = try node_url.text_argument(rt, try node_shared.property(rt, constructor, "name"));
            defer allocator.free(name);
            return std.fmt.allocPrint(allocator, "an instance of {s}", .{name}) catch
                node_url.out_of_memory(rt);
        }
        return allocator.dupe(u8, "an object") catch node_url.out_of_memory(rt);
    }
    if (value_module.is_string(value)) {
        const text = node_url.utf8_of_string(rt, value);
        defer allocator.free(text);
        return std.fmt.allocPrint(allocator, "type string ('{s}')", .{text}) catch
            node_url.out_of_memory(rt);
    }
    var kind: []const u8 = "number";
    if (value_module.is_boolean(value)) {
        kind = "boolean";
    } else {
        if (value_module.is_symbol(value)) {
            return allocator.dupe(u8, "type symbol") catch node_url.out_of_memory(rt);
        }
        if (value_module.is_bigint(value)) {
            kind = "bigint";
        }
    }
    const text = try node_url.text_argument(rt, value);
    defer allocator.free(text);
    return std.fmt.allocPrint(allocator, "type {s} ({s})", .{ kind, text }) catch
        node_url.out_of_memory(rt);
}

//
// Bun.pathToFileURL: the file URL of a path, made absolute from the working directory.
//
pub fn path_to_file_url_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const path = try conversions.to_string(rt, argument(call, 0));
    const state = node_shared.state_of(call);
    const make = try node_shared.state_get(rt, state, "pathToFileURL");
    return function.call(rt, make, undefined_value, &.{path});
}

//
// Bun.fileURLToPath: the path of a file URL, given as text or as a URL object.
//
pub fn file_url_to_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const given = argument(call, 0);
    var text = given;
    if (value_module.is_object(given)) {
        text = try node_shared.property(rt, given, "href");
    }
    if (!value_module.is_string(text)) {
        const received = try described_value(rt, given);
        defer allocator.free(received);
        return throw_formatted(
            rt,
            .type_error,
            "ERR_INVALID_ARG_TYPE",
            "The \"url\" argument must be of type string. Received {s}",
            .{received},
        );
    }
    return file_path_of_url(rt, text);
}

//
// Reads the path of a file URL's text with the URL parser node:url uses, refusing what
// functionFileURLToPath refuses: another scheme, a host except on Windows, and an encoded
// separator.
//
pub fn file_path_of_url(rt: *Runtime, text: Value) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const input = node_url.utf8_of_string(rt, text);
    defer allocator.free(input);
    const windows = rt.platform.os == .windows;
    var url = (url_parser.parse(allocator, input, null) catch node_url.out_of_memory(rt)) orelse {
        return throw_with_code(rt, .type_error, "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
    };
    defer url.deinit(allocator);
    if (!std.mem.eql(u8, url.scheme, "file")) {
        return throw_with_code(rt, .type_error, "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
    }
    if (!windows) {
        if (url.host) |host| {
            if (host.len > 0) {
                return throw_formatted(
                    rt,
                    .type_error,
                    "ERR_INVALID_FILE_URL_HOST",
                    "File URL host must be \"localhost\" or empty on {s}",
                    .{node_url.platform_name(rt)},
                );
            }
        }
    }
    const path = url_parser.pathname_of(allocator, &url) catch node_url.out_of_memory(rt);
    defer allocator.free(path);
    const encoded_slash = std.ascii.indexOfIgnoreCase(path, "%2f") != null;
    const encoded_backslash = windows and std.ascii.indexOfIgnoreCase(path, "%5c") != null;
    if (encoded_slash or encoded_backslash) {
        var message: []const u8 = "File URL path must not include encoded / characters";
        if (windows) {
            message = "File URL path must not include encoded \\ or / characters";
        }
        return throw_with_code(rt, .type_error, "ERR_INVALID_FILE_URL_PATH", message);
    }
    const found = try node_url.path_of_file_url(rt, &url, windows, .text, text);
    defer allocator.free(found);
    return node_url.value_of_utf8(rt, found);
}

//
// Bun.peek: the value or the reason of a promise that has settled, and any other value as it is.
//
pub fn peek_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(@intFromPtr(rt) != 0);
    const value = argument(call, 0);
    if (promise.is_promise(value) and !promise.is_pending(value)) {
        return promise.promise_of(value).result;
    }
    return value;
}

//
// Bun.peek.status: "pending", "fulfilled" or "rejected"; a value that is no promise counts as
// fulfilled.
//
pub fn peek_status_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (promise.is_promise(value)) {
        if (promise.is_pending(value)) {
            return node_shared.text_value(rt, "pending");
        }
        if (promise.promise_of(value).state == object_layout.promise_state.rejected) {
            return node_shared.text_value(rt, "rejected");
        }
    }
    return node_shared.text_value(rt, "fulfilled");
}

//
// Bun.gc: collects garbage and returns the bytes the heap holds afterwards.
//
pub fn gc_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(@intFromPtr(call) != 0);
    gc.collect_garbage(rt);
    return value_module.from_number(@floatFromInt(rt.heap.live_bytes));
}

//
// Bun.nanoseconds: the time since the program started.
//
pub fn nanoseconds_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(@intFromPtr(call) != 0);
    const now = platform_module.monotonic_nanoseconds(&rt.platform);
    return value_module.from_number(@floatFromInt(now -| rt.loop_start_nanoseconds));
}

//
// Returns the time of day in milliseconds since the epoch.
//
pub fn wall_clock(rt: *Runtime) f64 {
    const nanoseconds = platform_module.wall_clock_nanoseconds(&rt.platform);
    return @as(f64, @floatFromInt(nanoseconds)) / std.time.ns_per_ms;
}

//
// Bun.sleep: a promise that a timer fulfils with undefined after the milliseconds given, or at
// the Date given.
//
pub fn sleep_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var milliseconds = argument(call, 0);
    if (date.is_date(milliseconds)) {
        const left = try date.this_time_value(rt, milliseconds) - wall_clock(rt);
        milliseconds = value_module.from_number(@max(@ceil(left), 0));
    }
    if (!value_module.is_number(milliseconds)) {
        return errors.throw_type_error(rt, "sleep expects a number (milliseconds)");
    }
    const made = promise.create_intrinsic_promise(rt);
    const resolving = promise.create_resolving_functions(rt, made);
    const set_timeout = try node_shared.state_get(rt, node_shared.state_of(call), "setTimeout");
    _ = try function.call(rt, set_timeout, undefined_value, &.{ resolving[0], milliseconds });
    return made;
}

//
// Bun.sleepSync: stops the whole program for the milliseconds given.
//
pub fn sleep_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (!value_module.is_number(value)) {
        return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", "milliseconds must be a number");
    }
    const number = value_module.to_number_unchecked(value);
    var milliseconds: i32 = 0;
    if (!std.math.isNan(number)) {
        milliseconds = std.math.lossyCast(i32, number);
    }
    if (milliseconds < 0) {
        return throw_formatted(
            rt,
            .type_error,
            "ERR_INVALID_ARG_TYPE",
            "argument to sleepSync must not be negative, got {d}",
            .{milliseconds},
        );
    }
    const nanoseconds = @as(u64, @intCast(milliseconds)) * std.time.ns_per_ms;
    platform_module.sleep_nanoseconds(&rt.platform, nanoseconds);
    return undefined_value;
}

//
// The forms the UUID functions give: text with hyphens, the bytes, or the bytes as base64.
//
pub const Encoding = enum { hex, buffer, base64, base64url };

//
// Reads the name of a UUID's encoding, or throws Bun's ERR_UNKNOWN_ENCODING.
//
pub fn encoding_argument(rt: *Runtime, value: Value) Thrown!Encoding {
    const text = try node_url.text_argument(rt, value);
    defer node_url.allocator_of(rt).free(text);
    inline for (@typeInfo(Encoding).@"enum".fields) |field| {
        if (std.ascii.eqlIgnoreCase(text, field.name)) {
            return @field(Encoding, field.name);
        }
    }
    const message = "Encoding must be one of base64, base64url, hex, or buffer";
    return throw_with_code(rt, .type_error, "ERR_UNKNOWN_ENCODING", message);
}

//
// Gives a UUID's 16 bytes in the encoding asked for.
//
pub fn encode_uuid(rt: *Runtime, state: Value, bytes: *const [16]u8, encoding: Encoding) Thrown!Value {
    switch (encoding) {
        .hex => {
            const hex = std.fmt.bytesToHex(bytes, .lower);
            var text: [36]u8 = undefined;
            const groups = [_][2]usize{ .{ 0, 8 }, .{ 8, 12 }, .{ 12, 16 }, .{ 16, 20 }, .{ 20, 32 } };
            var at: usize = 0;
            for (groups) |group| {
                if (at > 0) {
                    text[at] = '-';
                    at += 1;
                }
                @memcpy(text[at..][0 .. group[1] - group[0]], hex[group[0]..group[1]]);
                at += group[1] - group[0];
            }
            assert(at == text.len);
            return node_shared.text_value(rt, &text);
        },
        .buffer => {
            const view = try make_uint8_array_of(rt, bytes);
            const buffer = try node_shared.state_get(rt, state, "Buffer");
            const held = try node_shared.property(rt, view, "buffer");
            return node_shared.call_method(rt, buffer, "from", &.{held});
        },
        .base64 => {
            var text: [24]u8 = undefined;
            return node_shared.text_value(rt, std.base64.standard.Encoder.encode(&text, bytes));
        },
        .base64url => {
            var text: [22]u8 = undefined;
            return node_shared.text_value(rt, std.base64.url_safe_no_pad.Encoder.encode(&text, bytes));
        },
    }
}

//
// Bun.randomUUIDv7: a UUID of the time given, or of now, a counter and random bits.
//
pub fn random_uuid_v7_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const first = argument(call, 0);
    var encoding: Encoding = .hex;
    if (value_module.is_string(first)) {
        encoding = try encoding_argument(rt, first);
    }
    var timestamp_value = undefined_value;
    if (call.arguments.len > 1) {
        timestamp_value = argument(call, 1);
    } else {
        if (!value_module.is_string(first)) {
            timestamp_value = first;
        }
    }
    const explicit = timestamp_value != undefined_value;
    var timestamp: u64 = undefined;
    if (explicit) {
        timestamp = try timestamp_argument(rt, timestamp_value);
    } else {
        timestamp = @intFromFloat(@max(@floor(wall_clock(rt)), 0));
    }
    var random: [10]u8 = undefined;
    platform_module.fill_random(&rt.platform, &random);
    const seed: u32 = std.mem.readInt(u16, random[8..10], .little) & 0x07ff;
    const next = try next_uuid_time(rt, state, timestamp, seed, explicit);
    var bytes: [16]u8 = undefined;
    std.mem.writeInt(u48, bytes[0..6], @intCast(next.timestamp), .big);
    std.mem.writeInt(u16, bytes[6..8], @intCast(0x7000 | next.count), .big);
    bytes[8] = 0x80 | (random[0] & 0x3f);
    @memcpy(bytes[9..16], random[1..8]);
    return encode_uuid(rt, state, &bytes, encoding);
}

//
// Reads the time of a version 7 UUID, a Date or a whole number of milliseconds of 48 bits.
//
pub fn timestamp_argument(rt: *Runtime, value: Value) Thrown!u64 {
    var number: f64 = undefined;
    if (date.is_date(value)) {
        number = try date.this_time_value(rt, value);
    } else {
        if (!value_module.is_number(value)) {
            const received = try described_value(rt, value);
            defer node_url.allocator_of(rt).free(received);
            return throw_formatted(
                rt,
                .type_error,
                "ERR_INVALID_ARG_TYPE",
                "The \"timestamp\" argument must be of type number. Received {s}",
                .{received},
            );
        }
        number = value_module.to_number_unchecked(value);
    }
    const in_range = number >= 0 and number <= @as(f64, @floatFromInt(max_timestamp));
    if (in_range and number == @trunc(number)) {
        return @intFromFloat(number);
    }
    const received = try number_text(rt, value_module.from_number(number));
    defer node_url.allocator_of(rt).free(received);
    if (!in_range) {
        return throw_formatted(
            rt,
            .range_error,
            "ERR_OUT_OF_RANGE",
            "The value of \"timestamp\" is out of range. It must be >= 0 and <= {d}. Received {s}",
            .{ max_timestamp, received },
        );
    }
    return throw_formatted(
        rt,
        .range_error,
        "ERR_OUT_OF_RANGE",
        "The value of \"timestamp\" is out of range. It must be an integer. Received {s}",
        .{received},
    );
}

//
// The time and the counter of one version 7 UUID.
//
pub const UuidTime = struct {
    //
    // The milliseconds, which run ahead of the clock when the counter is used up.
    //
    timestamp: u64,

    //
    // The 12-bit counter.
    //
    count: u32,
};

//
// Returns the time and counter of the next version 7 UUID, as UUID7::next does, so each UUID
// sorts after the one before it: a new millisecond starts the counter at `seed`, and the same
// one counts on. The clock's UUIDs and those of a given time count apart, and the shared state
// holds the last of each.
//
pub fn next_uuid_time(rt: *Runtime, state: Value, timestamp: u64, seed: u32, explicit: bool) Thrown!UuidTime {
    var names = [_][]const u8{ "uuidTimestamp", "uuidTimestamp", "uuidCounter" };
    if (explicit) {
        names = .{ "uuidRequested", "uuidEmitted", "uuidExplicitCounter" };
    }
    const requested = try node_shared.state_get(rt, state, names[0]);
    var next: UuidTime = .{
        .timestamp = timestamp,
        .count = seed,
    };
    if (requested != undefined_value) {
        const last: u64 = @intFromFloat(value_module.to_number_unchecked(requested));
        var counts_on = timestamp <= last;
        if (explicit) {
            counts_on = timestamp == last;
        }
        if (counts_on) {
            const emitted = try node_shared.state_get(rt, state, names[1]);
            const counter = try node_shared.state_get(rt, state, names[2]);
            next.timestamp = @intFromFloat(value_module.to_number_unchecked(emitted));
            next.count = @intFromFloat(value_module.to_number_unchecked(counter) + 1);
        }
    }
    if (next.count > 0x0fff) {
        next.timestamp = @min(next.timestamp + 1, max_timestamp);
        next.count = seed;
    }
    if (explicit) {
        node_shared.state_set(rt, state, names[0], value_module.from_number(@floatFromInt(timestamp)));
    }
    node_shared.state_set(rt, state, names[1], value_module.from_number(@floatFromInt(next.timestamp)));
    node_shared.state_set(rt, state, names[2], value_module.from_number(@floatFromInt(next.count)));
    return next;
}

//
// Bun.randomUUIDv5: the UUID that the SHA-1 of a namespace and a name gives.
//
pub fn random_uuid_v5_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const name = try string_or_bytes(rt, argument(call, 0), "name");
    defer allocator.free(name);
    const namespace_value = argument(call, 1);
    const given = try string_or_bytes(rt, namespace_value, "namespace");
    defer allocator.free(given);
    var encoding: Encoding = .hex;
    if (value_module.is_string(argument(call, 2))) {
        encoding = try encoding_argument(rt, argument(call, 2));
    }
    var namespace: [16]u8 = undefined;
    if (value_module.is_string(namespace_value)) {
        namespace = namespace_of(given) orelse {
            const message = "Invalid UUID format for namespace";
            return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_VALUE", message);
        };
    } else {
        if (given.len != 16) {
            const message = "Namespace must be exactly 16 bytes";
            return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_VALUE", message);
        }
        @memcpy(&namespace, given);
    }
    var hasher = std.crypto.hash.Sha1.init(.{});
    hasher.update(&namespace);
    hasher.update(name);
    const digest = hasher.finalResult();
    var bytes: [16]u8 = digest[0..16].*;
    bytes[6] = (bytes[6] & 0x0f) | 0x50;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return encode_uuid(rt, node_shared.state_of(call), &bytes, encoding);
}

//
// Returns the bytes of a UUID's namespace: a UUID of 36 characters, or the name of one of the
// four that RFC 4122 gives, which differ in their fourth byte alone. Returns null for any other
// text.
//
pub fn namespace_of(text: []const u8) ?[16]u8 {
    var bytes: [16]u8 = undefined;
    if (text.len == 36) {
        var digits: [32]u8 = undefined;
        var count: usize = 0;
        for (text, 0..) |byte, index| {
            const hyphen = index == 8 or index == 13 or index == 18 or index == 23;
            if (hyphen) {
                if (byte != '-') {
                    return null;
                }
            } else {
                digits[count] = byte;
                count += 1;
            }
        }
        assert(count == digits.len);
        _ = std.fmt.hexToBytes(&bytes, &digits) catch {
            return null;
        };
        return bytes;
    }
    const names = [_][]const u8{ "dns", "url", "oid", "", "x500" };
    for (names, 0..) |name, index| {
        if (name.len > 0 and std.ascii.eqlIgnoreCase(text, name)) {
            bytes = .{ 0x6b, 0xa7, 0xb8, 0x10, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8 };
            bytes[3] += @intCast(index);
            return bytes;
        }
    }
    return null;
}

//
// Checks the data and the options of a zlib or zstd function and returns the options as an
// object, an empty one when none are given. `dictionary` is the name Bun's error gives them.
//
pub fn compression_options(rt: *Runtime, call: *const NativeCall, comptime dictionary: []const u8) Thrown!Value {
    const data = argument(call, 0);
    if (!value_module.is_string(data) and !is_bytes(data)) {
        return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", data_message);
    }
    const options = argument(call, 1);
    if (value_module.is_nullish(options)) {
        return object.create_plain_object(rt);
    }
    if (!node_shared.has_object_type(options)) {
        const message = dictionary ++ " must be an object";
        return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
    }
    return options;
}

//
// Checks the library option of the zlib functions. Both libraries Bun names write and read the
// same formats, and zlib does the work of either here.
//
pub fn check_library(rt: *Runtime, options: Value) Thrown!void {
    const library = try node_shared.property(rt, options, "library");
    if (value_module.is_nullish(library)) {
        return;
    }
    const text = try node_url.text_argument(rt, library);
    defer node_url.allocator_of(rt).free(text);
    for ([_][]const u8{ "", "zlib", "libdeflate" }) |name| {
        if (std.mem.eql(u8, text, name)) {
            return;
        }
    }
    const message = "Expected library to be one of 'zlib' or 'libdeflate'";
    return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
}

//
// Calls one of node:zlib's functions, `name`, with the data and options, and returns its result
// as a plain Uint8Array.
//
pub fn call_zlib(rt: *Runtime, call: *const NativeCall, name: []const u8, options: Value) Thrown!Value {
    const run = try node_shared.state_get(rt, node_shared.state_of(call), name);
    const made = function.call(rt, run, undefined_value, &.{ argument(call, 0), options }) catch {
        return throw_zlib(rt, promise.take_exception(rt));
    };
    return make_uint8_array_of(rt, try node_buffer.bytes_argument(rt, made));
}

//
// Throws the error Bun gives for one of node:zlib's: zlib's own message and no code, and "Zlib
// returned an error" for data that ends early, which has no message of zlib's.
//
pub fn throw_zlib(rt: *Runtime, thrown: Value) Thrown {
    const allocator = node_url.allocator_of(rt);
    if (!value_module.is_object(thrown)) {
        return runtime_state.throw_value(rt, thrown);
    }
    const code = try node_shared.property(rt, thrown, "code");
    if (!value_module.is_string(code)) {
        return runtime_state.throw_value(rt, thrown);
    }
    const code_text = node_url.utf8_of_string(rt, code);
    defer allocator.free(code_text);
    if (!std.mem.startsWith(u8, code_text, "Z_")) {
        return runtime_state.throw_value(rt, thrown);
    }
    if (std.mem.eql(u8, code_text, "Z_BUF_ERROR")) {
        return errors.throw_error(rt, .@"error", "Zlib returned an error");
    }
    const message = try node_url.text_argument(rt, try node_shared.property(rt, thrown, "message"));
    defer allocator.free(message);
    return errors.throw_error(rt, .@"error", message);
}

//
// Compresses with zlib at the level, memory level and strategy the options give, as
// gzip_or_deflate_sync does, with a window of 32 KiB.
//
pub fn compress_zlib(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    const options = try compression_options(rt, call, "ZlibCompressionOptions");
    try check_library(rt, options);
    const passed = object.create_plain_object(rt);
    for ([_][]const u8{ "level", "memLevel", "strategy" }) |option| {
        const value = try node_shared.property(rt, options, option);
        if (value != undefined_value) {
            const whole = std.math.lossyCast(i32, try conversions.to_number(rt, value));
            const number = value_module.from_number(@floatFromInt(whole));
            define.define_value(rt, passed, option, number, attribute.default_data);
        }
    }
    const level = try node_shared.property(rt, passed, "level");
    if (level != undefined_value) {
        const number = value_module.to_number_unchecked(level);
        if (number < -1 or number > 9) {
            return errors.throw_error(rt, .@"error", "Zlib error: Invalid argument");
        }
    }
    return call_zlib(rt, call, name, passed);
}

//
// Bun.gzipSync: the data in the gzip format.
//
pub fn gzip_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compress_zlib(rt, call, "gzipSync");
}

//
// Bun.deflateSync: the data as a raw deflate stream.
//
pub fn deflate_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return compress_zlib(rt, call, "deflateRawSync");
}

//
// Bun.gunzipSync: the data of a gzip file.
//
pub fn gunzip_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const options = try compression_options(rt, call, "ZlibDecompressionOptions");
    try check_library(rt, options);
    return call_zlib(rt, call, "gunzipSync", undefined_value);
}

//
// Bun.inflateSync: the data of a raw deflate stream, or of a zlib stream when windowBits is
// positive.
//
pub fn inflate_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const options = try compression_options(rt, call, "ZlibDecompressionOptions");
    try check_library(rt, options);
    const window_bits = try node_shared.property(rt, options, "windowBits");
    if (window_bits != undefined_value) {
        const number = try conversions.to_number(rt, window_bits);
        if (number > 0) {
            return call_zlib(rt, call, "inflateSync", undefined_value);
        }
    }
    return call_zlib(rt, call, "inflateRawSync", undefined_value);
}

//
// Calls node:zlib's zstd function `name` and returns the Buffer it makes, with Bun's ERR_ZSTD
// error for data that is not zstd's.
//
pub fn call_zstd(rt: *Runtime, call: *const NativeCall, name: []const u8, options: Value) Thrown!Value {
    const run = try node_shared.state_get(rt, node_shared.state_of(call), name);
    return function.call(rt, run, undefined_value, &.{ argument(call, 0), options }) catch {
        _ = promise.take_exception(rt);
        return throw_with_code(rt, .@"error", "ERR_ZSTD", "Decompression failed: InvalidZstdData");
    };
}

//
// Bun.zstdCompressSync: the data as a zstd frame, at a level from 1 to 22, 3 by default.
//
pub fn zstd_compress_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const options = try compression_options(rt, call, "ZstdCompressionOptions");
    var level: f64 = 3;
    const given = try node_shared.property(rt, options, "level");
    if (given != undefined_value) {
        level = @trunc(try conversions.to_number(rt, given));
    }
    if (!(level >= 1 and level <= 22)) {
        const message = "Compression level must be between 1 and 22";
        return throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
    }
    // 100 is ZSTD_c_compressionLevel, the parameter node:zlib passes on to zstd.
    const parameters = object.create_plain_object(rt);
    define.define_value(rt, parameters, "100", value_module.from_number(level), attribute.default_data);
    const passed = object.create_plain_object(rt);
    define.define_value(rt, passed, "params", parameters, attribute.default_data);
    const run = try node_shared.state_get(rt, node_shared.state_of(call), "zstdCompressSync");
    return function.call(rt, run, undefined_value, &.{ argument(call, 0), passed });
}

//
// Bun.zstdDecompressSync: the data of zstd frames.
//
pub fn zstd_decompress_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try compression_options(rt, call, "ZstdCompressionOptions");
    return call_zstd(rt, call, "zstdDecompressSync", undefined_value);
}

//
// Returns a promise of what `body` gives, rejected with what it throws once the arguments are
// of the right kind: a wrong argument throws at once, as Bun's job functions do.
//
pub fn settled_promise(rt: *Runtime, call: *const NativeCall, comptime body: define.NativeBody) Thrown!Value {
    const made = promise.create_intrinsic_promise(rt);
    const result = body(rt, call) catch {
        promise.reject_promise(rt, made, promise.take_exception(rt));
        return made;
    };
    promise.resolve_promise(rt, made, result);
    return made;
}

//
// Bun.zstdCompress: a promise of the data as a zstd frame.
//
pub fn zstd_compress_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try compression_options(rt, call, "ZstdCompressionOptions");
    return settled_promise(rt, call, zstd_compress_sync_body);
}

//
// Bun.zstdDecompress: a promise of the data of zstd frames.
//
pub fn zstd_decompress_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try compression_options(rt, call, "ZstdCompressionOptions");
    return settled_promise(rt, call, zstd_decompress_sync_body);
}

test {
    _ = @import("bun-program.test.zig");
}

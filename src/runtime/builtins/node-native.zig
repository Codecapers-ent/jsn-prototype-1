//
// Built-in area: node-native. The native functions jsn's built-in Node.js modules call, such as
// the current directory for path.resolve. They sit on one object that only a built-in module
// can reach, as `import.meta.jsn`: module-records.zig adds it to the import.meta object of every
// module whose path starts with `node:`, and a program's own modules never have one. Each
// built-in module is JavaScript in src/node, so these functions are only what JavaScript cannot
// do itself. docs/node-modules.md explains how the built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const module_namespace = @import("../module-namespace.zig");
const module_records = @import("../module-records.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const inspect = @import("../inspect.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Makes the object of native functions a built-in module reads as `import.meta.jsn`: a null
// prototype, its functions, and `platform`, the operating system as node's process.platform
// names it.
//
pub fn create_native_object(rt: *Runtime) Value {
    const native = object.create_object(rt, value_module.null_value);
    _ = define.define_method(rt, native, "cwd", cwd, 0);
    _ = define.define_method(rt, native, "moduleCount", module_count, 0);
    _ = define.define_method(rt, native, "moduleIndexOf", module_index_of, 1);
    _ = define.define_method(rt, native, "moduleIndexOfPath", module_index_of_path, 1);
    _ = define.define_method(rt, native, "modulePath", module_path, 1);
    _ = define.define_method(rt, native, "evaluateModule", evaluate_module, 1);
    _ = define.define_method(rt, native, "requireFacade", require_facade, 1);
    _ = define.define_method(rt, native, "inspect", inspect_value, 1);
    const platform_text = string.string_from_latin1(rt, platform_name(rt.platform.os));
    object.add_property(
        rt,
        native,
        define.key_of(rt, "platform"),
        platform_text,
        value_module.undefined_value,
        property_table.attribute.default_data,
    );
    assert(value_module.is_object(native));
    return native;
}

//
// Returns node's name for an operating system, as process.platform gives it.
//
pub fn platform_name(os: platform_module.Os) []const u8 {
    return switch (os) {
        .linux => "linux",
        .macos => "darwin",
        .windows => "win32",
    };
}

//
// cwd(): the absolute path of the current directory, as process.cwd gives it. When the system
// cannot give it, such as when the directory was removed, it throws node's error for that.
//
pub fn cwd(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [4096]u8 = undefined;
    const path = platform_module.current_directory(&rt.platform, &buffer) orelse {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "ENOENT: no such file or directory, uv_cwd");
        return errors.throw_built(rt, .@"error", &message);
    };
    assert(path.len > 0);
    return string.string_from_wtf8(rt, path);
}

//
// moduleCount(): how many modules the program has, which the CommonJS loader numbers from 0, the
// entry module, on.
//
pub fn module_count(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const count = module_records.table_of(rt).records.len;
    return value_module.from_number(@floatFromInt(count));
}

//
// moduleIndexOf(meta): the index of the module whose import.meta object is `meta`, or -1, so the
// CommonJS loader knows which module the source the compiler wrote around a CommonJS module is.
//
pub fn module_index_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const meta = define.argument(call, 0);
    for (module_records.table_of(rt).records, 0..) |record, index| {
        if (record.import_meta == meta) {
            return value_module.from_number(@floatFromInt(index));
        }
    }
    return value_module.from_number(-1);
}

//
// moduleIndexOfPath(path): the index of the module compiled from the file at `path`, a module
// path as modulePath gives it, or -1 when no module of the program has that path. The CommonJS
// loader resolves a `require` whose specifier is not a string literal with it.
//
pub fn module_index_of_path(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const path_value = define.argument(call, 0);
    if (!value_module.is_string(path_value)) {
        return value_module.from_number(-1);
    }
    const gpa = runtime_state.system_allocator(rt);
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(gpa);
    string.append_utf8(rt, &path, gpa, path_value, false) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    const table = module_records.table_of(rt);
    for (0..table.records.len) |index| {
        const info = module_records.info_of(rt, index);
        if (std.mem.eql(u8, program_info.path_of(info), path.items)) {
            return value_module.from_number(@floatFromInt(index));
        }
    }
    return value_module.from_number(-1);
}

//
// modulePath(index): the path of module `index`: an absolute path when the compiler knew the
// folder it compiled in, `node:<name>` for a built-in module.
//
pub fn module_path(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const index = try __module_index_argument(rt, call);
    return string.string_from_wtf8(rt, program_info.path_of(module_records.info_of(rt, index)));
}

//
// inspect(value): `value` as node's util.inspect gives it with its default options, the text
// console.log writes for it, for a built-in module's messages.
//
pub fn inspect_value(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = if (call.arguments.len > 0) call.arguments[0] else value_module.undefined_value;
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    try inspect.inspect(rt, &text, value);
    return string.string_from_wtf8(rt, text.items);
}

//
// evaluateModule(index): evaluates module `index` and its imports now, if they have not been,
// and returns its namespace object, as `require` of an ES module does. A module whose evaluation
// threw throws the same value. A module that is being evaluated, as in a cycle of requires,
// gives its namespace as it is. A module that waits on a top-level await cannot be required, so
// it throws node's ERR_REQUIRE_ASYNC_MODULE.
//
pub fn evaluate_module(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const index = try __module_index_argument(rt, call);
    const record = module_records.record_of(rt, index);
    if (record.status == .evaluating) {
        return module_records.namespace_of(rt, index);
    }
    const evaluated = module_records.evaluate(rt, index);
    const state = promise.promise_of(evaluated);
    switch (state.state) {
        object_layout.promise_state.fulfilled => return module_records.namespace_of(rt, index),
        object_layout.promise_state.rejected => {
            state.is_handled = 1;
            promise.untrack_rejection(rt, evaluated);
            return runtime_state.throw_value(rt, state.result);
        },
        else => {
            if (record.status == .evaluating) {
                return module_records.namespace_of(rt, index);
            }
            var message: errors.MessageText = .empty;
            errors.append_text(rt, &message, require_async_message);
            return errors.throw_built(rt, .@"error", &message);
        },
    }
}

//
// requireFacade(index): what `require` gives for module `index`, an evaluated ES module: its
// namespace, with "__esModule" added when it has a default export, as node gives.
//
pub fn require_facade(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const index = try __module_index_argument(rt, call);
    return module_namespace.create_require_facade(rt, index);
}

//
// The message of node's ERR_REQUIRE_ASYNC_MODULE.
//
pub const require_async_message = "require() cannot be used on an ESM graph with top-level " ++
    "await. Use import() instead. To see where the top-level await comes from, use " ++
    "--experimental-print-required-tla.";

//
// Returns the first argument of `call` as a module index, or throws a TypeError when it is not
// the index of a module of the program.
//
pub fn __module_index_argument(rt: *Runtime, call: *const NativeCall) Thrown!u64 {
    const index_value = define.argument(call, 0);
    if (!value_module.is_number(index_value)) {
        return errors.throw_type_error(rt, "The module index must be a number");
    }
    const number = value_module.to_number_unchecked(index_value);
    const count = module_records.table_of(rt).records.len;
    if (!(number >= 0) or number >= @as(f64, @floatFromInt(count)) or @floor(number) != number) {
        return errors.throw_type_error(rt, "The module index is out of range");
    }
    return @intFromFloat(number);
}

test {
    _ = @import("node-native.test.zig");
}

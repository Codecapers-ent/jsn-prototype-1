//
// V8's stack trace API, as node gives it: when Error.prepareStackTrace is a function, the first
// read of an error's `stack` calls it with the error and an array of CallSite objects, one for
// each frame of compiled JavaScript code that was running when the error was made or
// Error.captureStackTrace was called, and the stack is what it returns. The frames come from a
// walk of the chain of frame pointers, which every compiled function and the runtime keep, and
// the program's tables of functions and call positions that the linker writes
// (docs/call-sites.md).
//
// The code here is reached only through slots named prepareStackTrace (define.member), so an
// executable holds it, and the linker writes the tables, only when the program names
// prepareStackTrace or names properties by keys worked out as it runs.
//

const std = @import("std");
const array = @import("../array.zig");
const collection_table = @import("../collection-table.zig");
const collections = @import("collections.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const module_records = @import("../module-records.zig");
const coroutine = @import("../coroutine.zig");
const node_v8 = @import("node-v8.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const program_info = @import("../program-info.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const FunctionInfo = function_info.FunctionInfo;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The most frames a stack can have, whatever Error.stackTraceLimit says, so a walk of a broken
// chain of frame pointers ends.
//
pub const frame_max: u64 = 10_000;

//
// The most bytes one frame can take, so a walk stops at a frame pointer that is not one.
//
pub const frame_size_max: u64 = 64 * 1024 * 1024;

//
// Where each piece of a CallSite's data sits in the array the runtime keeps for it.
//
pub const field = struct {
    pub const receiver: usize = 0;
    pub const function: usize = 1;
    pub const file_name: usize = 2;
    pub const line: usize = 3;
    pub const column: usize = 4;
    pub const function_name: usize = 5;
    pub const flags: usize = 6;
    pub const count: usize = 7;
};

//
// The bits of a CallSite's flags.
//
pub const flag = struct {
    //
    // The frame's function is strict mode code, so getThis and getFunction give undefined.
    //
    pub const strict: u32 = 1 << 0;

    //
    // The frame was called with new.
    //
    pub const constructor: u32 = 1 << 1;
};

//
// One compiled frame found on the stack.
//
pub const Frame = struct {
    //
    // The frame's function's FunctionInfo record.
    //
    info: *const FunctionInfo,

    //
    // The function object the frame runs.
    //
    callee: Value,

    //
    // The `this` the frame was called with.
    //
    this: Value,

    //
    // The new.target the frame was called with.
    //
    new_target: Value,

    //
    // The place in the source of the call the frame is making, or line 0 when unknown.
    //
    line: u32,

    //
    // The column of that place.
    //
    column: u32,
};

//
// The capture: gives the object `call.this` the call sites of the frames running now, as V8
// keeps a structured stack trace on an error, skipping the frames above the topmost call of
// `call.arguments[0]` when it is a function, as Error.captureStackTrace(target, fn) does.
//
pub fn capture_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = call.this;
    assert(value_module.is_object(target));
    const skip_to = argument(call, 0);
    const limit = stack_trace_limit(rt);
    const sites = array.create_array(rt, 0);
    var skipping = object.is_callable(skip_to);
    var count: u64 = 0;
    var frame_pointer: u64 = @frameAddress();
    const top = stack_top(rt, frame_pointer);
    var walked: u64 = 0;
    while (count < limit and walked < frame_max) : (walked += 1) {
        const next = next_frame_pointer(frame_pointer, top) orelse break;
        const return_address = @as(*const u64, @ptrFromInt(frame_pointer + 8)).*;
        frame_pointer = next;
        const frame = frame_at(rt, return_address, next) orelse continue;
        if (skipping) {
            if (frame.callee == skip_to) {
                skipping = false;
            }
            continue;
        }
        array.append(rt, sites, try create_call_site(rt, &frame));
        count += 1;
    }
    if (skipping) {
        // V8 gives no frames when the function to skip to is not on the stack.
        _ = array.truncate(rt, sites, 0);
    }
    const table = sites_table(rt);
    collection_table.put(rt, table, target, sites);
    return undefined_value;
}

//
// The formatting: what an error's `stack` is on its first read when Error.prepareStackTrace is a
// function, as node's maybeOverridePrepareStackTrace gives it: globalThis.Error.prepareStackTrace,
// or else the intrinsic Error's, called with the error and its call sites. Returns the empty value
// when neither is a function, for the default text.
//
pub fn format_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const error_value = call.this;
    const global = runtime_state.intrinsic(rt, .global_object);
    const global_error = try object.get_property(rt, global, define.key_of(rt, "Error"));
    var constructor = global_error;
    var prepare = undefined_value;
    if (value_module.is_object(global_error)) {
        prepare = try object.get_property(rt, global_error, define.key_of(rt, "prepareStackTrace"));
    }
    if (!object.is_callable(prepare)) {
        constructor = runtime_state.intrinsic(rt, .error_constructor);
        prepare = try object.get_property(rt, constructor, define.key_of(rt, "prepareStackTrace"));
        if (!object.is_callable(prepare)) {
            return value_module.empty_value;
        }
    }
    const table = sites_table(rt);
    const sites = collection_table.get(rt, collection_table.table_of(table), error_value) orelse array.create_array(rt, 0);
    return function.call(rt, prepare, constructor, &.{ error_value, sites });
}

//
// Reads Error.stackTraceLimit as a count of frames, as V8 does when it captures a stack.
//
pub fn stack_trace_limit(rt: *Runtime) u64 {
    const constructor = runtime_state.intrinsic(rt, .error_constructor);
    if (!value_module.is_object(constructor)) {
        return 10;
    }
    var descriptor: object.PropertyDescriptor = .{};
    if (!object.ordinary_get_own_property(rt, constructor, define.key_of(rt, "stackTraceLimit"), &descriptor)) {
        return 0;
    }
    if (!object.is_data_descriptor(&descriptor) or !value_module.is_number(descriptor.value)) {
        return 0;
    }
    const limit = value_module.to_number_unchecked(descriptor.value);
    if (!(limit >= 1)) {
        return 0;
    }
    if (limit >= @as(f64, @floatFromInt(frame_max))) {
        return frame_max;
    }
    return @intFromFloat(limit);
}

//
// Returns the highest address of the stack the walk starts on: the running coroutine's stack, or
// the main stack.
//
pub fn stack_top(rt: *const Runtime, frame_pointer: u64) u64 {
    if (rt.current_coroutine != 0) {
        return coroutine.stack_top_of(rt.current_coroutine);
    }
    assert(frame_pointer < rt.stack_base);
    return rt.stack_base;
}

//
// Returns the frame pointer the frame at `frame_pointer` saved, its caller's, or null at the end
// of the chain: a zero, or a word that cannot be a frame pointer above this one on the stack.
//
pub fn next_frame_pointer(frame_pointer: u64, top: u64) ?u64 {
    if (frame_pointer == 0 or frame_pointer % 8 != 0 or frame_pointer + 16 > top) {
        return null;
    }
    const next = @as(*const u64, @ptrFromInt(frame_pointer)).*;
    if (next <= frame_pointer or next - frame_pointer > frame_size_max or next + 16 > top) {
        return null;
    }
    return next;
}

//
// Returns the compiled frame whose code `return_address` returns into and whose frame pointer is
// `frame_pointer`, or null when the address is not in compiled code.
//
pub fn frame_at(rt: *const Runtime, return_address: u64, frame_pointer: u64) ?Frame {
    const program = rt.program orelse return null;
    const base = @intFromPtr(program);
    const entry = find_function(program, return_address) orelse return null;
    const frame_size: u64 = std.mem.readInt(u32, entry[12..16], .little);
    const info: *const FunctionInfo = @ptrFromInt(base +% std.mem.readInt(u64, entry[16..24], .little));
    if (frame_size == 0 or frame_size > frame_pointer) {
        return null;
    }
    const slots: [*]const u64 = @ptrFromInt(frame_pointer - frame_size);
    var frame: Frame = .{
        .info = info,
        .callee = slots[1],
        .this = slots[2],
        .new_target = slots[5],
        .line = 0,
        .column = 0,
    };
    const start = base +% std.mem.readInt(u64, entry[0..8], .little);
    if (find_position(program, start, return_address)) |position| {
        frame.line = std.mem.readInt(u32, position[8..12], .little);
        frame.column = std.mem.readInt(u32, position[12..16], .little);
    }
    return frame;
}

//
// Returns the entry of the table of functions whose code holds the byte before `return_address`,
// or null.
//
pub fn find_function(program: *const program_info.ProgramInfo, return_address: u64) ?*const [24]u8 {
    const count = program.call_site_function_count;
    if (count == 0) {
        return null;
    }
    const base = @intFromPtr(program);
    const table: [*]const [24]u8 = @ptrFromInt(base +% program.call_site_functions_offset);
    var low: u64 = 0;
    var high: u64 = count;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const start = base +% std.mem.readInt(u64, table[middle][0..8], .little);
        if (start < return_address) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low == 0) {
        return null;
    }
    const entry = &table[low - 1];
    const start = base +% std.mem.readInt(u64, entry[0..8], .little);
    const size: u64 = std.mem.readInt(u32, entry[8..12], .little);
    if (return_address - start > size) {
        return null;
    }
    return entry;
}

//
// Returns the last call position before `return_address` in the function whose code starts at
// `start`, or null.
//
pub fn find_position(program: *const program_info.ProgramInfo, start: u64, return_address: u64) ?*const [16]u8 {
    const count = program.call_site_position_count;
    if (count == 0) {
        return null;
    }
    const base = @intFromPtr(program);
    const table: [*]const [16]u8 = @ptrFromInt(base +% program.call_site_positions_offset);
    var low: u64 = 0;
    var high: u64 = count;
    while (low < high) {
        const middle = low + (high - low) / 2;
        const address = base +% std.mem.readInt(u64, table[middle][0..8], .little);
        if (address < return_address) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low == 0) {
        return null;
    }
    const entry = &table[low - 1];
    const address = base +% std.mem.readInt(u64, entry[0..8], .little);
    if (address < start) {
        return null;
    }
    return entry;
}

//
// Returns the runtime's table from an object to its call sites, a WeakMap no program can reach,
// making it the first time.
//
pub fn sites_table(rt: *Runtime) Value {
    if (rt.error_call_sites == undefined_value) {
        rt.error_call_sites = collections.create_table(rt, .weak_map, null_value);
    }
    return rt.error_call_sites;
}

//
// Returns the runtime's table from a CallSite to the array of its data, making it the first time.
//
pub fn data_table(rt: *Runtime) Value {
    if (rt.call_site_data == undefined_value) {
        rt.call_site_data = collections.create_table(rt, .weak_map, null_value);
    }
    return rt.call_site_data;
}

//
// Makes the CallSite of `frame`.
//
pub fn create_call_site(rt: *Runtime, frame: *const Frame) Thrown!Value {
    const info = frame.info;
    var flags: u32 = 0;
    if (info.flags & function_info.flag_strict != 0) {
        flags |= flag.strict;
    }
    if (frame.new_target != undefined_value and value_module.is_object(frame.new_target)) {
        flags |= flag.constructor;
    }
    var receiver = frame.this;
    if (flags & flag.strict == 0 and (receiver == undefined_value or receiver == null_value) and
        !function_info.is_arrow_kind(function_info.kind_of(info)))
    {
        // A sloppy function called without a receiver runs with the global object as `this`.
        receiver = runtime_state.intrinsic(rt, .global_object);
    }
    var function_name = null_value;
    const name = function_info.name_of(info);
    if (name.len > 0) {
        function_name = string.string_from_wtf8(rt, name);
    }
    var line = null_value;
    var column = null_value;
    if (frame.line > 0) {
        line = value_module.from_number(@floatFromInt(frame.line));
        column = value_module.from_number(@floatFromInt(frame.column));
    }
    const values = [field.count]Value{
        receiver,
        frame.callee,
        file_name_of(rt, info),
        line,
        column,
        function_name,
        value_module.from_number(@floatFromInt(flags)),
    };
    const data = array.create_array_from(rt, &values);
    const site = object.create_object(rt, call_site_prototype(rt));
    collection_table.put(rt, data_table(rt), site, data);
    return site;
}

//
// Returns the name V8 gives a frame's script: the absolute path of a CommonJS module, the file
// URL of an ES module, or null for a module compiled without a path.
//
pub fn file_name_of(rt: *Runtime, info: *const FunctionInfo) Value {
    const program = rt.program orelse return null_value;
    const modules = program_info.modules_of(program);
    if (info.module_index >= modules.len) {
        return null_value;
    }
    const module = &modules[info.module_index];
    const path = program_info.path_of(module);
    if (path.len == 0) {
        return null_value;
    }
    if (module.flags & program_info.module_flag_commonjs != 0) {
        return module_records.file_name_value(rt, path);
    }
    const gpa = runtime_state.system_allocator(rt);
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(gpa);
    module_records.append_module_url(rt, &url, module);
    return string.string_from_wtf8(rt, url.items);
}

//
// Returns CallSite.prototype, making it with its methods the first time.
//
pub fn call_site_prototype(rt: *Runtime) Value {
    if (rt.call_site_prototype != undefined_value) {
        return rt.call_site_prototype;
    }
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    rt.call_site_prototype = prototype;
    define.method(rt, prototype, "getThis", get_this, 0, @src());
    define.method(rt, prototype, "getTypeName", get_type_name, 0, @src());
    define.method(rt, prototype, "getFunction", get_function, 0, @src());
    define.method(rt, prototype, "getFunctionName", get_function_name, 0, @src());
    define.method(rt, prototype, "getMethodName", get_method_name, 0, @src());
    define.method(rt, prototype, "getFileName", get_file_name, 0, @src());
    define.method(rt, prototype, "getLineNumber", get_line_number, 0, @src());
    define.method(rt, prototype, "getColumnNumber", get_column_number, 0, @src());
    define.method(rt, prototype, "getEvalOrigin", get_eval_origin, 0, @src());
    define.method(rt, prototype, "getScriptNameOrSourceURL", get_file_name, 0, @src());
    define.method(rt, prototype, "isToplevel", is_toplevel, 0, @src());
    define.method(rt, prototype, "isEval", is_false, 0, @src());
    define.method(rt, prototype, "isNative", is_false, 0, @src());
    define.method(rt, prototype, "isConstructor", is_constructor, 0, @src());
    define.method(rt, prototype, "isAsync", is_false, 0, @src());
    define.method(rt, prototype, "isPromiseAll", is_false, 0, @src());
    define.method(rt, prototype, "getPromiseIndex", get_null, 0, @src());
    define.method(rt, prototype, "toString", to_string, 0, @src());
    return prototype;
}

//
// Returns the data of the CallSite `this`, or throws V8's TypeError for a receiver that is not
// one.
//
pub fn data_of(rt: *Runtime, this: Value, method: []const u8) Thrown![]Value {
    if (value_module.is_object(this) and rt.call_site_data != undefined_value) {
        if (collection_table.get(rt, collection_table.table_of(rt.call_site_data), this)) |data| {
            const values = array.dense_elements_of(data);
            assert(values.len == field.count);
            return values;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "CallSite method ");
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " expects CallSite as receiver");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns the flags of a CallSite's data.
//
pub fn flags_of(data: []const Value) u32 {
    return @intFromFloat(value_module.to_number_unchecked(data[field.flags]));
}

//
// CallSite.prototype.getThis(): the frame's receiver, or undefined for strict mode code.
//
pub fn get_this(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getThis");
    if (flags_of(data) & flag.strict != 0) {
        return undefined_value;
    }
    return data[field.receiver];
}

//
// CallSite.prototype.getFunction(): the frame's function, or undefined for strict mode code.
//
pub fn get_function(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getFunction");
    if (flags_of(data) & flag.strict != 0) {
        return undefined_value;
    }
    return data[field.function];
}

//
// CallSite.prototype.getTypeName(): the name of the constructor of the frame's receiver, null
// for a receiver that is null or undefined, or "Proxy".
//
pub fn get_type_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getTypeName");
    if (!is_method_call(rt, data)) {
        return null_value;
    }
    return type_name_of(rt, data[field.receiver]);
}

//
// Returns whether a CallSite's frame is a method call, V8's IsMethodCall: neither top level nor a
// constructor. Only a method call has a type name and a method name.
//
pub fn is_method_call(rt: *Runtime, data: []const Value) bool {
    return !receiver_is_toplevel(rt, data[field.receiver]) and flags_of(data) & flag.constructor == 0;
}

//
// Returns the type name of a receiver, as getTypeName gives it.
//
pub fn type_name_of(rt: *Runtime, receiver: Value) Thrown!Value {
    if (receiver == undefined_value or receiver == null_value) {
        return null_value;
    }
    if (object_layout.is_class(receiver, .proxy)) {
        return string.string_from_latin1(rt, "Proxy");
    }
    return node_v8.constructor_name(rt, try conversions.to_object(rt, receiver));
}

//
// CallSite.prototype.getFunctionName(): the frame's function's name, or null.
//
pub fn get_function_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getFunctionName");
    return data[field.function_name];
}

//
// CallSite.prototype.getMethodName(): the name of the property of the receiver or its prototypes
// that holds the frame's function, as V8 finds it: the function's own name, without a "get " or
// "set " prefix, when that property holds it, and otherwise the one key that does, or null.
//
pub fn get_method_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getMethodName");
    if (!is_method_call(rt, data)) {
        return null_value;
    }
    const receiver = data[field.receiver];
    if (receiver == undefined_value or receiver == null_value) {
        return null_value;
    }
    const target = try conversions.to_object(rt, receiver);
    const callee = data[field.function];
    var name = data[field.function_name];
    if (value_module.is_string(name) and string.length_of(name) > 0) {
        if (string.length_of(name) > 4 and (string_starts_with(rt, name, "get ") or string_starts_with(rt, name, "set "))) {
            name = string.substring(rt, name, 4, string.length_of(name));
        }
        if (try holds_method(rt, target, name, callee, true)) {
            return name;
        }
    }
    var found = null_value;
    var current = target;
    var depth: u32 = 0;
    while (value_module.is_object(current) and depth < 10_000) : (depth += 1) {
        if (object_layout.is_class(current, .proxy)) {
            break;
        }
        const keys = try object.own_property_keys(rt, current);
        for (object.keys_of(keys)) |key| {
            if (!value_module.is_string(key)) {
                continue;
            }
            if (try holds_method(rt, current, key, callee, false)) {
                if (found != null_value) {
                    return null_value;
                }
                found = key;
            }
        }
        current = object_layout.object_of(current).prototype;
    }
    return found;
}

//
// Returns whether the property `key` of `target`, its own or, with `chain`, found on its
// prototypes, holds `callee` as its value, getter or setter, read without running code.
//
pub fn holds_method(rt: *Runtime, target: Value, key: Value, callee: Value, chain: bool) Thrown!bool {
    var current = target;
    var depth: u32 = 0;
    while (value_module.is_object(current) and depth < 10_000) : (depth += 1) {
        if (object_layout.is_class(current, .proxy)) {
            return false;
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (object.ordinary_get_own_property(rt, current, key, &descriptor)) {
            if (object.is_data_descriptor(&descriptor)) {
                return descriptor.value == callee;
            }
            return descriptor.getter == callee or descriptor.setter == callee;
        }
        if (!chain) {
            return false;
        }
        current = object_layout.object_of(current).prototype;
    }
    return false;
}

//
// Returns whether the string `value` starts with the ASCII `prefix`.
//
pub fn string_starts_with(rt: *Runtime, value: Value, prefix: []const u8) bool {
    assert(prefix.len > 0);
    if (string.length_of(value) < prefix.len) {
        return false;
    }
    const head = string.substring(rt, value, 0, @intCast(prefix.len));
    return string.equals(rt, head, string.string_from_latin1(rt, prefix));
}

//
// CallSite.prototype.getFileName(): the frame's script's name, or null.
//
pub fn get_file_name(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getFileName");
    return data[field.file_name];
}

//
// CallSite.prototype.getLineNumber(): the line of the frame's call, from 1, or null.
//
pub fn get_line_number(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getLineNumber");
    return data[field.line];
}

//
// CallSite.prototype.getColumnNumber(): the column of the frame's call, from 1, or null.
//
pub fn get_column_number(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "getColumnNumber");
    return data[field.column];
}

//
// CallSite.prototype.getEvalOrigin(): undefined, as no compiled frame runs eval code.
//
pub fn get_eval_origin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try data_of(rt, call.this, "getEvalOrigin");
    return undefined_value;
}

//
// CallSite.prototype.isToplevel(): whether the frame's receiver is the global object, null or
// undefined.
//
pub fn is_toplevel(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "isToplevel");
    return value_module.from_boolean(receiver_is_toplevel(rt, data[field.receiver]));
}

//
// Returns whether a receiver makes a frame top level.
//
pub fn receiver_is_toplevel(rt: *Runtime, receiver: Value) bool {
    return receiver == undefined_value or receiver == null_value or
        receiver == runtime_state.intrinsic(rt, .global_object);
}

//
// CallSite.prototype.isConstructor(): whether the frame was called with new.
//
pub fn is_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "isConstructor");
    return value_module.from_boolean(flags_of(data) & flag.constructor != 0);
}

//
// CallSite.prototype.isEval(), isNative(), isAsync() and isPromiseAll(): false for every compiled
// frame.
//
pub fn is_false(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try data_of(rt, call.this, "isEval");
    return value_module.from_boolean(false);
}

//
// CallSite.prototype.getPromiseIndex(): null, as no frame is a Promise.all element.
//
pub fn get_null(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try data_of(rt, call.this, "getPromiseIndex");
    return null_value;
}

//
// CallSite.prototype.toString(): the frame as a line of V8's stack text without its "    at ",
// as V8's SerializeJSStackFrame writes it.
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = try data_of(rt, call.this, "toString");
    const flags = flags_of(data);
    const function_name = data[field.function_name];
    const has_name = value_module.is_string(function_name) and string.length_of(function_name) > 0;
    var text = string.string_from_latin1(rt, "");
    if (is_method_call(rt, data)) {
        const type_name = try type_name_of(rt, data[field.receiver]);
        const has_type = value_module.is_string(type_name) and string.length_of(type_name) > 0;
        const method_name = try get_method_name(rt, call);
        const has_method = value_module.is_string(method_name) and string.length_of(method_name) > 0;
        if (has_name) {
            if (has_type and !try starts_with_value(rt, function_name, type_name)) {
                text = try string.concat(rt, type_name, string.string_from_latin1(rt, "."));
            }
            text = try string.concat(rt, text, function_name);
            if (has_method and !string.equals(rt, function_name, method_name) and
                !try ends_with_method(rt, function_name, method_name))
            {
                text = try string.concat(rt, text, string.string_from_latin1(rt, " [as "));
                text = try string.concat(rt, text, method_name);
                text = try string.concat(rt, text, string.string_from_latin1(rt, "]"));
            }
        } else {
            if (has_type) {
                text = try string.concat(rt, type_name, string.string_from_latin1(rt, "."));
            }
            if (has_method) {
                text = try string.concat(rt, text, method_name);
            } else {
                text = try string.concat(rt, text, string.string_from_latin1(rt, "<anonymous>"));
            }
        }
    } else if (flags & flag.constructor != 0) {
        text = string.string_from_latin1(rt, "new ");
        if (has_name) {
            text = try string.concat(rt, text, function_name);
        } else {
            text = try string.concat(rt, text, string.string_from_latin1(rt, "<anonymous>"));
        }
    } else if (has_name) {
        text = function_name;
    } else {
        return location_text(rt, data);
    }
    text = try string.concat(rt, text, string.string_from_latin1(rt, " ("));
    text = try string.concat(rt, text, try location_text(rt, data));
    return string.concat(rt, text, string.string_from_latin1(rt, ")"));
}

//
// Returns whether `text` starts with `type_name` and a dot.
//
pub fn starts_with_value(rt: *Runtime, text: Value, type_name: Value) Thrown!bool {
    const prefix = try string.concat(rt, type_name, string.string_from_latin1(rt, "."));
    const length = string.length_of(prefix);
    if (string.length_of(text) < length) {
        return false;
    }
    return string.equals(rt, string.substring(rt, text, 0, length), prefix);
}

//
// Returns whether `text` ends with a dot and `method_name`.
//
pub fn ends_with_method(rt: *Runtime, text: Value, method_name: Value) Thrown!bool {
    const suffix = try string.concat(rt, string.string_from_latin1(rt, "."), method_name);
    const length = string.length_of(suffix);
    const total = string.length_of(text);
    if (total < length) {
        return false;
    }
    return string.equals(rt, string.substring(rt, text, total - length, total), suffix);
}

//
// Returns a frame's location as V8 writes it: the script's name, or "<anonymous>", then the line
// and the column when known.
//
pub fn location_text(rt: *Runtime, data: []const Value) Thrown!Value {
    var text = data[field.file_name];
    if (!value_module.is_string(text)) {
        text = string.string_from_latin1(rt, "<anonymous>");
    }
    if (data[field.line] != null_value) {
        text = try string.concat(rt, text, string.string_from_latin1(rt, ":"));
        text = try string.concat(rt, text, try conversions.to_string(rt, data[field.line]));
        text = try string.concat(rt, text, string.string_from_latin1(rt, ":"));
        text = try string.concat(rt, text, try conversions.to_string(rt, data[field.column]));
    }
    return text;
}

test {
    _ = @import("call-sites.test.zig");
}

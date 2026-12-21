//
// Shorthands the translations of undici's dispatcher files share: property reads and
// writes by name and by one of lib/core/symbols.js's symbols, calls, the frame of an async
// function and its await, and making a class that extends another. The fetch module keeps
// its state, which holds the symbols by their undici names.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_fetch_body = @import("node-fetch-body.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
pub const NativeBody = define.NativeBody;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
pub const closure = node_fetch_body.closure;
pub const context_of = node_fetch_body.context_of;
pub const held = node_fetch_body.held;
pub const argument = define.argument;
pub const undefined_value = value_module.undefined_value;
pub const null_value = value_module.null_value;
pub const true_value = value_module.true_value;
pub const false_value = value_module.false_value;

pub fn get(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    if (value_module.is_object(target)) return node_shared.property(rt, target, name);
    return node_shared.property(rt, try conversions.to_object(rt, target), name);
}

pub fn put(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    return node_shared.set_property(rt, target, name, value);
}

pub fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

pub fn is_text(rt: *Runtime, value: Value, bytes: []const u8) bool {
    return value_module.is_string(value) and string.equals_latin1(rt, value, bytes);
}

pub fn nullish(value: Value) bool {
    return value == null_value or value == undefined_value;
}

pub fn truthy(value: Value) bool {
    return conversions.to_boolean(value);
}

pub fn boolean(value: bool) Value {
    return if (value) true_value else false_value;
}

pub fn number(value: f64) Value {
    return value_module.from_number(value);
}

pub fn num(value: Value) f64 {
    return if (value_module.is_number(value)) value_module.to_number_unchecked(value) else std.math.nan(f64);
}

pub fn plain(rt: *Runtime) Value {
    return object.create_plain_object(rt);
}

pub fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    return node_shared.call_method(rt, if (value_module.is_object(target)) target else try conversions.to_object(rt, target), name, arguments);
}

pub fn invoke(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) Thrown!Value {
    return function.call(rt, callee, this, arguments);
}

pub fn optional(rt: *Runtime, value: Value, name: []const u8) Thrown!Value {
    if (nullish(value)) return undefined_value;
    return get(rt, value, name);
}

pub fn is_function(rt: *Runtime, value: Value) bool {
    return node_shared.is_function_value(rt, value);
}

pub fn global(rt: *Runtime, name: []const u8) Thrown!Value {
    return node_shared.read_global(rt, name);
}

pub fn construct(rt: *Runtime, class: Value, arguments: []const Value) Thrown!Value {
    return function.construct(rt, class, arguments, class);
}

pub fn construct_global(rt: *Runtime, name: []const u8, arguments: []const Value) Thrown!Value {
    const class = try global(rt, name);
    return function.construct(rt, class, arguments, class);
}

pub fn array(rt: *Runtime) Value {
    return node_shared.make_array(rt);
}

pub fn push(rt: *Runtime, list: Value, value: Value) Thrown!void {
    _ = try node_shared.array_push(rt, list, value);
}

pub fn length_of(rt: *Runtime, list: Value) Thrown!u64 {
    return node_shared.array_length(rt, list);
}

pub fn at(rt: *Runtime, list: Value, index: u64) Thrown!Value {
    return node_shared.array_at(rt, list, index);
}

//
// text[index]: the one code unit at index as a string, or undefined past the end.
//
pub fn at_string(rt: *Runtime, value: Value, index: usize) Thrown!Value {
    const units = string.units_of(rt, value);
    if (index >= string.units_length(units)) return undefined_value;
    return call(rt, value, "charAt", &.{number(@floatFromInt(index))});
}

//
// The symbol of lib/core/symbols.js, or a file's own Symbol, by the name the state keeps
// it under.
//
pub fn symbol(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    return node_shared.state_get(rt, try node_shared.state_get(rt, state, "symbols"), name);
}

pub fn sget(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    const key = try symbol(rt, state, name);
    return object.get_property(rt, if (value_module.is_object(target)) target else try conversions.to_object(rt, target), key);
}

pub fn sput(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    const key = try symbol(rt, state, name);
    try object.set_property(rt, target, key, value);
}

pub fn scall(rt: *Runtime, state: Value, target: Value, name: []const u8, arguments: []const Value) Thrown!Value {
    const callee = try sget(rt, state, target, name);
    return function.call(rt, callee, target, arguments);
}

//
// Makes the symbols, Symbol(description) each, and keeps them in the state by name.
//
pub fn make_symbols(rt: *Runtime, state: Value, names: []const [2][]const u8) Thrown!void {
    var table = node_shared.state_get(rt, state, "symbols") catch blk: {
        _ = promise.take_exception(rt);
        break :blk undefined_value;
    };
    if (!value_module.is_object(table)) {
        table = node_shared.make_state(rt);
        node_shared.state_set(rt, state, "symbols", table);
    }
    const symbol_class = try global(rt, "Symbol");
    for (names) |pair| {
        const made = try function.call(rt, symbol_class, undefined_value, &.{text(rt, pair[1])});
        node_shared.state_set(rt, table, pair[0], made);
    }
}

pub fn make_registered_symbol(rt: *Runtime, state: Value, name: []const u8, key: []const u8) Thrown!void {
    const table = try node_shared.state_get(rt, state, "symbols");
    node_shared.state_set(rt, table, name, symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, key)));
}

//
// queueMicrotask(callback).
//
pub fn queue_microtask(rt: *Runtime, callback: Value) Thrown!void {
    _ = try function.call(rt, try global(rt, "queueMicrotask"), undefined_value, &.{callback});
}

//
// await: PerformPromiseThen(PromiseResolve(%Promise%, value), fulfilled, rejected).
//
pub fn await_value(rt: *Runtime, state: Value, value: Value, comptime fulfilled: NativeBody, comptime rejected: NativeBody, frame: Value) Thrown!void {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const awaited = try promise.promise_resolve(rt, constructor, value);
    promise.perform_then(rt, awaited, closure(rt, fulfilled, "", 1, state, frame), closure(rt, rejected, "", 1, state, frame), null, undefined_value);
}

pub fn resolved(rt: *Runtime, value: Value) Thrown!Value {
    return promise.promise_resolve(rt, runtime_state.intrinsic(rt, .promise_constructor), value);
}

//
// Promise.all(list).
//
pub fn promise_all(rt: *Runtime, list: Value) Thrown!Value {
    return call(rt, try global(rt, "Promise"), "all", &.{list});
}

//
// A class `name` that extends `parent`, whose constructor body is `body`, with the state in
// its first slot. Returns the class; its prototype is class.prototype.
//
pub fn make_class(rt: *Runtime, state: Value, comptime body: NativeBody, name: []const u8, length: u32, parent: Value) Thrown!Value {
    const prototype = object.create_object(rt, try get(rt, parent, "prototype"));
    return node_shared.create_class(rt, body, name, length, prototype, parent, state);
}

pub fn method(rt: *Runtime, state: Value, class: Value, name: []const u8, comptime body: NativeBody, length: u32) Thrown!void {
    _ = node_shared.define_method_on(rt, try get(rt, class, "prototype"), name, body, length, state, false);
}

pub fn getter(rt: *Runtime, state: Value, class: Value, name: []const u8, comptime body: NativeBody) Thrown!void {
    node_shared.define_accessor_on(rt, try get(rt, class, "prototype"), name, body, null, state, false);
}

//
// A method or getter keyed by one of the state's symbols.
//
pub fn symbol_method(rt: *Runtime, state: Value, class: Value, name: []const u8, comptime body: NativeBody, length: u32) Thrown!void {
    const key = try symbol(rt, state, name);
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, try get(rt, class, "prototype"), key, made, @import("../property-table.zig").attribute.writable | @import("../property-table.zig").attribute.configurable);
}

pub fn symbol_getter(rt: *Runtime, state: Value, class: Value, name: []const u8, comptime body: NativeBody) Thrown!void {
    const key = try symbol(rt, state, name);
    const made = define.create_function(rt, body, define.symbol_function_name(rt, key, "get "), 0);
    define.slots_of(made)[0] = state;
    object.define_accessor_with_attributes(rt, try get(rt, class, "prototype"), key, made, undefined_value, @import("../property-table.zig").attribute.configurable);
}

//
// super(...arguments) in a derived class constructor: constructs the parent with
// new.target.
//
pub fn super_construct(rt: *Runtime, parent: Value, arguments: []const Value, new_target: Value) Thrown!Value {
    return function.construct(rt, parent, arguments, new_target);
}

//
// `{ ...a, ...b }`: Object.assign({}, a, b), skipping null and undefined.
//
pub fn spread(rt: *Runtime, parts: []const Value) Thrown!Value {
    const made = plain(rt);
    const object_constructor = try global(rt, "Object");
    for (parts) |part| {
        if (nullish(part)) continue;
        _ = try call(rt, object_constructor, "assign", &.{ made, part });
    }
    return made;
}

pub fn take_exception(rt: *Runtime) Value {
    return promise.take_exception(rt);
}

pub fn throw_value(rt: *Runtime, value: Value) Thrown {
    return runtime_state.throw_value(rt, value);
}

pub fn concat(rt: *Runtime, parts: []const Value) Thrown!Value {
    var joined = text(rt, "");
    for (parts) |part| {
        joined = try string.concat(rt, joined, try conversions.to_string(rt, part));
    }
    return joined;
}

//
// The frame of an async function: an object that holds its promise and the values it
// keeps across awaits.
//
pub fn make_frame(rt: *Runtime) Thrown!Value {
    const frame = plain(rt);
    try put(rt, frame, "promise", promise.create_intrinsic_promise(rt));
    return frame;
}

//
// return value from an async function.
//
pub fn async_return(rt: *Runtime, frame: Value, value: Value) Thrown!void {
    promise.resolve_promise(rt, try get(rt, frame, "promise"), value);
}

//
// An exception leaving an async function: rejects its promise with what was thrown.
//
pub fn async_throw(rt: *Runtime, frame: Value) Thrown!void {
    const thrown = promise.take_exception(rt);
    promise.reject_promise(rt, try get(rt, frame, "promise"), thrown);
}

//
// a < b and a <= b, the relational comparisons, false where either is NaN.
//
pub fn less(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    return (try operators.less_than(rt, left, right, true)) orelse false;
}

pub fn less_or_equal(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    const greater = (try operators.less_than(rt, right, left, false)) orelse return false;
    return !greater;
}

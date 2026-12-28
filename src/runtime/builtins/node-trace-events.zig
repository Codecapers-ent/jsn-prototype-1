//
// Implements node:trace_events in Zig, following lib/trace_events.js from Node v26.15.0:
// createTracing, its Tracing objects with enable, disable, enabled, categories and their
// inspect method, and getEnabledCategories, which gives the sorted categories that enabled
// Tracing objects hold, or undefined when none is enabled. jsn has no trace agent, so an
// enabled category records no trace events and writes no trace file. node-modules.zig
// evaluates the module by calling evaluate_trace_events here. docs/node-modules.md explains
// how native modules work and where this one departs from node.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_perf_hooks = @import("node-perf-hooks.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// How many Tracing objects may be enabled at once before enable warns of a leak, as node's
// kMaxTracingCount.
//
pub const max_tracing_count: u64 = 10;

//
// Fills node:trace_events' exports, createTracing and getEnabledCategories, with the same
// values in the default export object. The dependencies are node:internal/errors and
// node:internal/globals/process, in that order.
//
pub fn evaluate_trace_events(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{ "validateObject", "validateStringArray", "ERR_TRACE_EVENTS_CATEGORY_REQUIRED", "inspect" };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const process = try node_modules.dependency_export(rt, index, 1, "default");
    node_shared.state_set(rt, state, "process", process);
    node_shared.state_set(rt, state, "tracings", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "counts", try node_shared.make_map(rt));
    node_shared.state_set(rt, state, "enabledCount", value_module.from_number(0));
    const tracing_class = try create_tracing_class(rt, state);
    node_shared.state_set(rt, state, "Tracing", tracing_class);
    const create = node_shared.make_plain_function(rt, create_tracing, "createTracing", 1, state);
    const enabled = define.create_function(rt, get_enabled_categories, define.key_of(rt, "getEnabledCategories"), 0);
    define.slots_of(enabled)[0] = state;
    const exports = object.create_plain_object(rt);
    node_shared.define_data(rt, exports, "createTracing", create, attribute.default_data);
    node_shared.define_data(rt, exports, "getEnabledCategories", enabled, attribute.default_data);
    try node_modules.set_export(rt, index, "default", exports);
    try node_modules.set_export(rt, index, "createTracing", create);
    try node_modules.set_export(rt, index, "getEnabledCategories", enabled);
}

//
// Makes the Tracing class: its prototype with enable and disable, the enabled and categories
// getters, none of them enumerable, as a class defines them, and the
// Symbol(nodejs.util.inspect.custom) method.
//
pub fn create_tracing_class(rt: *Runtime, state: Value) Thrown!Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_tracing, "Tracing", 1, prototype, 0, state);
    node_shared.define_kept_method(rt, prototype, "enable", enable_method, 0, state, false, @src());
    node_shared.define_kept_method(rt, prototype, "disable", disable_method, 0, state, false, @src());
    node_shared.define_accessor_on(rt, prototype, "enabled", enabled_getter, null, state, false);
    node_shared.define_accessor_on(rt, prototype, "categories", categories_getter, null, state, false);
    try node_perf_hooks.define_inspect_method(rt, prototype, state, inspect_tracing);
    return constructor;
}

//
// Makes a Tracing for `categories`: its private state holds the categories as given, the
// distinct strings among them, which its enable turns on, and whether it is enabled.
//
pub fn construct_tracing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Tracing");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Tracing");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const categories = argument(call, 0);
    const distinct = node_shared.make_array(rt);
    if (object.is_array(categories)) {
        const length = try node_shared.array_length(rt, categories);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const category = try node_shared.array_at(rt, categories, index);
            if (!value_module.is_string(category) or try holds_string(rt, distinct, category)) {
                continue;
            }
            _ = try node_shared.array_push(rt, distinct, category);
        }
    }
    const held = object.create_object(rt, null_value);
    node_shared.state_set(rt, held, "categories", categories);
    node_shared.state_set(rt, held, "handle", distinct);
    node_shared.state_set(rt, held, "enabled", value_module.false_value);
    const tracings = try node_shared.state_get(rt, state, "tracings");
    _ = try node_shared.call_weak_map(rt, tracings, "set", &.{ made, held });
    return made;
}

//
// Returns whether `list` holds a string equal to `wanted`.
//
pub fn holds_string(rt: *Runtime, list: Value, wanted: Value) Thrown!bool {
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (string.equals(rt, try node_shared.array_at(rt, list, index), wanted)) {
            return true;
        }
    }
    return false;
}

//
// Returns the private state of the Tracing `this` is, or throws the TypeError reading the
// private field `field` of another object throws.
//
pub fn tracing_state_of(rt: *Runtime, state: Value, this: Value, field: []const u8) Thrown!Value {
    if (value_module.is_object(this)) {
        const tracings = try node_shared.state_get(rt, state, "tracings");
        const held = try node_shared.call_weak_map(rt, tracings, "get", &.{this});
        if (held != undefined_value) {
            return held;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot read private member ");
    errors.append_text(rt, &message, field);
    errors.append_text(rt, &message, " from an object whose class did not declare it");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Adds `step` to how many enabled Tracing objects hold each of `categories`, dropping a
// category whose count reaches zero.
//
pub fn count_categories(rt: *Runtime, state: Value, categories: Value, step: f64) Thrown!void {
    const counts = try node_shared.state_get(rt, state, "counts");
    const length = try node_shared.array_length(rt, categories);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const category = try node_shared.array_at(rt, categories, index);
        const held = try node_shared.call_map(rt, counts, "get", &.{category});
        var count: f64 = 0;
        if (held != undefined_value) {
            count = value_module.to_number_unchecked(held);
        }
        count += step;
        if (count <= 0) {
            _ = try node_shared.call_map(rt, counts, "delete", &.{category});
        } else {
            _ = try node_shared.call_map(rt, counts, "set", &.{ category, value_module.from_number(count) });
        }
    }
}

//
// Adds `step` to the count of enabled Tracing objects and returns the new count.
//
pub fn step_enabled_count(rt: *Runtime, state: Value, step: f64) Thrown!f64 {
    const held = try node_shared.state_get(rt, state, "enabledCount");
    const count = value_module.to_number_unchecked(held) + step;
    node_shared.state_set(rt, state, "enabledCount", value_module.from_number(count));
    return count;
}

//
// tracing.enable(): turns the Tracing's categories on, once, and warns through
// process.emitWarning when more than ten Tracing objects are enabled, as node's does.
//
pub fn enable_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try tracing_state_of(rt, state, call.this, "#enabled");
    if (try node_shared.state_get(rt, held, "enabled") == value_module.true_value) {
        return undefined_value;
    }
    node_shared.state_set(rt, held, "enabled", value_module.true_value);
    try count_categories(rt, state, try node_shared.state_get(rt, held, "handle"), 1);
    const count = try step_enabled_count(rt, state, 1);
    if (count > @as(f64, @floatFromInt(max_tracing_count))) {
        const process = try node_shared.state_get(rt, state, "process");
        const message = node_shared.text_value(
            rt,
            "Possible trace_events memory leak detected. There are more than 10 enabled Tracing objects.",
        );
        _ = try node_shared.call_method(rt, process, "emitWarning", &.{message});
    }
    return undefined_value;
}

//
// tracing.disable(): turns the Tracing's categories off, once.
//
pub fn disable_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try tracing_state_of(rt, state, call.this, "#enabled");
    if (try node_shared.state_get(rt, held, "enabled") != value_module.true_value) {
        return undefined_value;
    }
    node_shared.state_set(rt, held, "enabled", value_module.false_value);
    try count_categories(rt, state, try node_shared.state_get(rt, held, "handle"), -1);
    _ = try step_enabled_count(rt, state, -1);
    return undefined_value;
}

//
// tracing.enabled: whether the Tracing is enabled.
//
pub fn enabled_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try tracing_state_of(rt, node_shared.state_of(call), call.this, "#enabled");
    return node_shared.state_get(rt, held, "enabled");
}

//
// tracing.categories: the categories joined with commas, as Array.prototype.join gives them.
//
pub fn categories_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = try tracing_state_of(rt, node_shared.state_of(call), call.this, "#categories");
    const categories = try node_shared.state_get(rt, held, "categories");
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const join = try node_shared.property(rt, array_prototype, "join");
    return function.call(rt, join, categories, &.{node_shared.text_value(rt, ",")});
}

//
// The Tracing inspect method: the Tracing itself for a depth below zero, and otherwise
// "Tracing " and the inspected { enabled, categories }, as node's gives.
//
pub fn inspect_tracing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const depth = argument(call, 0);
    if (value_module.is_number(depth) and value_module.to_number_unchecked(depth) < 0) {
        return call.this;
    }
    const state = node_shared.state_of(call);
    const shown = object.create_plain_object(rt);
    node_shared.define_data(rt, shown, "enabled", try node_shared.property(rt, call.this, "enabled"), attribute.default_data);
    node_shared.define_data(rt, shown, "categories", try node_shared.property(rt, call.this, "categories"), attribute.default_data);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const inspected = try function.call(rt, inspect, undefined_value, &.{shown});
    return string.concat(rt, node_shared.text_value(rt, "Tracing "), try conversions.to_string(rt, inspected));
}

//
// createTracing(options): checks the options and their categories, then makes a Tracing.
//
pub fn create_tracing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    const validate_object = try node_shared.state_get(rt, state, "validateObject");
    _ = try function.call(rt, validate_object, undefined_value, &.{ options, node_shared.text_value(rt, "options") });
    const categories = try node_shared.property(rt, options, "categories");
    const validate_array = try node_shared.state_get(rt, state, "validateStringArray");
    _ = try function.call(rt, validate_array, undefined_value, &.{ categories, node_shared.text_value(rt, "options.categories") });
    const length = try node_shared.property(rt, categories, "length");
    if (try conversions.to_number(rt, length) <= 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_TRACE_EVENTS_CATEGORY_REQUIRED");
        return node_shared.throw_node_error(rt, constructor, &.{});
    }
    const tracing_class = try node_shared.state_get(rt, state, "Tracing");
    return function.construct(rt, tracing_class, &.{categories}, tracing_class);
}

//
// getEnabledCategories(): the categories the enabled Tracing objects hold, each once, sorted
// and joined with commas, or undefined when none is enabled.
//
pub fn get_enabled_categories(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const counts = try node_shared.state_get(rt, state, "counts");
    const size = try node_shared.property(rt, counts, "size");
    if (value_module.to_number_unchecked(size) == 0) {
        return undefined_value;
    }
    const array_constructor = try node_shared.read_global(rt, "Array");
    const keys = try node_shared.call_map(rt, counts, "keys", &.{});
    const list = try node_shared.call_method(rt, array_constructor, "from", &.{keys});
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 1;
    while (index < length) : (index += 1) {
        const moving = try node_shared.array_at(rt, list, index);
        var place = index;
        while (place > 0) : (place -= 1) {
            const before = try node_shared.array_at(rt, list, place - 1);
            if (string.compare(rt, before, moving) != .gt) {
                break;
            }
            try node_shared.array_set(rt, list, place, before);
        }
        try node_shared.array_set(rt, list, place, moving);
    }
    var joined = try node_shared.array_at(rt, list, 0);
    index = 1;
    while (index < length) : (index += 1) {
        joined = try string.concat(rt, joined, node_shared.text_value(rt, ","));
        joined = try string.concat(rt, joined, try node_shared.array_at(rt, list, index));
    }
    return joined;
}

test {
    _ = @import("node-trace-events.test.zig");
}

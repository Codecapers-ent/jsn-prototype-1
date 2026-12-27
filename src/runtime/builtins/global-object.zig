//
// The global object's own value properties: globalThis, node's global, NaN, Infinity and
// undefined, and
// define_global, which built-in areas use to put their names on it.
//

const std = @import("std");
const define = @import("define.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Puts globalThis, global, NaN, Infinity and undefined on the global object. Node gives
// `global`, the global object again, as an enumerable property.
//
pub fn install(rt: *Runtime) void {
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    define_global(rt, "globalThis", global);
    define.named_value(rt, global, "global", global, property_table.attribute.default_data);
    define.named_value(rt, global, "NaN", value_module.from_number(std.math.nan(f64)), 0);
    define.named_value(rt, global, "Infinity", value_module.from_number(std.math.inf(f64)), 0);
    define.named_value(rt, global, "undefined", value_module.undefined_value, 0);
    for (constructor_globals) |entry| {
        // Only the constructors of the areas the executable holds are there.
        const constructor = runtime_state.intrinsic_if_present(rt, entry.intrinsic);
        if (value_module.is_object(constructor)) {
            define_global(rt, entry.name, constructor);
        }
    }
}

//
// A global name and the intrinsic constructor it holds.
//
pub const ConstructorGlobal = struct {
    name: []const u8,
    intrinsic: runtime_state.Intrinsic,
};

//
// The constructors the built-in areas make, each put on the global object under its name, which
// is a label: defining a global does not read it, so it keeps no area.
//
pub const constructor_globals = [_]ConstructorGlobal{
    .{ .name = runtime_state.label("Object"), .intrinsic = .object_constructor },
    .{ .name = runtime_state.label("Function"), .intrinsic = .function_constructor },
    .{ .name = runtime_state.label("Array"), .intrinsic = .array_constructor },
    .{ .name = runtime_state.label("Error"), .intrinsic = .error_constructor },
    .{ .name = runtime_state.label("TypeError"), .intrinsic = .type_error_constructor },
    .{ .name = runtime_state.label("RangeError"), .intrinsic = .range_error_constructor },
    .{ .name = runtime_state.label("ReferenceError"), .intrinsic = .reference_error_constructor },
    .{ .name = runtime_state.label("SyntaxError"), .intrinsic = .syntax_error_constructor },
    .{ .name = runtime_state.label("EvalError"), .intrinsic = .eval_error_constructor },
    .{ .name = runtime_state.label("URIError"), .intrinsic = .uri_error_constructor },
    .{ .name = runtime_state.label("AggregateError"), .intrinsic = .aggregate_error_constructor },
    .{ .name = runtime_state.label("SuppressedError"), .intrinsic = .suppressed_error_constructor },
    .{ .name = runtime_state.label("Promise"), .intrinsic = .promise_constructor },
    .{ .name = runtime_state.label("Symbol"), .intrinsic = .symbol_constructor },
    .{ .name = runtime_state.label("String"), .intrinsic = .string_constructor },
    .{ .name = runtime_state.label("Number"), .intrinsic = .number_constructor },
    .{ .name = runtime_state.label("Boolean"), .intrinsic = .boolean_constructor },
    .{ .name = runtime_state.label("BigInt"), .intrinsic = .bigint_constructor },
    .{ .name = runtime_state.label("RegExp"), .intrinsic = .regexp_constructor },
};

//
// Defines a global name as writable, configurable and not enumerable, as built-in globals are.
//
pub fn define_global(rt: *Runtime, name: []const u8, value: Value) void {
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    define.define_value(rt, runtime_state.intrinsic(rt, .global_object), name, value, attributes);
}

test {
    _ = @import("global-object.test.zig");
}

//
// The Symbol constructor, Symbol.for and Symbol.keyFor over the runtime's registry, the
// well-known symbols as Symbol's constants, and Symbol.prototype: toString, valueOf, the
// description getter, [Symbol.toPrimitive] and [Symbol.toStringTag].
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The property names of the well-known symbols on the Symbol constructor, in WellKnownSymbol
// order.
//
pub const well_known_names = [_][]const u8{
    "asyncIterator",
    "hasInstance",
    "isConcatSpreadable",
    "iterator",
    "match",
    "matchAll",
    "replace",
    "search",
    "species",
    "split",
    "toPrimitive",
    "toStringTag",
    "unscopables",
    "dispose",
    "asyncDispose",
};

comptime {
    assert(well_known_names.len == runtime_state.well_known_symbol_count);
}

//
// Installs Symbol and Symbol.prototype.
//
pub fn install(rt: *Runtime) void {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    define.set_intrinsic(rt, .symbol_prototype, prototype);
    const constructor = define.create_constructor(rt, symbol_constructor, "Symbol", 0, prototype, 0);
    define.set_intrinsic(rt, .symbol_constructor, constructor);
    define.method(rt, constructor, "for", symbol_for, 1, @src());
    define.method(rt, constructor, "keyFor", key_for, 1, @src());
    // Unrolled, so each name is defined from text kept apart from the runtime's strings.
    inline for (well_known_names, 0..) |name, position| {
        const which: runtime_state.WellKnownSymbol = @enumFromInt(position);
        define.member_value(rt, constructor, name, runtime_state.well_known_symbol_value(rt, which), 0, @src());
    }
    define.method(rt, prototype, "toString", to_string, 0, @src());
    define.method(rt, prototype, "valueOf", value_of, 0, @src());
    const description_key = define.key_of(rt, "description");
    define.define_getter(rt, prototype, description_key, description_getter, null);
    define.symbol_method(rt, prototype, .to_primitive, value_of, 1, attribute.configurable, @src());
    define.define_string_tag(rt, prototype, "Symbol");
}

//
// Symbol(description): a new symbol; `new Symbol` throws.
//
pub fn symbol_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target != undefined_value) {
        return errors.throw_type_error(rt, "Symbol is not a constructor");
    }
    const description = argument(call, 0);
    if (description == undefined_value) {
        return symbol.create_symbol(rt, undefined_value);
    }
    return symbol.create_symbol(rt, try conversions.to_string(rt, description));
}

//
// Symbol.for(key): the registry's symbol for the key string, made on first use.
//
pub fn symbol_for(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return registered_symbol(rt, try conversions.to_string(rt, argument(call, 0)));
}

//
// The registry's symbol for a key string, as Symbol.for(key) gives it, made on first use. The
// runtime uses it for symbols node shares by key, such as util.inspect.custom's.
//
pub fn registered_symbol(rt: *Runtime, key: Value) Value {
    assert(value_module.is_string(key));
    const registry = rt.symbol_registry.items;
    var position: usize = 0;
    while (position < registry.len) : (position += 2) {
        if (string.equals(rt, registry[position], key)) {
            return registry[position + 1];
        }
    }
    const made = symbol.create_symbol(rt, key);
    const gpa = runtime_state.system_allocator(rt);
    rt.symbol_registry.appendSlice(gpa, &.{ key, made }) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return made;
}

//
// Symbol.keyFor(sym): the registry key of a registered symbol, else undefined.
//
pub fn key_for(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = argument(call, 0);
    if (!value_module.is_symbol(target)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_value(rt, &message, target);
        errors.append_text(rt, &message, " is not a symbol");
        return errors.throw_built(rt, .type_error, &message);
    }
    const registry = rt.symbol_registry.items;
    var position: usize = 0;
    while (position < registry.len) : (position += 2) {
        if (registry[position + 1] == target) {
            return registry[position];
        }
    }
    return undefined_value;
}

//
// thisSymbolValue: the symbol `this` is or wraps, else a TypeError naming the method.
//
pub fn this_symbol(rt: *Runtime, this: Value, method: []const u8) Thrown!Value {
    if (value_module.is_symbol(this)) {
        return this;
    }
    if (value_module.is_object(this) and object_layout.class_of(this) == .symbol_wrapper) {
        return object_layout.layout_of(object_layout.WrapperObject, this).primitive;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, method);
    errors.append_text(rt, &message, " requires that 'this' be a Symbol");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Symbol.prototype.toString(): "Symbol(description)".
//
pub fn to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try this_symbol(rt, call.this, "Symbol.prototype.toString");
    return symbol_descriptive_string(rt, target);
}

//
// SymbolDescriptiveString: "Symbol(" + description + ")".
//
pub fn symbol_descriptive_string(rt: *Runtime, target: Value) Thrown!Value {
    var description = symbol.description_of(target);
    if (description == undefined_value) {
        description = runtime_state.name_value(rt, .empty);
    }
    const opened = try string.concat(rt, string.string_from_latin1(rt, "Symbol("), description);
    return string.concat(rt, opened, string.string_from_latin1(rt, ")"));
}

//
// Symbol.prototype.valueOf() and [Symbol.toPrimitive](): the symbol.
//
pub fn value_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return this_symbol(rt, call.this, "Symbol.prototype.valueOf");
}

//
// get Symbol.prototype.description: the description, or undefined.
//
pub fn description_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const target = try this_symbol(rt, call.this, "Symbol.prototype.description");
    return symbol.description_of(target);
}

test {
    _ = @import("symbol.test.zig");
}

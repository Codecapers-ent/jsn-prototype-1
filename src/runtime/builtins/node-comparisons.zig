//
// Implements node:internal/util/comparisons in Zig: node's deep equality, which
// util.isDeepStrictEqual and node:assert's deep checks use, following
// lib/internal/util/comparisons.js from v26.15.0 as jsn's JavaScript copy of it stood,
// with buffer's byte compare, getOwnNonIndexProperties, isError and isURL in the small
// forms that copy held. Buffer and the parts of a KeyObject or a CryptoKey come from the
// runtime, where node:buffer and node:crypto leave them, so that a program without those
// modules doesn't hold them. The primordials and the util/types checks the JavaScript module
// destructured from its two imports are captured in the shared state when the module
// evaluates and called from there, and property reads, method calls and iteration go
// through the same lookups the JavaScript made, so getters, proxies and replaced
// prototype methods behave as they did. node-modules.zig evaluates the module by
// calling evaluate_comparisons here. docs/node-modules.md explains how built-in modules
// work.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const number_format = @import("../number-format.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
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
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// How strictly two values are compared, with node's numbers: loose equality for
// isDeepEqual, partial strict equality for isPartialStrictEqual, strict equality for
// isDeepStrictEqual, and strict equality without the prototype check when
// isDeepStrictEqual's skipPrototype argument is truthy.
//
pub const Mode = enum(u32) {
    loose = 0,
    partial = 1,
    strict = 2,
    strict_without_prototypes = 3,
};

//
// What obj_equiv iterates after the keys: no contents for an ordinary object, the
// elements of an array, the members of a set, or the entries of a map, with node's
// numbers.
//
pub const IterationType = enum(u32) {
    no_iterator = 0,
    is_array = 1,
    is_set = 2,
    is_map = 3,
};

//
// Which comparison the set and map element searches run on a pair: the full inner
// comparison in loose mode, where a member may be a primitive, or the object
// comparison in the other modes, where the members left to match are objects.
//
pub const Comparator = enum {
    inner_deep_equal,
    object_comparison_start,
};

//
// The filter bit getOwnNonIndexProperties takes for keeping only enumerable keys,
// with node's value, because the callers pass it in the combinations node passed.
//
pub const only_enumerable: u32 = 2;

//
// The filter bit getOwnNonIndexProperties takes for leaving symbol keys out, with
// node's value, because the callers pass it in the combinations node passed.
//
pub const skip_symbols: u32 = 16;

//
// One for-of loop in progress: the iterator record iteration.zig made for it, which
// stepping and closing act on. A loop that returns early closes it, as for-of does,
// and a loop that throws closes it without replacing the thrown value.
//
pub const ForOf = struct {
    //
    // The iterator record of the loop, holding the iterator and its next method.
    //
    record: Value,
};

//
// The outcome of a loop that may return from its enclosing function early, as the
// setEquiv and mapEquiv loops return a result or fall through with the array of
// unmatched members they collected.
//
pub const LoopOutcome = struct {
    //
    // The result the enclosing function returns when the loop decided it, or null
    // when the loop ran to its end and the enclosing function carries on.
    //
    early_result: ?bool,

    //
    // The array of unmatched members the loop collected, or undefined when it
    // collected none, as the JavaScript local held it.
    //
    collected: Value,
};

//
// The key and item of one map entry, as destructuring the entry gives them.
//
pub const Entry = struct {
    //
    // The entry's key, its property "0".
    //
    key: Value,

    //
    // The entry's item, its property "1".
    //
    item: Value,
};

//
// Fills node:internal/util/comparisons' exports: isDeepEqual, isDeepStrictEqual and
// isPartialStrictEqual, in that order. The dependencies are node:internal/primordials
// first and node:internal/util/types second, the order the JavaScript module imported
// them, and each dependency's default export is the object the JavaScript destructured.
//
pub fn evaluate_comparisons(rt: *Runtime, index: u64) Thrown!void {
    const primordials = try node_modules.dependency_export(rt, index, 0, "default");
    const types = try node_modules.dependency_export(rt, index, 1, "default");
    assert(value_module.is_object(primordials));
    assert(value_module.is_object(types));
    const state = try create_comparisons(rt, primordials, types);
    const names = [_][]const u8{
        "isDeepEqual",
        "isDeepStrictEqual",
        "isPartialStrictEqual",
    };
    for (names) |name| {
        const made = try node_shared.state_get(rt, state, name);
        assert(object.is_callable(made));
        assert(object.is_constructor(made));
        try node_modules.set_export(rt, index, name, made);
    }
}

//
// Makes the three comparison functions, sharing one state object holding the values
// the JavaScript module destructured from primordials and from util/types, the set of
// well-known constructors, the module's assert function, whether detectCycles still
// tries a comparison without cycle handling first, and the three functions
// themselves, and returns the state. The destructuring and the building of the
// well-known constructors set run in the JavaScript module's order.
//
pub fn create_comparisons(rt: *Runtime, primordials: Value, types: Value) Thrown!Value {
    assert(value_module.is_object(primordials));
    assert(value_module.is_object(types));
    const state = node_shared.make_state(rt);
    const primordial_names = [_][]const u8{
        "Array",
        "ArrayBuffer",
        "ArrayIsArray",
        "ArrayPrototypePush",
        "BigInt",
        "BigInt64Array",
        "BigIntPrototypeValueOf",
        "BigUint64Array",
        "Boolean",
        "BooleanPrototypeValueOf",
        "DataView",
        "Date",
        "DatePrototypeGetTime",
        "Error",
        "Float16Array",
        "Float32Array",
        "Float64Array",
        "Function",
        "FunctionPrototypeSymbolHasInstance",
        "Int16Array",
        "Int32Array",
        "Int8Array",
        "Map",
        "Number",
        "NumberPrototypeValueOf",
        "Object",
        "ObjectGetOwnPropertyDescriptor",
        "ObjectGetOwnPropertySymbols",
        "ObjectGetPrototypeOf",
        "ObjectIs",
        "ObjectKeys",
        "ObjectPrototypeHasOwnProperty",
        "ObjectPrototypePropertyIsEnumerable",
        "ObjectPrototypeToString",
        "Promise",
        "RegExp",
        "SafeSet",
        "Set",
        "String",
        "StringPrototypeValueOf",
        "Symbol",
        "SymbolPrototypeValueOf",
        "SymbolToStringTag",
        "TypedArrayPrototypeGetByteLength",
        "TypedArrayPrototypeGetSymbolToStringTag",
        "Uint16Array",
        "Uint32Array",
        "Uint8Array",
        "Uint8ClampedArray",
        "WeakMap",
        "WeakSet",
    };
    for (primordial_names) |name| {
        const held = try node_shared.property(rt, primordials, name);
        node_shared.state_set(rt, state, name, held);
    }
    const assert_function = node_shared.make_plain_function(rt, assert_body, "assert", 2, state);
    node_shared.state_set(rt, state, "assert", assert_function);
    try build_well_known_constructors(rt, state);
    const type_names = [_][]const u8{
        "isAnyArrayBuffer",
        "isArrayBufferView",
        "isBigIntObject",
        "isBooleanObject",
        "isBoxedPrimitive",
        "isCryptoKey",
        "isDate",
        "isFloat16Array",
        "isFloat32Array",
        "isFloat64Array",
        "isKeyObject",
        "isMap",
        "isNativeError",
        "isNumberObject",
        "isPromise",
        "isRegExp",
        "isSet",
        "isStringObject",
        "isSymbolObject",
        "isWeakMap",
        "isWeakSet",
    };
    for (type_names) |name| {
        const held = try node_shared.property(rt, types, name);
        assert(object.is_callable(held));
        node_shared.state_set(rt, state, name, held);
    }
    node_shared.state_set(rt, state, "detectCycles", value_module.true_value);
    const deep_equal = node_shared.make_plain_function(
        rt,
        is_deep_equal_body,
        "isDeepEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "isDeepEqual", deep_equal);
    const deep_strict = node_shared.make_plain_function(
        rt,
        is_deep_strict_equal_body,
        "isDeepStrictEqual",
        3,
        state,
    );
    node_shared.state_set(rt, state, "isDeepStrictEqual", deep_strict);
    const partial = node_shared.make_plain_function(
        rt,
        is_partial_strict_equal_body,
        "isPartialStrictEqual",
        2,
        state,
    );
    node_shared.state_set(rt, state, "isPartialStrictEqual", partial);
    assert(value_module.is_object(state));
    return state;
}

//
// Builds the set of well-known constructors in the state: a SafeSet holding the
// constructors the JavaScript module added, in its order, each add a method call on
// the set as the chained adds in the JavaScript were.
//
pub fn build_well_known_constructors(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const safe_set = try module_value(rt, state, "SafeSet");
    assert(object.is_constructor(safe_set));
    var constructors = try function.construct(rt, safe_set, &.{}, safe_set);
    const names = [_][]const u8{
        "Array",
        "ArrayBuffer",
        "BigInt",
        "BigInt64Array",
        "BigUint64Array",
        "Boolean",
        "DataView",
        "Date",
        "Error",
        "Float16Array",
        "Float32Array",
        "Float64Array",
        "Function",
        "Int16Array",
        "Int32Array",
        "Int8Array",
        "Map",
        "Number",
        "Object",
        "Promise",
        "RegExp",
        "Set",
        "String",
        "Symbol",
        "Uint16Array",
        "Uint32Array",
        "Uint8Array",
        "Uint8ClampedArray",
        "WeakMap",
        "WeakSet",
    };
    for (names) |name| {
        const constructor = try module_value(rt, state, name);
        constructors = try node_shared.call_method(rt, constructors, "add", &.{constructor});
    }
    assert(value_module.is_object(constructors));
    node_shared.state_set(rt, state, "wellKnownConstructors", constructors);
}

//
// Returns the value the shared state holds under `name`: a primordial, a util/types
// check, or one of the module's own values.
//
pub fn module_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Calls the function the shared state holds under `name`, a primordial or a
// util/types check, with undefined as `this` and `arguments`, as the JavaScript
// module called its destructured values, and returns what it returns.
//
pub fn call_module_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const callee = try module_value(rt, state, name);
    return function.call(rt, callee, undefined_value, arguments);
}

//
// Returns whether the util/types check `name` in the shared state gives a truthy
// result for `value`, as the JavaScript module's conditions read the checks.
//
pub fn call_check(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const result = try call_module_value(rt, state, name, &.{value});
    return conversions.to_boolean(result);
}

//
// Constructs with the constructor the shared state holds under `name`, a primordial
// such as Uint8Array or SafeSet, with `arguments`, as the JavaScript module's `new`
// expressions did, and returns the object made.
//
pub fn construct_module_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const constructor = try module_value(rt, state, name);
    const made = try function.construct(rt, constructor, arguments, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns property `key` of `target`, converting `key` to a property key first, as
// indexing in JavaScript does: a string, symbol or number key stays itself, and any
// other key converts through ToPrimitive and ToString.
//
pub fn get_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const property_key = try conversions.to_property_key(rt, key);
    assert(object.is_property_key(property_key));
    return conversions.get_value_property(rt, target, property_key);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn get_named(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    assert(target != value_module.exception_value);
    return node_shared.property(rt, target, name);
}

//
// Assigns `value` to property `key` of `target`, converting `key` to a property key
// first, as an assignment in JavaScript does in a module's strict mode.
//
pub fn set_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(value_module.is_object(target));
    const property_key = try conversions.to_property_key(rt, key);
    assert(object.is_property_key(property_key));
    try object.set_property(rt, target, property_key, value);
}

//
// Calls method `name` of `target` with `arguments`, reading the method from the
// target as a method call in JavaScript does, and returns what it returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Returns whether `first` and `second` are strictly equal, as === compares them.
//
pub fn strict_equal(rt: *Runtime, first: Value, second: Value) bool {
    assert(first != value_module.empty_value);
    assert(second != value_module.exception_value);
    const equal = operators.strictly_equal(rt, first, second);
    if (first == second) {
        assert(equal or value_module.is_number(first));
    }
    return equal;
}

//
// Returns whether `value` is truthy, as a condition in JavaScript reads it.
//
pub fn is_truthy(value: Value) bool {
    const truthy = conversions.to_boolean(value);
    if (value == value_module.true_value) {
        assert(truthy);
    }
    if (value == value_module.false_value) {
        assert(!truthy);
    }
    return truthy;
}

//
// Returns whether `value` has the type "object", null included and functions left
// out, as typeof value === 'object' decides it.
//
pub fn has_object_type(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value == null_value) {
        return true;
    }
    return node_shared.has_object_type(value);
}

//
// Returns the number value of `number`, for a count or an index the JavaScript held
// as a number.
//
pub fn number_value(number: f64) Value {
    const made = value_module.from_number(number);
    assert(value_module.is_number(made));
    return made;
}

//
// Returns `first` plus `second`, as the + operator adds them, string concatenation
// and BigInt addition included.
//
pub fn add_values(rt: *Runtime, first: Value, second: Value) Thrown!Value {
    const sum = try operators.add(rt, first, second);
    assert(sum != value_module.empty_value);
    assert(sum != value_module.exception_value);
    return sum;
}

//
// Returns `first` minus `second`, as the - operator subtracts them.
//
pub fn subtract_values(rt: *Runtime, first: Value, second: Value) Thrown!Value {
    const difference = try operators.numeric(rt, .subtract, first, second);
    assert(difference != value_module.empty_value);
    assert(difference != value_module.exception_value);
    return difference;
}

//
// Returns whether `first` is less than `second`, as the < operator compares them.
//
pub fn less_than_values(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const less = try operators.compare(rt, .less, first, second);
    if (value_module.is_number(first) and value_module.is_number(second)) {
        const first_number = value_module.to_number_unchecked(first);
        const second_number = value_module.to_number_unchecked(second);
        assert(less == (first_number < second_number));
    }
    return less;
}

//
// Returns whether `first` is greater than `second`, as the > operator compares them.
//
pub fn greater_than_values(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const greater = try operators.compare(rt, .greater, first, second);
    if (value_module.is_number(first) and value_module.is_number(second)) {
        const first_number = value_module.to_number_unchecked(first);
        const second_number = value_module.to_number_unchecked(second);
        assert(greater == (first_number > second_number));
    }
    return greater;
}

//
// Returns whether `first` is less than or equal to `second`, as the <= operator
// compares them.
//
pub fn less_equal_values(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const less_equal = try operators.compare(rt, .less_equal, first, second);
    if (value_module.is_number(first) and value_module.is_number(second)) {
        const first_number = value_module.to_number_unchecked(first);
        const second_number = value_module.to_number_unchecked(second);
        assert(less_equal == (first_number <= second_number));
    }
    return less_equal;
}

//
// Returns whether `first` is greater than or equal to `second`, as the >= operator
// compares them.
//
pub fn greater_equal_values(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    const greater_equal = try operators.compare(rt, .greater_equal, first, second);
    if (value_module.is_number(first) and value_module.is_number(second)) {
        const first_number = value_module.to_number_unchecked(first);
        const second_number = value_module.to_number_unchecked(second);
        assert(greater_equal == (first_number >= second_number));
    }
    return greater_equal;
}

//
// Starts a for-of loop over `iterable`, as the JavaScript loop read its
// Symbol.iterator method and called it, and returns the loop to step and close.
//
pub fn for_of_start(rt: *Runtime, iterable: Value) Thrown!ForOf {
    const record = try iteration.get_iterator(rt, iterable, false);
    assert(value_module.is_object(record));
    return ForOf{
        .record = record,
    };
}

//
// Returns the next value of the for-of loop `loop`, or null when the iterator is
// done, as one turn of the JavaScript loop stepped it.
//
pub fn for_of_next(rt: *Runtime, loop: *ForOf) Thrown!?Value {
    assert(value_module.is_object(loop.record));
    const stepped = try iteration.step(rt, loop.record);
    if (stepped == value_module.empty_value) {
        return null;
    }
    assert(stepped != value_module.exception_value);
    return stepped;
}

//
// Closes the for-of loop `loop` for a return from inside it, calling the iterator's
// return method as for-of does, and throws what closing throws. A loop whose
// iterator is done closes without a call.
//
pub fn for_of_close(rt: *Runtime, loop: *ForOf) Thrown!void {
    assert(value_module.is_object(loop.record));
    try iteration.close_iterator(rt, loop.record);
}

//
// Closes the for-of loop `loop` for a throw from inside it, calling the iterator's
// return method and keeping the thrown value pending, as for-of does.
//
pub fn for_of_close_on_throw(rt: *Runtime, loop: *ForOf) void {
    assert(value_module.is_object(loop.record));
    iteration.close_on_throw(rt, loop.record);
}

//
// Returns the key and item of the map entry `entry`, reading its properties "0" and
// "1" in that order, as destructuring the entry does, with the TypeError
// destructuring undefined or null throws.
//
pub fn destructure_entry(rt: *Runtime, entry: Value) Thrown!Entry {
    if (entry == undefined_value) {
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '0' of 'object undefined' as it is undefined.",
        );
    }
    if (entry == null_value) {
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '0' of 'object null' as it is null.",
        );
    }
    const key = try get_key(rt, entry, number_value(0));
    const item = try get_key(rt, entry, number_value(1));
    return Entry{
        .key = key,
        .item = item,
    };
}

//
// Returns the value of the iterator result of calling `iterator`'s next method, as
// iterator.next().value reads it in JavaScript.
//
pub fn iterator_next_value(rt: *Runtime, iterator: Value) Thrown!Value {
    const result = try call_method(rt, iterator, "next", &.{});
    const value = try get_named(rt, result, "value");
    assert(value != value_module.exception_value);
    return value;
}

//
// Runs isDeepEqual: whether the two arguments are loosely deep-equal, through
// detectCycles in loose mode, as the function declaration in the JavaScript module
// did, constructible as it was.
//
pub fn is_deep_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const equal = try detect_cycles(rt, state, argument(call, 0), argument(call, 1), .loose);
    return node_shared.finish_construct(made, value_module.from_boolean(equal));
}

//
// Runs isDeepStrictEqual: whether the two arguments are strictly deep-equal, without
// the prototype check when the third argument is truthy, through detectCycles, as the
// function declaration in the JavaScript module did, constructible as it was.
//
pub fn is_deep_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    var mode = Mode.strict;
    if (is_truthy(argument(call, 2))) {
        mode = .strict_without_prototypes;
    }
    const equal = try detect_cycles(rt, state, argument(call, 0), argument(call, 1), mode);
    return node_shared.finish_construct(made, value_module.from_boolean(equal));
}

//
// Runs isPartialStrictEqual: whether the first argument partially and strictly
// deep-equals the second, through detectCycles in partial mode, as the function
// declaration in the JavaScript module did, constructible as it was.
//
pub fn is_partial_strict_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    const equal = try detect_cycles(rt, state, argument(call, 0), argument(call, 1), .partial);
    return node_shared.finish_construct(made, value_module.from_boolean(equal));
}

//
// Compares `first` and `second` in `mode`, handling cycles only when they are
// detected: the first comparison that throws, a cycle overflowing the stack among
// them, switches the module to comparing with cycle memos for every later call and
// retries this comparison with memos, as the JavaScript detectCycles variable did
// when it was reassigned to innerDeepEqual.
//
pub fn detect_cycles(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    const detecting = try module_value(rt, state, "detectCycles");
    if (detecting != value_module.true_value) {
        return inner_deep_equal(rt, state, first, second, mode, undefined_value);
    }
    const equal = inner_deep_equal(rt, state, first, second, mode, null_value) catch {
        rt.pending_exception = undefined_value;
        rt.pending_is_return = 0;
        node_shared.state_set(rt, state, "detectCycles", value_module.false_value);
        return inner_deep_equal(rt, state, first, second, mode, undefined_value);
    };
    return equal;
}

//
// Runs the module's assert: throws an Error with the second argument as its message,
// or "Assertion failed" when the message is undefined or null, when the first
// argument is falsy, and returns undefined otherwise, as node's internal assert did.
// The Error constructor is the primordial the module captured.
//
pub fn assert_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    if (!is_truthy(argument(call, 0))) {
        var message = argument(call, 1);
        if (value_module.is_nullish(message)) {
            message = node_shared.text_value(rt, "Assertion failed");
        }
        const error_constructor = try module_value(rt, state, "Error");
        assert(object.is_constructor(error_constructor));
        const thrown = try function.construct(
            rt,
            error_constructor,
            &.{message},
            error_constructor,
        );
        assert(value_module.is_object(thrown));
        return runtime_state.throw_value(rt, thrown);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Compares the bytes of the two views `first` and `second` as node:buffer's compare
// does: a Uint8Array over each view's buffer at its offset and length, the first
// differing byte deciding, then the lengths, with Math.min read from the global
// object as the JavaScript read it. Returns -1, 0 or 1 as a number value.
//
pub fn compare_bytes(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_buffer = try get_named(rt, first, "buffer");
    const first_offset = try get_named(rt, first, "byteOffset");
    const first_length = try get_named(rt, first, "byteLength");
    const bytes_first = try construct_module_value(
        rt,
        state,
        "Uint8Array",
        &.{ first_buffer, first_offset, first_length },
    );
    const second_buffer = try get_named(rt, second, "buffer");
    const second_offset = try get_named(rt, second, "byteOffset");
    const second_length = try get_named(rt, second, "byteLength");
    const bytes_second = try construct_module_value(
        rt,
        state,
        "Uint8Array",
        &.{ second_buffer, second_offset, second_length },
    );
    const math = try node_shared.read_global(rt, "Math");
    const min = try get_named(rt, math, "min");
    const first_count = try get_named(rt, bytes_first, "length");
    const second_count = try get_named(rt, bytes_second, "length");
    const length = try function.call(rt, min, math, &.{ first_count, second_count });
    var index = number_value(0);
    while (try less_than_values(rt, index, length)) {
        const first_byte = try get_key(rt, bytes_first, index);
        const second_byte = try get_key(rt, bytes_second, index);
        if (!strict_equal(rt, first_byte, second_byte)) {
            const first_again = try get_key(rt, bytes_first, index);
            const second_again = try get_key(rt, bytes_second, index);
            if (try less_than_values(rt, first_again, second_again)) {
                return number_value(-1);
            }
            return number_value(1);
        }
        index = try add_values(rt, index, number_value(1));
    }
    const first_total = try get_named(rt, bytes_first, "length");
    const second_total = try get_named(rt, bytes_second, "length");
    if (strict_equal(rt, first_total, second_total)) {
        return number_value(0);
    }
    const first_again = try get_named(rt, bytes_first, "length");
    const second_again = try get_named(rt, bytes_second, "length");
    if (try less_than_values(rt, first_again, second_again)) {
        return number_value(-1);
    }
    return number_value(1);
}

//
// Returns whether `value` is a URL, as node's isURL decides it: a truthy href and
// protocol with auth and path undefined, through the primordial Boolean.
//
pub fn is_url(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    var result = undefined_value;
    if (value_module.is_nullish(value)) {
        result = undefined_value;
    } else {
        result = try get_named(rt, value, "href");
        if (is_truthy(result)) {
            result = try get_named(rt, value, "protocol");
            if (is_truthy(result)) {
                const auth = try get_named(rt, value, "auth");
                result = value_module.from_boolean(auth == undefined_value);
                if (is_truthy(result)) {
                    const path = try get_named(rt, value, "path");
                    result = value_module.from_boolean(path == undefined_value);
                }
            }
        }
    }
    const converted = try call_module_value(rt, state, "Boolean", &.{result});
    return is_truthy(converted);
}

//
// Returns an object's own keys that are not array indexes, as node's
// getOwnNonIndexProperties collects them: only the enumerable ones with
// only_enumerable in `filter` and without symbols with skip_symbols in `filter`,
// reading Reflect, Number, String and Object from where the JavaScript read them and
// pushing with the array's own push method as it did.
//
pub fn get_own_non_index_properties(
    rt: *Runtime,
    state: Value,
    target: Value,
    filter: u32,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(target));
    assert(filter & ~(only_enumerable | skip_symbols) == 0);
    const keys = node_shared.make_array(rt);
    const reflect = try node_shared.read_global(rt, "Reflect");
    const own_keys = try call_method(rt, reflect, "ownKeys", &.{target});
    var loop = try for_of_start(rt, own_keys);
    const result = get_own_non_index_loop(rt, state, target, filter, keys, &loop) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    assert(result == keys);
    return keys;
}

//
// Runs the loop of get_own_non_index_properties over the own keys, pushing the keys
// the filter keeps onto `keys` and returning `keys`, so the caller closes the loop's
// iterator as for-of does when the loop returns or throws.
//
pub fn get_own_non_index_loop(
    rt: *Runtime,
    state: Value,
    target: Value,
    filter: u32,
    keys: Value,
    loop: *ForOf,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(keys));
    while (try for_of_next(rt, loop)) |key| {
        if (value_module.is_string(key)) {
            const number_constructor = try node_shared.read_global(rt, "Number");
            const index = try function.call(rt, number_constructor, undefined_value, &.{key});
            const string_constructor = try node_shared.read_global(rt, "String");
            const index_text = try function.call(
                rt,
                string_constructor,
                undefined_value,
                &.{index},
            );
            if (strict_equal(rt, index_text, key)) {
                const number_again = try node_shared.read_global(rt, "Number");
                const is_integer = try call_method(rt, number_again, "isInteger", &.{index});
                if (is_truthy(is_integer)) {
                    if (try greater_equal_values(rt, index, number_value(0))) {
                        if (try less_than_values(rt, index, number_value(4294967295))) {
                            continue;
                        }
                    }
                }
            }
        } else {
            if (filter & skip_symbols != 0) {
                continue;
            }
        }
        if (filter & only_enumerable != 0) {
            const enumerable = try property_is_enumerable(rt, state, target, key);
            if (!is_truthy(enumerable)) {
                continue;
            }
        }
        _ = try call_method(rt, keys, "push", &.{key});
    }
    return keys;
}

//
// Returns Object.prototype.propertyIsEnumerable called on `target` with `key`, as the
// JavaScript reached it through the primordial Object at call time, through its call
// property as the JavaScript called it.
//
pub fn property_is_enumerable(
    rt: *Runtime,
    state: Value,
    target: Value,
    key: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(target));
    const object_constructor = try module_value(rt, state, "Object");
    const prototype = try get_named(rt, object_constructor, "prototype");
    const method = try get_named(rt, prototype, "propertyIsEnumerable");
    const call = try get_named(rt, method, "call");
    const result = try function.call(rt, call, method, &.{ target, key });
    assert(result != value_module.exception_value);
    return result;
}

//
// Returns whether `value` is an error, as node's isError decides it: a native error,
// or an instance of the primordial Error through Function.prototype's
// Symbol.hasInstance.
//
pub fn is_error_value(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    if (try call_check(rt, state, "isNativeError", value)) {
        return true;
    }
    const error_constructor = try module_value(rt, state, "Error");
    const result = try call_module_value(
        rt,
        state,
        "FunctionPrototypeSymbolHasInstance",
        &.{ error_constructor, value },
    );
    return is_truthy(result);
}

//
// Returns whether the two regular expressions have the same source, flags and
// lastIndex, reading each property of the first and then the second in that order,
// as node's areSimilarRegExps compares them.
//
pub fn are_similar_reg_exps(rt: *Runtime, first: Value, second: Value) Thrown!bool {
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const names = [_][]const u8{ "source", "flags", "lastIndex" };
    for (names) |name| {
        const first_value = try get_named(rt, first, name);
        const second_value = try get_named(rt, second, name);
        if (!strict_equal(rt, first_value, second_value)) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the bytes of `second` occur in order in the bytes of `first`, a
// subsequence of them, as node's isPartialUint8Array checks with the typed array
// byteLength getter the module captured.
//
pub fn is_partial_uint8_array(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_length = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetByteLength",
        &.{first},
    );
    const second_length = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetByteLength",
        &.{second},
    );
    if (try less_than_values(rt, first_length, second_length)) {
        return false;
    }
    var first_offset = number_value(0);
    var second_offset = number_value(0);
    while (try less_than_values(rt, second_offset, second_length)) {
        while (true) {
            const first_byte = try get_key(rt, first, first_offset);
            const second_byte = try get_key(rt, second, second_offset);
            if (strict_equal(rt, first_byte, second_byte)) {
                break;
            }
            first_offset = try add_values(rt, first_offset, number_value(1));
            const room = try subtract_values(rt, first_length, second_length);
            const limit = try add_values(rt, room, second_offset);
            if (try greater_than_values(rt, first_offset, limit)) {
                return false;
            }
        }
        first_offset = try add_values(rt, first_offset, number_value(1));
        second_offset = try add_values(rt, second_offset, number_value(1));
    }
    return true;
}

//
// Returns whether the bytes of the view `second` occur in order in the bytes of the
// view `first`, through Uint8Arrays over each view's buffer, as node's
// isPartialArrayBufferView checks.
//
pub fn is_partial_array_buffer_view(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_length = try get_named(rt, first, "byteLength");
    const second_length = try get_named(rt, second, "byteLength");
    if (try less_than_values(rt, first_length, second_length)) {
        return false;
    }
    const first_buffer = try get_named(rt, first, "buffer");
    const first_offset = try get_named(rt, first, "byteOffset");
    const first_count = try get_named(rt, first, "byteLength");
    const first_bytes = try construct_module_value(
        rt,
        state,
        "Uint8Array",
        &.{ first_buffer, first_offset, first_count },
    );
    const second_buffer = try get_named(rt, second, "buffer");
    const second_offset = try get_named(rt, second, "byteOffset");
    const second_count = try get_named(rt, second, "byteLength");
    const second_bytes = try construct_module_value(
        rt,
        state,
        "Uint8Array",
        &.{ second_buffer, second_offset, second_count },
    );
    return is_partial_uint8_array(rt, state, first_bytes, second_bytes);
}

//
// Returns whether the two float arrays hold the same elements, as node's
// areSimilarFloatArrays compares them: the byte lengths must match, and the elements
// at every offset below the byte length must be strictly equal, so NaN elements
// differ and the offsets past the element count read undefined from both.
//
pub fn are_similar_float_arrays(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const length = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetByteLength",
        &.{first},
    );
    const second_length = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetByteLength",
        &.{second},
    );
    if (!strict_equal(rt, length, second_length)) {
        return false;
    }
    var offset = number_value(0);
    while (try less_than_values(rt, offset, length)) {
        const first_element = try get_key(rt, first, offset);
        const second_element = try get_key(rt, second, offset);
        if (!strict_equal(rt, first_element, second_element)) {
            return false;
        }
        offset = try add_values(rt, offset, number_value(1));
    }
    return true;
}

//
// Returns whether the two typed arrays or views hold the same bytes: equal
// byteLengths and a byte compare of 0, as node's areSimilarTypedArrays checks.
//
pub fn are_similar_typed_arrays(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_length = try get_named(rt, first, "byteLength");
    const second_length = try get_named(rt, second, "byteLength");
    if (!strict_equal(rt, first_length, second_length)) {
        return false;
    }
    const compared = try compare_bytes(rt, state, first, second);
    return strict_equal(rt, compared, number_value(0));
}

//
// Returns whether the two array buffers hold the same bytes: equal byteLengths and a
// byte compare of Uint8Arrays over them of 0, as node's areEqualArrayBuffers checks.
//
pub fn are_equal_array_buffers(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const first_length = try get_named(rt, first, "byteLength");
    const second_length = try get_named(rt, second, "byteLength");
    if (!strict_equal(rt, first_length, second_length)) {
        return false;
    }
    const first_bytes = try construct_module_value(rt, state, "Uint8Array", &.{first});
    const second_bytes = try construct_module_value(rt, state, "Uint8Array", &.{second});
    const compared = try compare_bytes(rt, state, first_bytes, second_bytes);
    return strict_equal(rt, compared, number_value(0));
}

//
// Returns whether the boxed primitive `first` equals `second`: the same wrapper kind
// and the same wrapped value, Object.is for a Number wrapper and strict equality for
// the rest, through the valueOf primordials. A boxed primitive of no known kind
// reaches the module's assert.fail call, with the template text the JavaScript built
// for it.
//
pub fn is_equal_boxed_primitive(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    const kinds = [_][2][]const u8{
        .{ "isNumberObject", "NumberPrototypeValueOf" },
        .{ "isStringObject", "StringPrototypeValueOf" },
        .{ "isBooleanObject", "BooleanPrototypeValueOf" },
        .{ "isBigIntObject", "BigIntPrototypeValueOf" },
        .{ "isSymbolObject", "SymbolPrototypeValueOf" },
    };
    for (kinds, 0..) |kind, position| {
        if (try call_check(rt, state, kind[0], first)) {
            if (!try call_check(rt, state, kind[0], second)) {
                return false;
            }
            const first_value = try call_module_value(rt, state, kind[1], &.{first});
            const second_value = try call_module_value(rt, state, kind[1], &.{second});
            if (position == 0) {
                const same = try call_module_value(
                    rt,
                    state,
                    "ObjectIs",
                    &.{ first_value, second_value },
                );
                return is_truthy(same);
            }
            return strict_equal(rt, first_value, second_value);
        }
    }
    const assert_function = try module_value(rt, state, "assert");
    const fail = try get_named(rt, assert_function, "fail");
    const converted = try conversions.to_string(rt, first);
    const head = node_shared.text_value(rt, "Unknown boxed type ");
    const message = try string.concat(rt, head, converted);
    const result = try function.call(rt, fail, assert_function, &.{message});
    return is_truthy(result);
}

//
// Returns whether property `name` of the error `second` needs no comparison of its
// own, because it is enumerable and keyCheck compares it, or in partial mode it is
// undefined, or an empty message, or whether the two values of the property are
// deep-equal in `mode`, as node's isEnumerableOrIdentical decides, reading the
// property as often as the JavaScript read it.
//
pub fn is_enumerable_or_identical(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    name: []const u8,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(name.len > 0);
    const key = node_shared.text_value(rt, name);
    const enumerable = try call_module_value(
        rt,
        state,
        "ObjectPrototypePropertyIsEnumerable",
        &.{ second, key },
    );
    if (is_truthy(enumerable)) {
        return true;
    }
    if (mode == .partial) {
        const second_value = try get_named(rt, second, name);
        if (second_value == undefined_value) {
            return true;
        }
        if (std.mem.eql(u8, name, "message")) {
            const again = try get_named(rt, second, name);
            if (strict_equal(rt, again, node_shared.text_value(rt, ""))) {
                return true;
            }
        }
    }
    const first_value = try get_named(rt, first, name);
    const second_value = try get_named(rt, second, name);
    return inner_deep_equal(rt, state, first_value, second_value, mode, memos);
}

//
// Returns whether `first` and `second` are deep-equal in `mode`, with `memos` the
// cycle state: null on the first try, undefined when cycle handling starts at this
// pair, or the memos object of a comparison in progress. Identical values are equal,
// with +0 and -0 told apart outside loose mode; NaN equals NaN outside loose mode;
// loose mode compares primitives with ==; and two objects go to
// object_comparison_start.
//
pub fn inner_deep_equal(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    if (memos != null_value and memos != undefined_value) {
        assert(value_module.is_object(memos));
    }
    if (strict_equal(rt, first, second)) {
        if (!strict_equal(rt, first, number_value(0))) {
            return true;
        }
        const same = try call_module_value(rt, state, "ObjectIs", &.{ first, second });
        if (is_truthy(same)) {
            return true;
        }
        return mode == .loose;
    }
    if (mode != .loose) {
        if (value_module.is_number(first)) {
            const first_nan = !strict_equal(rt, first, first);
            const second_nan = !strict_equal(rt, second, second);
            return first_nan and second_nan;
        }
        if (!has_object_type(second)) {
            return false;
        }
        if (!has_object_type(first)) {
            return false;
        }
        if (first == null_value) {
            return false;
        }
        if (second == null_value) {
            return false;
        }
    } else {
        if (first == null_value or !has_object_type(first)) {
            if (second != null_value and has_object_type(second)) {
                return false;
            }
            if (try operators.loosely_equal(rt, first, second)) {
                return true;
            }
            const first_nan = !strict_equal(rt, first, first);
            const second_nan = !strict_equal(rt, second, second);
            return first_nan and second_nan;
        }
        if (second == null_value or !has_object_type(second)) {
            return false;
        }
    }
    return object_comparison_start(rt, state, first, second, mode, memos);
}

//
// Returns whether the two values carry different Symbol.toStringTag properties,
// reading each through the primordial symbol the module captured.
//
pub fn has_unequal_tag(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const tag = try module_value(rt, state, "SymbolToStringTag");
    assert(value_module.is_symbol(tag));
    const first_tag = try get_key(rt, first, tag);
    const second_tag = try get_key(rt, second, tag);
    return !strict_equal(rt, first_tag, second_tag);
}

//
// Returns whether the two values carry different tags, the slow way: when both carry
// a Symbol.toStringTag property the two are compared, and otherwise the first
// value's Object.prototype.toString tag `first_tag` is compared with the second
// value's, as node's slowHasUnequalTag decides.
//
pub fn slow_has_unequal_tag(
    rt: *Runtime,
    state: Value,
    first_tag: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const tag = try module_value(rt, state, "SymbolToStringTag");
    assert(value_module.is_symbol(tag));
    const first_given = try get_key(rt, first, tag);
    if (first_given != undefined_value) {
        const second_given = try get_key(rt, second, tag);
        if (second_given != undefined_value) {
            const first_again = try get_key(rt, first, tag);
            const second_again = try get_key(rt, second, tag);
            return !strict_equal(rt, first_again, second_again);
        }
    }
    const second_tag = try call_module_value(rt, state, "ObjectPrototypeToString", &.{second});
    return !strict_equal(rt, first_tag, second_tag);
}

//
// Returns whether the two objects `first` and `second` are deep-equal in `mode`,
// with `memos` the cycle state, as node's objectComparisonStart decides: in strict
// mode the constructors or prototypes must match first, then arrays, plain objects,
// sets, maps, views, dates, regular expressions and array buffers each compare by
// their own rules, then errors, boxed primitives and URLs, with weak maps, weak sets
// and promises never equal to another object, and the keys compare through keyCheck.
// The native depth rises for the call, so a cycle on the first try, with no memos,
// throws the RangeError detectCycles catches instead of overflowing the stack.
//
pub fn object_comparison_start(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    try object.enter_native(rt);
    defer object.leave_native(rt);
    if (mode == .strict) {
        if (!try strict_prototypes_match(rt, state, first, second)) {
            return false;
        }
    }
    const first_is_array = try call_module_value(rt, state, "ArrayIsArray", &.{first});
    if (is_truthy(first_is_array)) {
        return array_comparison(rt, state, first, second, mode, memos);
    }
    var first_tag = undefined_value;
    const tag = try module_value(rt, state, "SymbolToStringTag");
    const first_given_tag = try get_key(rt, first, tag);
    if (first_given_tag == undefined_value) {
        first_tag = try call_module_value(rt, state, "ObjectPrototypeToString", &.{first});
        if (strict_equal(rt, first_tag, node_shared.text_value(rt, "[object Object]"))) {
            if (try slow_has_unequal_tag(rt, state, first_tag, first, second)) {
                return false;
            }
            return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
        }
    }
    if (try call_check(rt, state, "isSet", first)) {
        return set_comparison(rt, state, first, second, mode, memos);
    }
    if (try call_check(rt, state, "isMap", first)) {
        return map_comparison(rt, state, first, second, mode, memos);
    }
    if (try call_check(rt, state, "isArrayBufferView", first)) {
        return view_comparison(rt, state, first, second, mode, memos);
    }
    if (try call_check(rt, state, "isDate", first)) {
        if (!try date_comparison(rt, state, first, second)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try call_check(rt, state, "isRegExp", first)) {
        if (!try reg_exp_comparison(rt, state, first, second)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try call_check(rt, state, "isAnyArrayBuffer", first)) {
        if (!try array_buffer_comparison(rt, state, first, second, mode)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try slow_branch_rejects(rt, state, first_tag, first, second)) {
        return false;
    }
    if (try is_error_value(rt, state, first)) {
        if (!try error_comparison(rt, state, first, second, mode, memos)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try call_check(rt, state, "isBoxedPrimitive", first)) {
        if (!try is_equal_boxed_primitive(rt, state, first, second)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try is_url(rt, state, first)) {
        if (!try url_comparison(rt, state, first, second)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try call_check(rt, state, "isKeyObject", first)) {
        if (!try key_object_comparison(rt, state, first, second)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try call_check(rt, state, "isCryptoKey", first)) {
        if (!try crypto_key_comparison(rt, state, first, second, mode, memos)) {
            return false;
        }
        return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
    }
    if (try final_branch_rejects(rt, state, first, second)) {
        return false;
    }
    return key_check(rt, state, first, second, mode, memos, .no_iterator, undefined_value);
}

//
// Returns whether `second` is a KeyObject with the type and the key material of `first`, which
// is one, as node's KeyObject branch decides it.
//
fn key_object_comparison(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    if (!try call_check(rt, state, "isKeyObject", second)) {
        return false;
    }
    const first_parts = try key_parts(rt, first);
    const second_parts = try key_parts(rt, second);
    if (first_parts == undefined_value or second_parts == undefined_value) {
        // Objects that only carry a key's brand compare by their properties.
        return first_parts == second_parts;
    }
    return same_key_material(rt, state, first_parts, second_parts);
}

//
// Returns whether `second` is a CryptoKey like `first`, which is one: the same type, extractable
// flag, algorithm, usages and key material, as node's CryptoKey branch decides it.
//
fn crypto_key_comparison(rt: *Runtime, state: Value, first: Value, second: Value, mode: Mode, memos: Value) Thrown!bool {
    if (!try call_check(rt, state, "isCryptoKey", second)) {
        return false;
    }
    const first_parts = try key_parts(rt, first);
    const second_parts = try key_parts(rt, second);
    if (first_parts == undefined_value or second_parts == undefined_value) {
        // Objects that only carry a key's brand compare by their properties.
        return first_parts == second_parts;
    }
    for ([_][]const u8{ "extractable", "usagesMask" }) |name| {
        if (!strict_equal(rt, try get_named(rt, first_parts, name), try get_named(rt, second_parts, name))) {
            return false;
        }
    }
    const first_algorithm = try get_named(rt, first_parts, "algorithm");
    const second_algorithm = try get_named(rt, second_parts, "algorithm");
    return try inner_deep_equal(rt, state, first_algorithm, second_algorithm, mode, memos) and
        try same_key_material(rt, state, first_parts, second_parts);
}

//
// The parts of a key, from node:crypto's function in the runtime, or undefined for an object that
// is no key.
//
fn key_parts(rt: *Runtime, key: Value) Thrown!Value {
    if (rt.key_parts_hook == undefined_value) {
        return undefined_value;
    }
    return function.call(rt, rt.key_parts_hook, undefined_value, &.{key});
}

//
// Whether two keys' parts hold the same type and the same bytes.
//
fn same_key_material(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    return strict_equal(rt, try get_named(rt, first, "type"), try get_named(rt, second, "type")) and
        try are_similar_typed_arrays(rt, state, try get_named(rt, first, "bytes"), try get_named(rt, second, "bytes"));
}

//
// Returns whether the two objects pass strict mode's first check: when the first
// object's constructor is a well-known constructor, or it has a constructor it does
// not own, the constructors must be the same, and otherwise the prototypes must be
// the same, reading the constructor as often as the JavaScript read it.
//
pub fn strict_prototypes_match(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const well_known = try module_value(rt, state, "wellKnownConstructors");
    const has = try get_named(rt, well_known, "has");
    const constructor = try get_named(rt, first, "constructor");
    const known = try function.call(rt, has, well_known, &.{constructor});
    var check_constructor = is_truthy(known) or
        (rt.buffer_constructor != undefined_value and constructor == rt.buffer_constructor);
    if (!check_constructor) {
        const again = try get_named(rt, first, "constructor");
        if (again != undefined_value) {
            const key = node_shared.text_value(rt, "constructor");
            const own = try call_module_value(
                rt,
                state,
                "ObjectPrototypeHasOwnProperty",
                &.{ first, key },
            );
            if (!is_truthy(own)) {
                check_constructor = true;
            }
        }
    }
    if (check_constructor) {
        const first_constructor = try get_named(rt, first, "constructor");
        const second_constructor = try get_named(rt, second, "constructor");
        return strict_equal(rt, first_constructor, second_constructor);
    }
    const first_prototype = try call_module_value(rt, state, "ObjectGetPrototypeOf", &.{first});
    const second_prototype = try call_module_value(rt, state, "ObjectGetPrototypeOf", &.{second});
    return strict_equal(rt, first_prototype, second_prototype);
}

//
// Returns whether the array `first` deep-equals `second` in `mode`: the second must
// be an array of the same length, or a shorter one in partial mode, with the same
// tag and, outside partial mode, as many non-index keys, before keyCheck compares
// the keys and elements.
//
pub fn array_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    const second_is_array = try call_module_value(rt, state, "ArrayIsArray", &.{second});
    if (!is_truthy(second_is_array)) {
        return false;
    }
    const first_length = try get_named(rt, first, "length");
    const second_length = try get_named(rt, second, "length");
    if (!strict_equal(rt, first_length, second_length)) {
        if (mode != .partial) {
            return false;
        }
        const first_again = try get_named(rt, first, "length");
        const second_again = try get_named(rt, second, "length");
        if (try less_than_values(rt, first_again, second_again)) {
            return false;
        }
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    var filter = only_enumerable;
    if (mode == .loose) {
        filter = only_enumerable | skip_symbols;
    }
    const keys_second = try get_own_non_index_properties(rt, state, second, filter);
    if (mode != .partial) {
        const second_count = try get_named(rt, keys_second, "length");
        const keys_first = try get_own_non_index_properties(rt, state, first, filter);
        const first_count = try get_named(rt, keys_first, "length");
        if (!strict_equal(rt, second_count, first_count)) {
            return false;
        }
    }
    return key_check(rt, state, first, second, mode, memos, .is_array, keys_second);
}

//
// Returns whether the set `first` deep-equals `second` in `mode`: the second must be
// a set of the same size, or a smaller one in partial mode, with the same tag,
// before keyCheck compares the keys and members.
//
pub fn set_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    if (!try call_check(rt, state, "isSet", second)) {
        return false;
    }
    if (!try sizes_match(rt, first, second, mode)) {
        return false;
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    return key_check(rt, state, first, second, mode, memos, .is_set, undefined_value);
}

//
// Returns whether the map `first` deep-equals `second` in `mode`: the second must be
// a map of the same size, or a smaller one in partial mode, with the same tag,
// before keyCheck compares the keys and entries.
//
pub fn map_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    if (!try call_check(rt, state, "isMap", second)) {
        return false;
    }
    if (!try sizes_match(rt, first, second, mode)) {
        return false;
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    return key_check(rt, state, first, second, mode, memos, .is_map, undefined_value);
}

//
// Returns whether the sizes of the two sets or maps match in `mode`: equal, or the
// first at least the second in partial mode, reading each size as often as the
// JavaScript read it.
//
pub fn sizes_match(rt: *Runtime, first: Value, second: Value, mode: Mode) Thrown!bool {
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    const first_size = try get_named(rt, first, "size");
    const second_size = try get_named(rt, second, "size");
    if (strict_equal(rt, first_size, second_size)) {
        return true;
    }
    if (mode != .partial) {
        return false;
    }
    const first_again = try get_named(rt, first, "size");
    const second_again = try get_named(rt, second, "size");
    if (try less_than_values(rt, first_again, second_again)) {
        return false;
    }
    return true;
}

//
// Returns whether the array buffer view `first` deep-equals `second` in `mode`: the
// typed array tags must match, the bytes must match by the mode's rule, a
// subsequence in partial mode with different lengths, element by element for a float
// array in loose mode, and byte for byte otherwise, and outside partial mode the
// non-index key counts must match, before keyCheck compares the keys.
//
pub fn view_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    const first_tag = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetSymbolToStringTag",
        &.{first},
    );
    const second_tag = try call_module_value(
        rt,
        state,
        "TypedArrayPrototypeGetSymbolToStringTag",
        &.{second},
    );
    if (!strict_equal(rt, first_tag, second_tag)) {
        return false;
    }
    var partial_lengths_differ = false;
    if (mode == .partial) {
        const first_length = try get_named(rt, first, "byteLength");
        const second_length = try get_named(rt, second, "byteLength");
        if (!strict_equal(rt, first_length, second_length)) {
            partial_lengths_differ = true;
        }
    }
    if (partial_lengths_differ) {
        if (!try is_partial_array_buffer_view(rt, state, first, second)) {
            return false;
        }
    } else if (mode == .loose and try is_float_array(rt, state, first)) {
        if (!try are_similar_float_arrays(rt, state, first, second)) {
            return false;
        }
    } else {
        if (!try are_similar_typed_arrays(rt, state, first, second)) {
            return false;
        }
    }
    var filter = only_enumerable;
    if (mode == .loose) {
        filter = only_enumerable | skip_symbols;
    }
    const keys_second = try get_own_non_index_properties(rt, state, second, filter);
    if (mode != .partial) {
        const second_count = try get_named(rt, keys_second, "length");
        const keys_first = try get_own_non_index_properties(rt, state, first, filter);
        const first_count = try get_named(rt, keys_first, "length");
        if (!strict_equal(rt, second_count, first_count)) {
            return false;
        }
    }
    return key_check(rt, state, first, second, mode, memos, .no_iterator, keys_second);
}

//
// Returns whether `value` is a Float32Array, a Float64Array or a Float16Array, in
// the order the JavaScript checked them in loose mode.
//
pub fn is_float_array(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(value));
    const names = [_][]const u8{ "isFloat32Array", "isFloat64Array", "isFloat16Array" };
    for (names) |name| {
        if (try call_check(rt, state, name, value)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the date `first` matches `second`: the second is a date with the
// same tag and the same time, with two invalid dates matching, as node's date branch
// decides before keyCheck compares the keys.
//
pub fn date_comparison(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    if (!try call_check(rt, state, "isDate", second)) {
        return false;
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    const first_time = try call_module_value(rt, state, "DatePrototypeGetTime", &.{first});
    const second_time = try call_module_value(rt, state, "DatePrototypeGetTime", &.{second});
    if (!strict_equal(rt, first_time, second_time)) {
        if (strict_equal(rt, first_time, first_time)) {
            return false;
        }
        if (strict_equal(rt, second_time, second_time)) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the regular expression `first` matches `second`: the second is a
// regular expression with the same source, flags and lastIndex and the same tag, as
// node's regular expression branch decides before keyCheck compares the keys.
//
pub fn reg_exp_comparison(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    if (!try call_check(rt, state, "isRegExp", second)) {
        return false;
    }
    if (!try are_similar_reg_exps(rt, first, second)) {
        return false;
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    return true;
}

//
// Returns whether the array buffer `first` matches `second` in `mode`: the second is
// an array buffer with the same tag, holding the same bytes, or in partial mode with
// different lengths holding the second's bytes as a subsequence, as node's array
// buffer branch decides before keyCheck compares the keys.
//
pub fn array_buffer_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    if (!try call_check(rt, state, "isAnyArrayBuffer", second)) {
        return false;
    }
    if (try has_unequal_tag(rt, state, first, second)) {
        return false;
    }
    var equal_lengths = true;
    if (mode == .partial) {
        const first_length = try get_named(rt, first, "byteLength");
        const second_length = try get_named(rt, second, "byteLength");
        if (!strict_equal(rt, first_length, second_length)) {
            equal_lengths = false;
        }
    }
    if (mode != .partial or equal_lengths) {
        return are_equal_array_buffers(rt, state, first, second);
    }
    const first_bytes = try construct_module_value(rt, state, "Uint8Array", &.{first});
    const second_bytes = try construct_module_value(rt, state, "Uint8Array", &.{second});
    return is_partial_uint8_array(rt, state, first_bytes, second_bytes);
}

//
// Returns whether the pair is rejected before the error, boxed primitive and URL
// branches: the tags differ the slow way, with `first_tag` the first value's
// Object.prototype.toString tag or undefined when it was not read yet, or the second
// value is an array, a view, a set, a map, a date, a regular expression or an array
// buffer, in the order the JavaScript checked them.
//
pub fn slow_branch_rejects(
    rt: *Runtime,
    state: Value,
    first_tag: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    var tag = first_tag;
    if (tag == undefined_value) {
        tag = try call_module_value(rt, state, "ObjectPrototypeToString", &.{first});
    }
    if (try slow_has_unequal_tag(rt, state, tag, first, second)) {
        return true;
    }
    const second_is_array = try call_module_value(rt, state, "ArrayIsArray", &.{second});
    if (is_truthy(second_is_array)) {
        return true;
    }
    const names = [_][]const u8{
        "isArrayBufferView",
        "isSet",
        "isMap",
        "isDate",
        "isRegExp",
        "isAnyArrayBuffer",
    };
    for (names) |name| {
        if (try call_check(rt, state, name, second)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the error `first` matches `second` in `mode`: the second is an
// error, its message, name, cause and errors are enumerable or identical, and the
// two agree on owning a cause, with partial mode allowing the first to own one the
// second lacks, as node's error branch decides before keyCheck compares the keys.
// The stack is left out, as it might differ between otherwise identical errors.
//
pub fn error_comparison(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    if (!try is_error_value(rt, state, second)) {
        return false;
    }
    const names = [_][]const u8{ "message", "name", "cause", "errors" };
    for (names) |name| {
        const matches = try is_enumerable_or_identical(
            rt,
            state,
            first,
            second,
            name,
            mode,
            memos,
        );
        if (!matches) {
            return false;
        }
    }
    const cause = node_shared.text_value(rt, "cause");
    const second_has_cause = try call_module_value(
        rt,
        state,
        "ObjectPrototypeHasOwnProperty",
        &.{ second, cause },
    );
    const first_has_cause = try call_module_value(
        rt,
        state,
        "ObjectPrototypeHasOwnProperty",
        &.{ first, cause },
    );
    if (!strict_equal(rt, second_has_cause, first_has_cause)) {
        if (mode != .partial) {
            return false;
        }
        if (is_truthy(second_has_cause)) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the URL `first` matches `second`: the second is a URL with the
// same href, as node's URL branch decides before keyCheck compares the keys.
//
pub fn url_comparison(rt: *Runtime, state: Value, first: Value, second: Value) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    if (!try is_url(rt, state, second)) {
        return false;
    }
    const first_href = try get_named(rt, first, "href");
    const second_href = try get_named(rt, second, "href");
    return strict_equal(rt, first_href, second_href);
}

//
// Returns whether the pair is rejected by the last branch: the second value is a
// boxed primitive, a native error or an instance of the primordial Error, or the
// first value is a weak map, a weak set or a promise, in the order the JavaScript
// checked them.
//
pub fn final_branch_rejects(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    if (try call_check(rt, state, "isBoxedPrimitive", second)) {
        return true;
    }
    if (try call_check(rt, state, "isNativeError", second)) {
        return true;
    }
    const error_constructor = try module_value(rt, state, "Error");
    if (try operators.instance_of(rt, second, error_constructor)) {
        return true;
    }
    const names = [_][]const u8{ "isWeakMap", "isWeakSet", "isPromise" };
    for (names) |name| {
        if (try call_check(rt, state, name, first)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the keys of the two objects match in `mode`, with `memos` the
// cycle state and `keys_second_given` the second object's non-index keys for an
// array or a view, or undefined when the keys are to be collected here, as node's
// keyCheck decides: in partial mode the second object's enumerable symbols join its
// keys, outside partial mode the key counts must match and in the strict modes the
// enumerable symbols join both key lists, an empty key list with no contents to
// iterate is equal, and the rest goes to objEquiv directly on the first try or
// through handleCycles with memos.
//
pub fn key_check(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    iteration_type: IterationType,
    keys_second_given: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    if (memos != null_value and memos != undefined_value) {
        assert(value_module.is_object(memos));
    }
    const is_array_like = keys_second_given != undefined_value;
    var keys_second = keys_second_given;
    if (!is_array_like) {
        keys_second = try call_module_value(rt, state, "ObjectKeys", &.{second});
    }
    var keys_first = undefined_value;
    if (!is_array_like) {
        if (mode == .partial) {
            if (!try partial_symbol_equiv(rt, state, first, second, keys_second)) {
                return false;
            }
        } else {
            const second_count = try get_named(rt, keys_second, "length");
            keys_first = try call_module_value(rt, state, "ObjectKeys", &.{first});
            const first_count = try get_named(rt, keys_first, "length");
            if (!strict_equal(rt, second_count, first_count)) {
                return false;
            }
            if (mode == .strict or mode == .strict_without_prototypes) {
                try append_enumerable_symbols(rt, state, first, keys_first);
                try append_enumerable_symbols(rt, state, second, keys_second);
                const first_total = try get_named(rt, keys_first, "length");
                const second_total = try get_named(rt, keys_second, "length");
                if (!strict_equal(rt, first_total, second_total)) {
                    return false;
                }
            }
        }
    }
    const keys_count = try get_named(rt, keys_second, "length");
    if (strict_equal(rt, keys_count, number_value(0))) {
        if (iteration_type == .no_iterator) {
            return true;
        }
        if (iteration_type == .is_array) {
            const second_length = try get_named(rt, second, "length");
            if (strict_equal(rt, second_length, number_value(0))) {
                return true;
            }
        }
        const second_size = try get_named(rt, second, "size");
        if (strict_equal(rt, second_size, number_value(0))) {
            return true;
        }
    }
    if (memos == null_value) {
        return obj_equiv(
            rt,
            state,
            first,
            second,
            mode,
            keys_first,
            keys_second,
            memos,
            iteration_type,
        );
    }
    return handle_cycles(
        rt,
        state,
        first,
        second,
        mode,
        keys_first,
        keys_second,
        memos,
        iteration_type,
    );
}

//
// Adds the second object's enumerable own symbols to `keys_second` in partial mode
// and returns true, as node's partialSymbolEquiv does.
//
pub fn partial_symbol_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    keys_second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(second));
    assert(value_module.is_object(keys_second));
    _ = first;
    const symbol_keys = try call_module_value(
        rt,
        state,
        "ObjectGetOwnPropertySymbols",
        &.{second},
    );
    const count = try get_named(rt, symbol_keys, "length");
    if (!strict_equal(rt, count, number_value(0))) {
        try append_enumerable_symbol_keys(rt, state, second, symbol_keys, keys_second);
    }
    return true;
}

//
// Adds the enumerable own symbols of `target` to `keys`, with ArrayPrototypePush as
// the JavaScript pushed them.
//
pub fn append_enumerable_symbols(
    rt: *Runtime,
    state: Value,
    target: Value,
    keys: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(target));
    assert(value_module.is_object(keys));
    const symbol_keys = try call_module_value(
        rt,
        state,
        "ObjectGetOwnPropertySymbols",
        &.{target},
    );
    try append_enumerable_symbol_keys(rt, state, target, symbol_keys, keys);
}

//
// Runs the loop that adds each key of `symbol_keys` that is enumerable on `target`
// to `keys`, closing the loop's iterator as for-of does when it returns or throws.
//
pub fn append_enumerable_symbol_keys(
    rt: *Runtime,
    state: Value,
    target: Value,
    symbol_keys: Value,
    keys: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(keys));
    var loop = try for_of_start(rt, symbol_keys);
    append_enumerable_symbol_loop(rt, state, target, keys, &loop) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
}

//
// Runs the symbol loop of append_enumerable_symbol_keys to its end, pushing each
// enumerable symbol key onto `keys` with ArrayPrototypePush.
//
pub fn append_enumerable_symbol_loop(
    rt: *Runtime,
    state: Value,
    target: Value,
    keys: Value,
    loop: *ForOf,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(keys));
    while (try for_of_next(rt, loop)) |key| {
        const enumerable = try call_module_value(
            rt,
            state,
            "ObjectPrototypePropertyIsEnumerable",
            &.{ target, key },
        );
        if (is_truthy(enumerable)) {
            _ = try call_module_value(rt, state, "ArrayPrototypePush", &.{ keys, key });
        }
    }
}

//
// Compares the keys and contents of the two objects through objEquiv with cycle
// handling, as node's handleCycles does: undefined memos start a memos object
// holding this pair, a pair already held is decided from the held pair, a second pair
// is held beside the first, and deeper pairs go through a set of the objects on the
// path, which a repeated object is decided from.
//
pub fn handle_cycles(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    keys_first: Value,
    keys_second: Value,
    memos: Value,
    iteration_type: IterationType,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    if (memos != null_value and memos != undefined_value) {
        assert(value_module.is_object(memos));
    }
    if (memos == undefined_value) {
        const made = object.create_plain_object(rt);
        node_shared.define_data(rt, made, "set", undefined_value, attribute.default_data);
        node_shared.define_data(rt, made, "a", first, attribute.default_data);
        node_shared.define_data(rt, made, "b", second, attribute.default_data);
        node_shared.define_data(rt, made, "c", undefined_value, attribute.default_data);
        node_shared.define_data(rt, made, "d", undefined_value, attribute.default_data);
        node_shared.define_data(rt, made, "deep", value_module.false_value, attribute.default_data);
        return obj_equiv(
            rt,
            state,
            first,
            second,
            mode,
            keys_first,
            keys_second,
            made,
            iteration_type,
        );
    }
    var set = try get_named(rt, memos, "set");
    if (set == undefined_value) {
        const deep = try get_named(rt, memos, "deep");
        if (deep == value_module.false_value) {
            const held_first = try get_named(rt, memos, "a");
            if (strict_equal(rt, held_first, first)) {
                const held_second = try get_named(rt, memos, "b");
                return strict_equal(rt, held_second, second);
            }
            const held_second = try get_named(rt, memos, "b");
            if (strict_equal(rt, held_second, second)) {
                return false;
            }
            try node_shared.set_property(rt, memos, "c", first);
            try node_shared.set_property(rt, memos, "d", second);
            try node_shared.set_property(rt, memos, "deep", value_module.true_value);
            const result = try obj_equiv(
                rt,
                state,
                first,
                second,
                mode,
                keys_first,
                keys_second,
                memos,
                iteration_type,
            );
            try node_shared.set_property(rt, memos, "deep", value_module.false_value);
            const made_set = try get_named(rt, memos, "set");
            if (made_set != undefined_value) {
                const delete_third = try get_named(rt, made_set, "delete");
                const held_third = try get_named(rt, memos, "c");
                _ = try function.call(rt, delete_third, made_set, &.{held_third});
                const delete_fourth = try get_named(rt, made_set, "delete");
                const held_fourth = try get_named(rt, memos, "d");
                _ = try function.call(rt, delete_fourth, made_set, &.{held_fourth});
            }
            return result;
        }
        set = try construct_module_value(rt, state, "SafeSet", &.{});
        try node_shared.set_property(rt, memos, "set", set);
        const names = [_][]const u8{ "a", "b", "c", "d" };
        for (names) |name| {
            const add = try get_named(rt, set, "add");
            const held = try get_named(rt, memos, name);
            _ = try function.call(rt, add, set, &.{held});
        }
    }
    set = try get_named(rt, memos, "set");
    const original_size = try get_named(rt, set, "size");
    _ = try call_method(rt, set, "add", &.{first});
    _ = try call_method(rt, set, "add", &.{second});
    const grown_size = try get_named(rt, set, "size");
    const expected_size = try subtract_values(rt, grown_size, number_value(2));
    if (!strict_equal(rt, original_size, expected_size)) {
        const current_size = try get_named(rt, set, "size");
        return strict_equal(rt, original_size, current_size);
    }
    const are_equal = try obj_equiv(
        rt,
        state,
        first,
        second,
        mode,
        keys_first,
        keys_second,
        memos,
        iteration_type,
    );
    _ = try call_method(rt, set, "delete", &.{first});
    _ = try call_method(rt, set, "delete", &.{second});
    return are_equal;
}

//
// Returns what a set or map might hold that loosely equals the primitive `value`, as
// node's findLooseMatchingPrimitives decides: null for undefined, undefined for
// null, false for a symbol or a NaN or a string that converts to NaN, and true for
// the rest, where loose-equal entries may exist under many spellings.
//
pub fn find_loose_matching_primitives(rt: *Runtime, value: Value) Value {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value == undefined_value) {
        return null_value;
    }
    if (has_object_type(value)) {
        return undefined_value;
    }
    if (value_module.is_symbol(value)) {
        return value_module.false_value;
    }
    var primitive = value;
    if (value_module.is_string(primitive)) {
        primitive = number_value(number_format.string_to_number(rt, primitive));
    }
    if (value_module.is_number(primitive)) {
        if (!strict_equal(rt, primitive, primitive)) {
            return value_module.false_value;
        }
    }
    return value_module.true_value;
}

//
// Returns whether the set `first` might hold a member loosely equal to the
// primitive `value` that the set `second` lacks, as node's setMightHaveLoosePrim
// decides from findLooseMatchingPrimitives.
//
pub fn set_might_have_loose_primitive(
    rt: *Runtime,
    first: Value,
    second: Value,
    value: Value,
) Thrown!bool {
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const alternative = find_loose_matching_primitives(rt, value);
    if (alternative != null_value and alternative != undefined_value) {
        return is_truthy(alternative);
    }
    const second_has = try call_method(rt, second, "has", &.{alternative});
    if (is_truthy(second_has)) {
        return false;
    }
    const first_has = try call_method(rt, first, "has", &.{alternative});
    return is_truthy(first_has);
}

//
// Returns whether the map `first` might hold a key loosely equal to the primitive
// `value`, with an item deep-equal to `item_second`, that the map `second` lacks, as
// node's mapMightHaveLoosePrim decides from findLooseMatchingPrimitives, comparing
// the items as often as the JavaScript compared them.
//
pub fn map_might_have_loose_primitive(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    value: Value,
    item_second: Value,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    const alternative = find_loose_matching_primitives(rt, value);
    if (alternative != null_value and alternative != undefined_value) {
        return is_truthy(alternative);
    }
    const item_first = try call_method(rt, first, "get", &.{alternative});
    var missing = false;
    if (item_first == undefined_value) {
        const first_has = try call_method(rt, first, "has", &.{alternative});
        if (!is_truthy(first_has)) {
            missing = true;
        }
    }
    if (missing) {
        return false;
    }
    const matches = try inner_deep_equal(rt, state, item_first, item_second, .loose, memos);
    if (!matches) {
        return false;
    }
    const second_has = try call_method(rt, second, "has", &.{alternative});
    if (is_truthy(second_has)) {
        return false;
    }
    return inner_deep_equal(rt, state, item_first, item_second, .loose, memos);
}

//
// Returns whether `first` and `second` match under `comparator` in `mode`, with
// `memos` the cycle state: the full inner comparison, or the object comparison for
// pairs already known to be objects.
//
pub fn call_comparator(
    rt: *Runtime,
    state: Value,
    comparator: Comparator,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    if (comparator == .inner_deep_equal) {
        return inner_deep_equal(rt, state, first, second, mode, memos);
    }
    return object_comparison_start(rt, state, first, second, mode, memos);
}

//
// Returns whether an element of `array` between `start` and `end` matches `value`
// under `comparator` in `mode`, searching from the end, and moves the element at
// `end` into the matching element's place so it is not checked again, as node's
// arrayHasEqualElement does.
//
pub fn array_has_equal_element(
    rt: *Runtime,
    state: Value,
    array: Value,
    value: Value,
    mode: Mode,
    memos: Value,
    comparator: Comparator,
    start: Value,
    end: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var index = try subtract_values(rt, end, number_value(1));
    while (try greater_equal_values(rt, index, start)) {
        const element = try get_key(rt, array, index);
        if (try call_comparator(rt, state, comparator, value, element, mode, memos)) {
            const last = try get_key(rt, array, end);
            try set_key(rt, array, index, last);
            return true;
        }
        index = try subtract_values(rt, index, number_value(1));
    }
    return false;
}

//
// Returns whether every member of `array`, the unmatched members of the set
// `second`, matches a member of the set `first` in partial mode, as node's
// partialObjectSetEquiv searches the first set's members in order, from both ends
// of the array as matches are found.
//
pub fn partial_object_set_equiv(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var loop = try for_of_start(rt, first);
    const result = partial_object_set_loop(
        rt,
        state,
        array,
        first,
        second,
        mode,
        memos,
        &loop,
    ) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    return result;
}

//
// Runs the member loop of partial_object_set_equiv, so the caller closes the loop's
// iterator as for-of does when the loop returns or throws.
//
pub fn partial_object_set_loop(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var first_position = number_value(0);
    var direction: i32 = 1;
    var start = number_value(0);
    const array_length = try get_named(rt, array, "length");
    var end = try subtract_values(rt, array_length, number_value(1));
    while (try for_of_next(rt, loop)) |value_first| {
        first_position = try add_values(rt, first_position, number_value(1));
        const second_has = try call_method(rt, second, "has", &.{value_first});
        if (!is_truthy(second_has)) {
            var inner_start = start;
            if (direction == 1) {
                const start_element = try get_key(rt, array, start);
                if (try inner_deep_equal(rt, state, value_first, start_element, mode, memos)) {
                    if (strict_equal(rt, start, end)) {
                        return true;
                    }
                    start = try add_values(rt, start, number_value(1));
                    continue;
                }
                if (strict_equal(rt, start, end)) {
                    continue;
                }
                direction = -1;
                inner_start = try add_values(rt, inner_start, number_value(1));
            }
            var matched = true;
            const end_element = try get_key(rt, array, end);
            if (!try inner_deep_equal(rt, state, value_first, end_element, mode, memos)) {
                direction = 1;
                matched = try array_has_equal_element(
                    rt,
                    state,
                    array,
                    value_first,
                    mode,
                    memos,
                    .inner_deep_equal,
                    inner_start,
                    end,
                );
            }
            if (matched) {
                if (strict_equal(rt, start, end)) {
                    return true;
                }
                end = try subtract_values(rt, end, number_value(1));
            }
        }
        const first_size = try get_named(rt, first, "size");
        const remaining = try subtract_values(rt, first_size, first_position);
        const span = try subtract_values(rt, end, start);
        if (try less_equal_values(rt, remaining, span)) {
            return false;
        }
    }
    return false;
}

//
// Returns whether every member of `array`, the unmatched members of the set
// `second`, matches a member of the set `first` in `mode`, as node's setObjectEquiv
// searches the first set's members, resolving primitive and null members against the
// second set directly and matching the rest from both ends of the array.
//
pub fn set_object_equiv(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var loop = try for_of_start(rt, first);
    const result = set_object_loop(rt, state, array, first, second, mode, memos, &loop) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    return result;
}

//
// Runs the member loop of set_object_equiv, so the caller closes the loop's
// iterator as for-of does when the loop returns or throws.
//
pub fn set_object_loop(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var comparator = Comparator.object_comparison_start;
    if (mode == .loose) {
        comparator = .inner_deep_equal;
    }
    var extra_checks = mode == .loose;
    if (!extra_checks) {
        const array_length = try get_named(rt, array, "length");
        const first_size = try get_named(rt, first, "size");
        if (!strict_equal(rt, array_length, first_size)) {
            extra_checks = true;
        }
    }
    var direction: i32 = 1;
    var start = number_value(0);
    const array_length = try get_named(rt, array, "length");
    var end = try subtract_values(rt, array_length, number_value(1));
    while (try for_of_next(rt, loop)) |value_first| {
        if (!has_object_type(value_first) or value_first == null_value) {
            const second_has = try call_method(rt, second, "has", &.{value_first});
            if (is_truthy(second_has)) {
                continue;
            }
            if (mode != .loose) {
                return false;
            }
        } else if (extra_checks) {
            const second_has = try call_method(rt, second, "has", &.{value_first});
            if (is_truthy(second_has)) {
                continue;
            }
        }
        var inner_start = start;
        if (direction == 1) {
            const start_element = try get_key(rt, array, start);
            const matches = try call_comparator(
                rt,
                state,
                comparator,
                value_first,
                start_element,
                mode,
                memos,
            );
            if (matches) {
                start = try add_values(rt, start, number_value(1));
                continue;
            }
            if (strict_equal(rt, start, end)) {
                return false;
            }
            direction = -1;
            inner_start = try add_values(rt, inner_start, number_value(1));
        }
        const end_element = try get_key(rt, array, end);
        const matches = try call_comparator(
            rt,
            state,
            comparator,
            value_first,
            end_element,
            mode,
            memos,
        );
        if (!matches) {
            direction = 1;
            const found = try array_has_equal_element(
                rt,
                state,
                array,
                value_first,
                mode,
                memos,
                comparator,
                inner_start,
                end,
            );
            if (!found) {
                return false;
            }
        }
        end = try subtract_values(rt, end, number_value(1));
    }
    return true;
}

//
// Returns whether the small set `first` matches the set `second`, whose iterator
// `iterator_second` has given `value` as a member the first set lacks, as node's
// compareSmallSets compares the first set's members with that member and the second
// iterator's next member.
//
pub fn compare_small_sets(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    value: Value,
    iterator_second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    const iterator_first = try call_method(rt, first, "values", &.{});
    const first_first = try iterator_next_value(rt, iterator_first);
    const first_matches = try inner_deep_equal(rt, state, first_first, value, mode, memos);
    if (first_matches) {
        const second_size = try get_named(rt, second, "size");
        if (strict_equal(rt, second_size, number_value(1))) {
            return true;
        }
        const second_first = try iterator_next_value(rt, iterator_first);
        const second_has = try call_method(rt, second, "has", &.{second_first});
        if (is_truthy(second_has)) {
            return true;
        }
        const other = try iterator_next_value(rt, iterator_second);
        return inner_deep_equal(rt, state, second_first, other, mode, memos);
    }
    const first_size = try get_named(rt, first, "size");
    if (strict_equal(rt, first_size, number_value(1))) {
        return false;
    }
    const next_first = try iterator_next_value(rt, iterator_first);
    if (!try inner_deep_equal(rt, state, next_first, value, mode, memos)) {
        return false;
    }
    const second_size = try get_named(rt, second, "size");
    if (strict_equal(rt, second_size, number_value(1))) {
        return true;
    }
    const second_has = try call_method(rt, second, "has", &.{first_first});
    if (is_truthy(second_has)) {
        return true;
    }
    const other = try iterator_next_value(rt, iterator_second);
    return inner_deep_equal(rt, state, first_first, other, mode, memos);
}

//
// Returns whether the sets `first` and `second` hold matching members in `mode`, as
// node's setEquiv decides: the second set's members the first lacks are collected,
// a small first set compares through compareSmallSets, and the collected members
// match through the partial or ordinary set search.
//
pub fn set_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    const iterator_second = try call_method(rt, second, "values", &.{});
    var loop = try for_of_start(rt, iterator_second);
    const outcome = set_equiv_loop(
        rt,
        state,
        first,
        second,
        iterator_second,
        mode,
        memos,
        &loop,
    ) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    if (outcome.early_result) |early| {
        return early;
    }
    if (outcome.collected == undefined_value) {
        return true;
    }
    if (mode == .partial) {
        return partial_object_set_equiv(rt, state, outcome.collected, first, second, mode, memos);
    }
    return set_object_equiv(rt, state, outcome.collected, first, second, mode, memos);
}

//
// Runs the member loop of set_equiv over the second set's iterator, returning an
// early result or the collected unmatched members, so the caller closes the loop's
// iterator as for-of does when the loop returns or throws.
//
pub fn set_equiv_loop(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    iterator_second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!LoopOutcome {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    var collected = undefined_value;
    while (try for_of_next(rt, loop)) |value| {
        const first_has = try call_method(rt, first, "has", &.{value});
        if (!is_truthy(first_has)) {
            if (!has_object_type(value) or value == null_value) {
                if (mode != .loose) {
                    return LoopOutcome{
                        .early_result = false,
                        .collected = collected,
                    };
                }
                if (!try set_might_have_loose_primitive(rt, first, second, value)) {
                    return LoopOutcome{
                        .early_result = false,
                        .collected = collected,
                    };
                }
            }
            if (collected == undefined_value) {
                const first_size = try get_named(rt, first, "size");
                if (try less_than_values(rt, first_size, number_value(3))) {
                    const result = try compare_small_sets(
                        rt,
                        state,
                        first,
                        second,
                        value,
                        iterator_second,
                        mode,
                        memos,
                    );
                    return LoopOutcome{
                        .early_result = result,
                        .collected = collected,
                    };
                }
                collected = node_shared.make_array(rt);
            }
            _ = try call_module_value(rt, state, "ArrayPrototypePush", &.{ collected, value });
        }
    }
    return LoopOutcome{
        .early_result = null,
        .collected = collected,
    };
}

//
// Returns whether every key of `array`, the unmatched object keys of the map
// `second`, matches an entry of the map `first` in partial mode, as node's
// partialObjectMapEquiv searches the first map's entries in order, from both ends
// of the array as matches are found.
//
pub fn partial_object_map_equiv(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var loop = try for_of_start(rt, first);
    const result = partial_object_map_loop(
        rt,
        state,
        array,
        first,
        second,
        mode,
        memos,
        &loop,
    ) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    return result;
}

//
// Runs the entry loop of partial_object_map_equiv, so the caller closes the loop's
// iterator as for-of does when the loop returns or throws.
//
pub fn partial_object_map_loop(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var first_position = number_value(0);
    var direction: i32 = 1;
    var start = number_value(0);
    const array_length = try get_named(rt, array, "length");
    var end = try subtract_values(rt, array_length, number_value(1));
    while (try for_of_next(rt, loop)) |entry_value| {
        const entry = try destructure_entry(rt, entry_value);
        first_position = try add_values(rt, first_position, number_value(1));
        if (has_object_type(entry.key) and entry.key != null_value) {
            var inner_start = start;
            if (direction == 1) {
                const key_second = try get_key(rt, array, start);
                const keys_match = try object_comparison_start(
                    rt,
                    state,
                    entry.key,
                    key_second,
                    mode,
                    memos,
                );
                var items_match = false;
                if (keys_match) {
                    const item_second = try call_method(rt, second, "get", &.{key_second});
                    items_match = try inner_deep_equal(
                        rt,
                        state,
                        entry.item,
                        item_second,
                        mode,
                        memos,
                    );
                }
                if (keys_match and items_match) {
                    if (strict_equal(rt, start, end)) {
                        return true;
                    }
                    start = try add_values(rt, start, number_value(1));
                    continue;
                }
                if (strict_equal(rt, start, end)) {
                    continue;
                }
                direction = -1;
                inner_start = try add_values(rt, inner_start, number_value(1));
            }
            var matched = true;
            const key_second = try get_key(rt, array, end);
            const keys_match = try object_comparison_start(
                rt,
                state,
                entry.key,
                key_second,
                mode,
                memos,
            );
            var items_match = false;
            if (keys_match) {
                const item_second = try call_method(rt, second, "get", &.{key_second});
                items_match = try inner_deep_equal(
                    rt,
                    state,
                    entry.item,
                    item_second,
                    mode,
                    memos,
                );
            }
            if (!keys_match or !items_match) {
                direction = 1;
                matched = try array_has_equal_map_element(
                    rt,
                    state,
                    array,
                    entry.key,
                    entry.item,
                    second,
                    mode,
                    memos,
                    .object_comparison_start,
                    inner_start,
                    end,
                );
            }
            if (matched) {
                if (strict_equal(rt, start, end)) {
                    return true;
                }
                end = try subtract_values(rt, end, number_value(1));
            }
        }
        const first_size = try get_named(rt, first, "size");
        const remaining = try subtract_values(rt, first_size, first_position);
        const span = try subtract_values(rt, end, start);
        if (try less_equal_values(rt, remaining, span)) {
            return false;
        }
    }
    return false;
}

//
// Returns whether a key of `array` between `start` and `end` matches `key_first`
// under `comparator` in `mode`, with the item the map `second` holds for it matching
// `item_first`, searching from the end, and moves the key at `end` into the matching
// key's place so it is not checked again, as node's arrayHasEqualMapElement does.
//
pub fn array_has_equal_map_element(
    rt: *Runtime,
    state: Value,
    array: Value,
    key_first: Value,
    item_first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    comparator: Comparator,
    start: Value,
    end: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var index = try subtract_values(rt, end, number_value(1));
    while (try greater_equal_values(rt, index, start)) {
        const key_second = try get_key(rt, array, index);
        const keys_match = try call_comparator(
            rt,
            state,
            comparator,
            key_first,
            key_second,
            mode,
            memos,
        );
        var items_match = false;
        if (keys_match) {
            const item_second = try call_method(rt, second, "get", &.{key_second});
            items_match = try inner_deep_equal(rt, state, item_first, item_second, mode, memos);
        }
        if (keys_match and items_match) {
            const last = try get_key(rt, array, end);
            try set_key(rt, array, index, last);
            return true;
        }
        index = try subtract_values(rt, index, number_value(1));
    }
    return false;
}

//
// Returns whether every key of `array`, the unmatched keys of the map `second`,
// matches an entry of the map `first` in `mode`, as node's mapObjectEquiv searches
// the first map's entries, resolving primitive and null keys against the second map
// directly and matching the rest from both ends of the array.
//
pub fn map_object_equiv(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    var loop = try for_of_start(rt, first);
    const result = map_object_loop(rt, state, array, first, second, mode, memos, &loop) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    return result;
}

//
// Runs the entry loop of map_object_equiv, so the caller closes the loop's iterator
// as for-of does when the loop returns or throws.
//
pub fn map_object_loop(
    rt: *Runtime,
    state: Value,
    array: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(array));
    assert(@intFromEnum(mode) <= 3);
    _ = first;
    var comparator = Comparator.object_comparison_start;
    if (mode == .loose) {
        comparator = .inner_deep_equal;
    }
    var direction: i32 = 1;
    var start = number_value(0);
    const array_length = try get_named(rt, array, "length");
    var end = try subtract_values(rt, array_length, number_value(1));
    while (try for_of_next(rt, loop)) |entry_value| {
        const entry = try destructure_entry(rt, entry_value);
        if (!has_object_type(entry.key) or entry.key == null_value) {
            const second_has = try call_method(rt, second, "has", &.{entry.key});
            if (is_truthy(second_has)) {
                if (mode != .loose) {
                    continue;
                }
                const item_second = try call_method(rt, second, "get", &.{entry.key});
                if (try inner_deep_equal(rt, state, entry.item, item_second, mode, memos)) {
                    continue;
                }
            } else if (mode != .loose) {
                return false;
            }
        }
        var inner_start = start;
        if (direction == 1) {
            const key_second = try get_key(rt, array, start);
            const keys_match = try call_comparator(
                rt,
                state,
                comparator,
                entry.key,
                key_second,
                mode,
                memos,
            );
            var items_match = false;
            if (keys_match) {
                const item_second = try call_method(rt, second, "get", &.{key_second});
                items_match = try inner_deep_equal(
                    rt,
                    state,
                    entry.item,
                    item_second,
                    mode,
                    memos,
                );
            }
            if (keys_match and items_match) {
                start = try add_values(rt, start, number_value(1));
                continue;
            }
            if (strict_equal(rt, start, end)) {
                return false;
            }
            direction = -1;
            inner_start = try add_values(rt, inner_start, number_value(1));
        }
        const key_second = try get_key(rt, array, end);
        const keys_match = try call_comparator(
            rt,
            state,
            comparator,
            entry.key,
            key_second,
            mode,
            memos,
        );
        var items_match = false;
        if (keys_match) {
            const item_second = try call_method(rt, second, "get", &.{key_second});
            items_match = try inner_deep_equal(rt, state, entry.item, item_second, mode, memos);
        }
        if (!keys_match or !items_match) {
            direction = 1;
            const found = try array_has_equal_map_element(
                rt,
                state,
                array,
                entry.key,
                entry.item,
                second,
                mode,
                memos,
                comparator,
                inner_start,
                end,
            );
            if (!found) {
                return false;
            }
        }
        end = try subtract_values(rt, end, number_value(1));
    }
    return true;
}

//
// Returns whether the maps `first` and `second` hold matching entries in `mode`, as
// node's mapEquiv decides: primitive and null keys of the second map resolve against
// the first map directly, its object keys are collected, a first map of one entry
// compares with the first object key directly, and the collected keys match through
// the partial or ordinary map search.
//
pub fn map_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(@intFromEnum(mode) <= 3);
    var loop = try for_of_start(rt, second);
    const outcome = map_equiv_loop(rt, state, first, second, mode, memos, &loop) catch {
        for_of_close_on_throw(rt, &loop);
        return error.Thrown;
    };
    try for_of_close(rt, &loop);
    if (outcome.early_result) |early| {
        return early;
    }
    if (outcome.collected == undefined_value) {
        return true;
    }
    if (mode == .partial) {
        return partial_object_map_equiv(rt, state, outcome.collected, first, second, mode, memos);
    }
    return map_object_equiv(rt, state, outcome.collected, first, second, mode, memos);
}

//
// Runs the entry loop of map_equiv over the second map, returning an early result
// or the collected unmatched keys, so the caller closes the loop's iterator as
// for-of does when the loop returns or throws.
//
pub fn map_equiv_loop(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    loop: *ForOf,
) Thrown!LoopOutcome {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    var collected = undefined_value;
    while (try for_of_next(rt, loop)) |entry_value| {
        const entry = try destructure_entry(rt, entry_value);
        if (has_object_type(entry.key) and entry.key != null_value) {
            if (collected == undefined_value) {
                const first_size = try get_named(rt, first, "size");
                if (strict_equal(rt, first_size, number_value(1))) {
                    const iterator_first = try call_method(rt, first, "entries", &.{});
                    const first_entry_value = try iterator_next_value(rt, iterator_first);
                    const first_entry = try destructure_entry(rt, first_entry_value);
                    const keys_match = try inner_deep_equal(
                        rt,
                        state,
                        first_entry.key,
                        entry.key,
                        mode,
                        memos,
                    );
                    var result = false;
                    if (keys_match) {
                        result = try inner_deep_equal(
                            rt,
                            state,
                            first_entry.item,
                            entry.item,
                            mode,
                            memos,
                        );
                    }
                    return LoopOutcome{
                        .early_result = result,
                        .collected = collected,
                    };
                }
                collected = node_shared.make_array(rt);
            }
            _ = try call_module_value(rt, state, "ArrayPrototypePush", &.{ collected, entry.key });
        } else {
            const item_first = try call_method(rt, first, "get", &.{entry.key});
            var failed = false;
            if (item_first == undefined_value) {
                const first_has = try call_method(rt, first, "has", &.{entry.key});
                if (!is_truthy(first_has)) {
                    failed = true;
                }
            }
            if (!failed) {
                if (!try inner_deep_equal(rt, state, item_first, entry.item, mode, memos)) {
                    failed = true;
                }
            }
            if (failed) {
                if (mode != .loose) {
                    return LoopOutcome{
                        .early_result = false,
                        .collected = collected,
                    };
                }
                const might = try map_might_have_loose_primitive(
                    rt,
                    state,
                    first,
                    second,
                    entry.key,
                    entry.item,
                    memos,
                );
                if (!might) {
                    return LoopOutcome{
                        .early_result = false,
                        .collected = collected,
                    };
                }
                if (collected == undefined_value) {
                    collected = node_shared.make_array(rt);
                }
                _ = try call_module_value(
                    rt,
                    state,
                    "ArrayPrototypePush",
                    &.{ collected, entry.key },
                );
            }
        }
    }
    return LoopOutcome{
        .early_result = null,
        .collected = collected,
    };
}

//
// Returns whether the object `target` owns property `key`, through the
// ObjectPrototypeHasOwnProperty primordial, as hasOwn in the JavaScript asked.
//
pub fn has_own(rt: *Runtime, state: Value, target: Value, key: Value) Thrown!bool {
    assert(value_module.is_object(state));
    const result = try call_module_value(
        rt,
        state,
        "ObjectPrototypeHasOwnProperty",
        &.{ target, key },
    );
    return is_truthy(result);
}

//
// Returns whether the sparse array `first` partially matches `second` from the
// positions given, as node's partialSparseArrayEquiv matches the second array's
// remaining own keys against the first array's own keys in order, each value
// deep-equal in `mode` to a later one.
//
pub fn partial_sparse_array_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    start_first: Value,
    start_second: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    var first_position = start_first;
    const keys_first = try call_module_value(rt, state, "ObjectKeys", &.{first});
    const keys_second = try call_module_value(rt, state, "ObjectKeys", &.{second});
    const keys_first_length = try get_named(rt, keys_first, "length");
    const length_first = try subtract_values(rt, keys_first_length, start_first);
    const keys_second_length = try get_named(rt, keys_second, "length");
    const length_second = try subtract_values(rt, keys_second_length, start_second);
    if (try less_than_values(rt, length_first, length_second)) {
        return false;
    }
    var index = number_value(0);
    while (try less_than_values(rt, index, length_second)) {
        const second_position = try add_values(rt, start_second, index);
        const key_second = try get_key(rt, keys_second, second_position);
        while (true) {
            const key_first = try get_key(rt, keys_first, first_position);
            const first_value = try get_key(rt, first, key_first);
            const second_value = try get_key(rt, second, key_second);
            if (try inner_deep_equal(rt, state, first_value, second_value, mode, memos)) {
                break;
            }
            first_position = try add_values(rt, first_position, number_value(1));
            const keys_length = try get_named(rt, keys_first, "length");
            const room = try subtract_values(rt, keys_length, length_second);
            const limit = try add_values(rt, room, index);
            if (try greater_than_values(rt, first_position, limit)) {
                return false;
            }
        }
        first_position = try add_values(rt, first_position, number_value(1));
        index = try add_values(rt, index, number_value(1));
    }
    return true;
}

//
// Returns whether the array `first` partially matches `second` in `mode`, as node's
// partialArrayEquiv matches each element of the second array against a later
// element of the first, handing over to the sparse comparison when either array has
// a hole where the match stands.
//
pub fn partial_array_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    var first_position = number_value(0);
    var index = number_value(0);
    while (true) {
        const second_length = try get_named(rt, second, "length");
        if (!try less_than_values(rt, index, second_length)) {
            break;
        }
        const second_element = try get_key(rt, second, index);
        var is_sparse = false;
        if (second_element == undefined_value) {
            if (!try has_own(rt, state, second, index)) {
                is_sparse = true;
            }
        }
        if (is_sparse) {
            return partial_sparse_array_equiv(
                rt,
                state,
                first,
                second,
                mode,
                memos,
                first_position,
                index,
            );
        }
        while (true) {
            const first_element = try get_key(rt, first, first_position);
            is_sparse = false;
            if (first_element == undefined_value) {
                if (!try has_own(rt, state, first, first_position)) {
                    is_sparse = true;
                }
            }
            if (is_sparse) {
                break;
            }
            const first_again = try get_key(rt, first, first_position);
            const second_again = try get_key(rt, second, index);
            if (try inner_deep_equal(rt, state, first_again, second_again, mode, memos)) {
                break;
            }
            first_position = try add_values(rt, first_position, number_value(1));
            const first_length = try get_named(rt, first, "length");
            const second_count = try get_named(rt, second, "length");
            const room = try subtract_values(rt, first_length, second_count);
            const limit = try add_values(rt, room, index);
            if (try greater_than_values(rt, first_position, limit)) {
                return false;
            }
        }
        if (is_sparse) {
            return partial_sparse_array_equiv(
                rt,
                state,
                first,
                second,
                mode,
                memos,
                first_position,
                index,
            );
        }
        first_position = try add_values(rt, first_position, number_value(1));
        index = try add_values(rt, index, number_value(1));
    }
    return true;
}

//
// Returns whether the sparse arrays `first` and `second` match from `start_index`
// on, as node's sparseArrayEquiv compares their own keys from there: as many keys
// each, and each value of the second deep-equal in `mode` to the first's value at
// the same key, which the first must own.
//
pub fn sparse_array_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
    start_index: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    const keys_first = try call_module_value(rt, state, "ObjectKeys", &.{first});
    const keys_second = try call_module_value(rt, state, "ObjectKeys", &.{second});
    const first_count = try get_named(rt, keys_first, "length");
    const second_count = try get_named(rt, keys_second, "length");
    if (!strict_equal(rt, first_count, second_count)) {
        return false;
    }
    var index = start_index;
    while (true) {
        const keys_length = try get_named(rt, keys_second, "length");
        if (!try less_than_values(rt, index, keys_length)) {
            break;
        }
        const key = try get_key(rt, keys_second, index);
        const first_value = try get_key(rt, first, key);
        var sparse = false;
        if (first_value == undefined_value) {
            if (!try has_own(rt, state, first, key)) {
                sparse = true;
            }
        }
        if (sparse) {
            return false;
        }
        const first_again = try get_key(rt, first, key);
        const second_value = try get_key(rt, second, key);
        if (!try inner_deep_equal(rt, state, first_again, second_value, mode, memos)) {
            return false;
        }
        index = try add_values(rt, index, number_value(1));
    }
    return true;
}

//
// Returns whether the two objects' keys and contents match in `mode`, as node's
// objEquiv decides: the values at the second object's keys, in key order while the
// first object's keys run in the same order and by descriptor after that, must be
// deep-equal, and then the array elements, set members or map entries must match
// when `iteration_type` names contents. `keys_first` is undefined when the first
// object's keys were not collected, for an array, a view or partial mode.
//
pub fn obj_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    keys_first: Value,
    keys_second: Value,
    memos: Value,
    iteration_type: IterationType,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(value_module.is_object(keys_second));
    assert(@intFromEnum(mode) <= 3);
    if (memos != null_value and memos != undefined_value) {
        assert(value_module.is_object(memos));
    }
    const keys_count = try get_named(rt, keys_second, "length");
    if (try greater_than_values(rt, keys_count, number_value(0))) {
        var index = number_value(0);
        if (keys_first != undefined_value) {
            while (true) {
                const keys_length = try get_named(rt, keys_second, "length");
                if (!try less_than_values(rt, index, keys_length)) {
                    break;
                }
                const key = try get_key(rt, keys_second, index);
                const key_first = try get_key(rt, keys_first, index);
                if (!strict_equal(rt, key_first, key)) {
                    break;
                }
                const first_value = try get_key(rt, first, key);
                const second_value = try get_key(rt, second, key);
                if (!try inner_deep_equal(rt, state, first_value, second_value, mode, memos)) {
                    return false;
                }
                index = try add_values(rt, index, number_value(1));
            }
        }
        while (true) {
            const keys_length = try get_named(rt, keys_second, "length");
            if (!try less_than_values(rt, index, keys_length)) {
                break;
            }
            const key = try get_key(rt, keys_second, index);
            const descriptor = try call_module_value(
                rt,
                state,
                "ObjectGetOwnPropertyDescriptor",
                &.{ first, key },
            );
            if (descriptor == undefined_value) {
                return false;
            }
            const enumerable = try get_named(rt, descriptor, "enumerable");
            if (enumerable != value_module.true_value) {
                return false;
            }
            const writable = try get_named(rt, descriptor, "writable");
            var value = undefined_value;
            if (writable != undefined_value) {
                value = try get_named(rt, descriptor, "value");
            } else {
                value = try get_key(rt, first, key);
            }
            const second_value = try get_key(rt, second, key);
            if (!try inner_deep_equal(rt, state, value, second_value, mode, memos)) {
                return false;
            }
            index = try add_values(rt, index, number_value(1));
        }
    }
    if (iteration_type == .is_array) {
        if (mode == .partial) {
            return partial_array_equiv(rt, state, first, second, mode, memos);
        }
        return array_elements_equiv(rt, state, first, second, mode, memos);
    }
    if (iteration_type == .is_set) {
        if (!try set_equiv(rt, state, first, second, mode, memos)) {
            return false;
        }
    }
    if (iteration_type == .is_map) {
        if (!try map_equiv(rt, state, first, second, mode, memos)) {
            return false;
        }
    }
    return true;
}

//
// Returns whether the elements of the arrays `first` and `second` match in `mode`
// outside partial mode, as the array loop of node's objEquiv compares them: a hole
// in the second array hands over to the sparse comparison, undefined elements must
// be owned by both or, in loose mode, matched by null, and the rest must be
// deep-equal, reading each element as often as the JavaScript read it.
//
pub fn array_elements_equiv(
    rt: *Runtime,
    state: Value,
    first: Value,
    second: Value,
    mode: Mode,
    memos: Value,
) Thrown!bool {
    assert(value_module.is_object(state));
    assert(value_module.is_object(first));
    assert(value_module.is_object(second));
    assert(@intFromEnum(mode) <= 3);
    var index = number_value(0);
    while (true) {
        const first_length = try get_named(rt, first, "length");
        if (!try less_than_values(rt, index, first_length)) {
            break;
        }
        const second_element = try get_key(rt, second, index);
        if (second_element == undefined_value) {
            if (!try has_own(rt, state, second, index)) {
                return sparse_array_equiv(rt, state, first, second, mode, memos, index);
            }
            const first_element = try get_key(rt, first, index);
            var differs = false;
            if (first_element != undefined_value) {
                differs = true;
            } else if (!try has_own(rt, state, first, index)) {
                differs = true;
            }
            if (differs) {
                if (mode != .loose) {
                    return false;
                }
                const first_again = try get_key(rt, first, index);
                if (first_again != null_value) {
                    return false;
                }
            }
        } else {
            const first_element = try get_key(rt, first, index);
            var differs = false;
            if (first_element == undefined_value) {
                differs = true;
            } else {
                const first_again = try get_key(rt, first, index);
                const second_again = try get_key(rt, second, index);
                if (!try inner_deep_equal(rt, state, first_again, second_again, mode, memos)) {
                    differs = true;
                }
            }
            if (differs) {
                if (mode != .loose) {
                    return false;
                }
                const second_again = try get_key(rt, second, index);
                if (second_again != null_value) {
                    return false;
                }
            }
        }
        index = try add_values(rt, index, number_value(1));
    }
    return true;
}

test {
    _ = @import("node-comparisons.test.zig");
}

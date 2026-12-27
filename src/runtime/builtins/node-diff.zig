//
// Implements node:internal/assert/myers_diff and node:internal/util/diff in Zig, translated
// function by function from node v26.15.0's lib/internal/assert/myers_diff.js and
// lib/internal/util/diff.js: myersDiff with its areLinesEqual and backtrack, printMyersDiff
// and printSimpleMyersDiff, and util.diff with its validateInput. The JavaScript works on
// JavaScript values throughout, so the translation does too: lengths, offsets and positions
// are values combined with the runtime's operators, the value array and its per-level
// copies are real Int32Arrays made as the primordial Int32Array constructor makes them, and
// elements are read and written through property access, so every conversion, getter and
// comparison happens where and as often as node's code makes it. Each module's
// dependencies are the ones the JavaScript module imported, in the order evaluate_myers_diff
// and evaluate_util_diff document, and the values taken from them are kept in the slots of
// the functions made here, as a closure keeps its imports. The colors object is read on
// every call, so changing its properties changes later messages, as it does in node.
// docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const array_methods = @import("array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const typed_arrays = @import("typed-arrays.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const UnitList = string_methods.UnitList;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The slot of a myers_diff function holding the colors object of node:internal/util/colors,
// whose properties the print functions read on every call.
//
const myers_slot_colors: usize = 0;

//
// The slot of the diff function holding validateString of node:internal/errors, where jsn
// keeps node's internal/validators.
//
const diff_slot_validate_string: usize = 0;

//
// The slot of the diff function holding validateStringArray of node:internal/errors.
//
const diff_slot_validate_string_array: usize = 1;

//
// The slot of the diff function holding myersDiff of node:internal/assert/myers_diff.
//
const diff_slot_myers_diff: usize = 2;

//
// const kNopLinesToCollapse = 5: the number of unchanged lines printMyersDiff prints before
// it collapses a longer run.
//
pub const nop_lines_to_collapse: f64 = 5;

//
// kOperations.DELETE: a value only in expected.
//
pub const operation_delete: f64 = -1;

//
// kOperations.NOP: a value in both.
//
pub const operation_nop: f64 = 0;

//
// kOperations.INSERT: a value only in actual.
//
pub const operation_insert: f64 = 1;

//
// 2 ** 31 - 1, the largest sum of input lengths myersDiff accepts.
//
pub const input_size_max: f64 = 2147483647;

//
// Fills node:internal/assert/myers_diff's exports: myersDiff, printMyersDiff and
// printSimpleMyersDiff. The module's dependencies, in the order its description in the
// module table lists them, are node:internal/errors first, whose codes give
// ERR_OUT_OF_RANGE through node_errors.make_code, and node:internal/util/colors second,
// which are the imports the JavaScript module had besides primordials, whose
// ArrayPrototypePush, Int32Array and StringPrototypeEndsWith the Zig code calls natively.
//
pub fn evaluate_myers_diff(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const colors = try node_modules.dependency_export(rt, index, 1, "default");
    assert(value_module.is_object(colors));
    const myers_diff_function = make_function(rt, myers_diff_body, "myersDiff", 2, colors);
    const print_myers = make_function(rt, print_myers_diff_body, "printMyersDiff", 2, colors);
    const print_simple = make_function(
        rt,
        print_simple_myers_diff_body,
        "printSimpleMyersDiff",
        1,
        colors,
    );
    try node_modules.set_export(rt, index, "myersDiff", myers_diff_function);
    try node_modules.set_export(rt, index, "printMyersDiff", print_myers);
    try node_modules.set_export(rt, index, "printSimpleMyersDiff", print_simple);
}

//
// Fills node:internal/util/diff's export: diff, node's util.diff. The module's dependencies,
// in the order its description in the module table lists them, are node:internal/errors
// first, which holds node's internal/validators, and node:internal/assert/myers_diff
// second, which are the imports the JavaScript module had besides primordials, whose
// ArrayIsArray and ArrayPrototypeReverse the Zig code calls natively.
//
pub fn evaluate_util_diff(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const validate_string_array = try node_modules.dependency_export(
        rt,
        index,
        0,
        "validateStringArray",
    );
    const validate_string = try node_modules.dependency_export(rt, index, 0, "validateString");
    const myers_diff_function = try node_modules.dependency_export(rt, index, 1, "myersDiff");
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    assert(value_module.is_object(myers_diff_function));
    const diff = make_diff_function(rt, validate_string, validate_string_array, myers_diff_function);
    try node_modules.set_export(rt, index, "diff", diff);
}

//
// Makes one of the myers_diff module's functions: a native function with the name and length
// node's function declaration has, a prototype object as a function declaration gets, and
// the colors object in its slot for the body to read.
//
pub fn make_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    colors: Value,
) Value {
    assert(name.len > 0);
    assert(length >= 1);
    assert(length <= 2);
    assert(value_module.is_object(colors));
    const made = make_constructor_function(rt, body, name, length);
    define.slots_of(made)[myers_slot_colors] = colors;
    assert(define.slots_of(made)[myers_slot_colors] == colors);
    return made;
}

//
// Makes the diff function: a native function with the name and length node's function
// declaration has, a prototype object as a function declaration gets, and validateString,
// validateStringArray and myersDiff in its slots for the body to call.
//
pub fn make_diff_function(
    rt: *Runtime,
    validate_string: Value,
    validate_string_array: Value,
    myers_diff_function: Value,
) Value {
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    assert(value_module.is_object(myers_diff_function));
    const made = make_constructor_function(rt, util_diff_body, "diff", 2);
    define.slots_of(made)[diff_slot_validate_string] = validate_string;
    define.slots_of(made)[diff_slot_validate_string_array] = validate_string_array;
    define.slots_of(made)[diff_slot_myers_diff] = myers_diff_function;
    assert(define.slots_of(made)[diff_slot_myers_diff] == myers_diff_function);
    return made;
}

//
// Makes a native function that `new` may call, with a prototype object whose constructor is
// the function, as a JavaScript function declaration is made: the prototype property is
// writable, not enumerable and not configurable, and the prototype's constructor property is
// writable, not enumerable and configurable.
//
pub fn make_constructor_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(length <= 2);
    const prototype = object.create_plain_object(rt);
    assert(value_module.is_object(prototype));
    const made = function.create_native_function(
        rt,
        define.native_code(body),
        define.key_of(rt, name),
        length,
        .{
            .constructor = true,
            .prototype = 0,
        },
    );
    assert(value_module.is_object(made));
    object.define_builtin_property(
        rt,
        prototype,
        runtime_state.name_value(rt, .constructor),
        made,
    );
    object.define_property_with_attributes(
        rt,
        made,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    return made;
}

//
// Returns what a call of one of these functions returns: the body's result when it is an
// object or the call had no `new`, and otherwise a new object with new.target's prototype,
// as a JavaScript function declaration returning a primitive under `new` returns its this.
//
pub fn constructed_result(rt: *Runtime, call: *const NativeCall, result: Value) Thrown!Value {
    assert(value_module.is_object(call.callee));
    if (value_module.is_object(result)) {
        return result;
    }
    if (call.new_target == undefined_value) {
        return result;
    }
    assert(object.is_constructor(call.new_target));
    const prototype = try function.prototype_from_constructor(
        rt,
        call.new_target,
        .object_prototype,
    );
    const made = object.create_object(rt, prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a number value, for the numeric literals of node's code.
//
pub fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// target[key]: ToPropertyKey of the key, then the property read as a member expression reads
// it, through getters and the prototype chain, a one-code-unit string for a string's index,
// and throwing for a null or undefined target.
//
pub fn member(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    const property_key = try conversions.to_property_key(rt, key);
    assert(object.is_property_key(property_key));
    const read = try conversions.get_value_property(rt, target, property_key);
    assert(read != value_module.empty_value);
    return read;
}

//
// target.length, as a member expression reads it.
//
pub fn length_of(rt: *Runtime, target: Value) Thrown!Value {
    const key = runtime_state.name_value(rt, .length);
    assert(value_module.is_string(key));
    return conversions.get_value_property(rt, target, key);
}

//
// left - right, as the subtraction operator gives it.
//
pub fn subtract(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    return operators.numeric(rt, .subtract, left, right);
}

//
// new Int32Array(length) with the primordial Int32Array, for the primitive length myersDiff
// passes: ToIndex of the length, then a zeroed typed array over a new ArrayBuffer with the
// intrinsic Int32Array.prototype, as the constructor's branch for an argument that is not an
// object does.
//
pub fn new_int32_array(rt: *Runtime, length: Value) Thrown!Value {
    assert(!value_module.is_object(length));
    const index = try typed_arrays.to_index(rt, length);
    const prototype = runtime_state.intrinsic(
        rt,
        typed_arrays.prototype_intrinsic(.int32),
    );
    return typed_arrays.allocate_typed_array(rt, prototype, .int32, index);
}

//
// new Int32Array(v) with the primordial Int32Array, for v an Int32Array: a copy of its
// elements in a new typed array with the intrinsic prototype, as the constructor's typed
// array branch makes it.
//
pub fn clone_int32_array(rt: *Runtime, source: Value) Thrown!Value {
    assert(value_module.is_object(source));
    const prototype = runtime_state.intrinsic(
        rt,
        typed_arrays.prototype_intrinsic(.int32),
    );
    return typed_arrays.from_typed_array(rt, prototype, .int32, source);
}

//
// ArrayPrototypePush(list, value) on an array this module made, which nothing else can reach.
//
pub fn push(rt: *Runtime, list: Value, value: Value) void {
    assert(value_module.is_object(list));
    array.append(rt, list, value);
}

//
// ArrayPrototypePush(result, [ operation, value ]): the pair array literal, appended. The
// pair and the value are held in locals while the append allocates, so the collector's stack
// scan keeps them.
//
pub fn push_pair(rt: *Runtime, result: Value, operation: f64, value: Value) void {
    assert(value_module.is_object(result));
    const pair = array.create_array_from(rt, &.{ number(operation), value });
    assert(value_module.is_object(pair));
    push(rt, result, pair);
}

//
// function areLinesEqual(actual, expected, checkCommaDisparity): strictly equal, or, when
// the comma check is truthy, equal once a comma is added to either, the second addition
// running only when the first does not match.
//
pub fn are_lines_equal(
    rt: *Runtime,
    actual: Value,
    expected: Value,
    check_comma_disparity: Value,
) Thrown!bool {
    if (operators.strictly_equal(rt, actual, expected)) {
        return true;
    }
    if (conversions.to_boolean(check_comma_disparity)) {
        const comma = define.key_of(rt, ",");
        assert(value_module.is_string(comma));
        const actual_comma = try operators.add(rt, actual, comma);
        if (operators.strictly_equal(rt, actual_comma, expected)) {
            return true;
        }
        const expected_comma = try operators.add(rt, expected, comma);
        return operators.strictly_equal(rt, actual, expected_comma);
    }
    return false;
}

//
// function myersDiff(actual, expected, checkCommaDisparity = false): the Myers diff of two
// lists of lines, an array of [operation, value] pairs in reverse order, or undefined when
// the levels run out without reaching the end of both inputs. The search keeps the
// furthest-reaching x of every diagonal in the Int32Array v and pushes a copy of v onto the
// trace before each level, for backtrack to walk back through.
//
pub fn myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const actual = argument(call, 0);
    const expected = argument(call, 1);
    var check_comma_disparity = argument(call, 2);
    if (check_comma_disparity == undefined_value) {
        check_comma_disparity = value_module.false_value;
    }
    const result = try myers_diff_search(rt, actual, expected, check_comma_disparity);
    return constructed_result(rt, call, result);
}

//
// The body of myersDiff once its parameters are bound.
//
pub fn myers_diff_search(
    rt: *Runtime,
    actual: Value,
    expected: Value,
    check_comma_disparity: Value,
) Thrown!Value {
    const actual_length = try length_of(rt, actual);
    const expected_length = try length_of(rt, expected);
    const max = try operators.add(rt, actual_length, expected_length);

    if (try operators.compare(rt, .greater, max, number(input_size_max))) {
        return node_errors.throw_code(rt, "ERR_OUT_OF_RANGE", &.{
            string.string_from_latin1(rt, "myersDiff input size"),
            string.string_from_latin1(rt, "< 2^31"),
            max,
        });
    }

    const doubled = try operators.numeric(rt, .multiply, number(2), max);
    const v = try new_int32_array(rt, try operators.add(rt, doubled, number(1)));
    const trace = array.create_array(rt, 0);

    var diff_level: f64 = 0;
    while (try operators.compare(rt, .less_equal, number(diff_level), max)) : (diff_level += 1) {
        push(rt, trace, try clone_int32_array(rt, v));

        var diagonal_index: f64 = -diff_level;
        while (diagonal_index <= diff_level) : (diagonal_index += 2) {
            const offset = try operators.add(rt, number(diagonal_index), max);
            const previous_offset = try member(rt, v, try subtract(rt, offset, number(1)));
            const next_offset = try member(rt, v, try operators.add(rt, offset, number(1)));
            var x: Value = undefined;
            if (diagonal_index == -diff_level or
                (diagonal_index != diff_level and
                    try operators.compare(rt, .less, previous_offset, next_offset)))
            {
                x = next_offset;
            } else {
                x = try operators.add(rt, previous_offset, number(1));
            }
            var y = try subtract(rt, x, number(diagonal_index));

            while (try operators.compare(rt, .less, x, actual_length) and
                try operators.compare(rt, .less, y, expected_length) and
                try are_lines_equal(
                    rt,
                    try member(rt, actual, x),
                    try member(rt, expected, y),
                    check_comma_disparity,
                ))
            {
                x = try operators.step_numeric(rt, x, 1);
                y = try operators.step_numeric(rt, y, 1);
            }

            try object.set_property(rt, v, try conversions.to_property_key(rt, offset), x);

            if (try operators.compare(rt, .greater_equal, x, actual_length) and
                try operators.compare(rt, .greater_equal, y, expected_length))
            {
                return backtrack(rt, trace, actual, expected, check_comma_disparity);
            }
        }
    }
    return undefined_value;
}

//
// function backtrack(trace, actual, expected, checkCommaDisparity): walks the trace back from
// its last level and builds the diff, pairs in reverse order, reading the lengths again first
// and elements as it reaches them. An unchanged line under the comma check takes the
// expected line as its value when the actual line does not end with a comma.
//
pub fn backtrack(
    rt: *Runtime,
    trace: Value,
    actual: Value,
    expected: Value,
    check_comma_disparity: Value,
) Thrown!Value {
    const actual_length = try length_of(rt, actual);
    const expected_length = try length_of(rt, expected);
    const max = try operators.add(rt, actual_length, expected_length);

    var x = actual_length;
    var y = expected_length;
    const result = array.create_array(rt, 0);

    var diff_level = try subtract(rt, try length_of(rt, trace), number(1));
    while (try operators.compare(rt, .greater_equal, diff_level, number(0))) {
        const v = try member(rt, trace, diff_level);
        const diagonal_index = try subtract(rt, x, y);
        const offset = try operators.add(rt, diagonal_index, max);

        var previous_diagonal_index: Value = undefined;
        const negated_level = try operators.negate(rt, diff_level);
        if (operators.strictly_equal(rt, diagonal_index, negated_level) or
            (!operators.strictly_equal(rt, diagonal_index, diff_level) and
                try operators.compare(
                    rt,
                    .less,
                    try member(rt, v, try subtract(rt, offset, number(1))),
                    try member(rt, v, try operators.add(rt, offset, number(1))),
                )))
        {
            previous_diagonal_index = try operators.add(rt, diagonal_index, number(1));
        } else {
            previous_diagonal_index = try subtract(rt, diagonal_index, number(1));
        }

        const previous_x = try member(rt, v, try operators.add(rt, previous_diagonal_index, max));
        const previous_y = try subtract(rt, previous_x, previous_diagonal_index);

        while (try operators.compare(rt, .greater, x, previous_x) and
            try operators.compare(rt, .greater, y, previous_y))
        {
            const actual_item = try member(rt, actual, try subtract(rt, x, number(1)));
            var value = actual_item;
            if (conversions.to_boolean(check_comma_disparity) and
                !try ends_with_comma(rt, actual_item))
            {
                value = try member(rt, expected, try subtract(rt, y, number(1)));
            }
            push_pair(rt, result, operation_nop, value);
            x = try operators.step_numeric(rt, x, -1);
            y = try operators.step_numeric(rt, y, -1);
        }

        if (try operators.compare(rt, .greater, diff_level, number(0))) {
            if (try operators.compare(rt, .greater, x, previous_x)) {
                x = try operators.step_numeric(rt, x, -1);
                push_pair(rt, result, operation_insert, try member(rt, actual, x));
            } else {
                y = try operators.step_numeric(rt, y, -1);
                push_pair(rt, result, operation_delete, try member(rt, expected, y));
            }
        }
        diff_level = try operators.step_numeric(rt, diff_level, -1);
    }

    return result;
}

//
// StringPrototypeEndsWith(actualItem, ','): String.prototype.endsWith called natively with
// the item as its this, so null and undefined throw its TypeError and every other value
// converts to a string first.
//
pub fn ends_with_comma(rt: *Runtime, value: Value) Thrown!bool {
    const comma = define.key_of(rt, ",");
    const ended = try node_shared.call_primordial(rt, &string_methods.ends_with, value, &.{comma});
    assert(value_module.is_boolean(ended));
    return conversions.to_boolean(ended);
}

//
// A string being built with `+=` and template literals: the code units so far, converted
// to a string when the JavaScript reads it.
//
pub const Text = struct {
    //
    // The code units of the string so far.
    //
    units: UnitList = .empty,

    //
    // Frees the code units.
    //
    pub fn deinit(self: *Text, rt: *Runtime) void {
        self.units.deinit(runtime_state.system_allocator(rt));
        self.units = .empty;
    }

    //
    // Appends the literal text of a template, throwing the RangeError string concatenation
    // throws when the string would pass the longest string.
    //
    pub fn literal(self: *Text, rt: *Runtime, text: []const u8) Thrown!void {
        assert(text.len > 0);
        if (self.units.items.len + text.len > string.length_max) {
            return errors.throw_range_error(rt, "Invalid string length");
        }
        string_methods.append_ascii(rt, &self.units, text);
    }

    //
    // Appends a template substitution: the value converted as a template literal converts
    // it, which throws for a Symbol and runs an object's toString, its code units appended
    // whole.
    //
    pub fn substitute(self: *Text, rt: *Runtime, value: Value) Thrown!void {
        const text = try conversions.to_string(rt, value);
        assert(value_module.is_string(text));
        try self.append_string(rt, text);
    }

    //
    // Appends the code units of a string value, as concatenation does.
    //
    pub fn append_string(self: *Text, rt: *Runtime, text: Value) Thrown!void {
        assert(value_module.is_string(text));
        if (self.units.items.len + string.length_of(text) > string.length_max) {
            return errors.throw_range_error(rt, "Invalid string length");
        }
        const units = string_methods.copy_units(rt, text);
        const gpa = runtime_state.system_allocator(rt);
        defer gpa.free(units);
        string_methods.append_units(rt, &self.units, units);
    }

    //
    // message += template: appends a finished template's units, throwing the RangeError
    // concatenation throws when the two together pass the longest string.
    //
    pub fn append_text(self: *Text, rt: *Runtime, other: *const Text) Thrown!void {
        if (self.units.items.len + other.units.items.len > string.length_max) {
            return errors.throw_range_error(rt, "Invalid string length");
        }
        string_methods.append_units(rt, &self.units, other.units.items);
    }

    //
    // The string value of the text so far. The text keeps its units.
    //
    pub fn to_value(self: *const Text, rt: *Runtime) Value {
        return string.string_from_utf16(rt, self.units.items);
    }
};

//
// colors[name], read from the colors object of node:internal/util/colors.
//
pub fn color(rt: *Runtime, colors: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(colors));
    return object.get_property(rt, colors, define.key_of(rt, name));
}

//
// The operation and value of a diff entry, `const { 0: operation, 1: value } = diff[i]`.
//
pub const EntryParts = struct {
    //
    // The entry's index 0.
    //
    operation: Value,

    //
    // The entry's index 1.
    //
    value: Value,
};

//
// const { 0: operation, 1: value } = entry: RequireObjectCoercible with V8's message, then
// index 0 read before index 1, a primitive entry read through its wrapper.
//
pub fn destructure_entry(rt: *Runtime, entry: Value) Thrown!EntryParts {
    if (entry == undefined_value) {
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '0' of 'diff[diffIdx]' as it is undefined.",
        );
    }
    if (entry == value_module.null_value) {
        return errors.throw_type_error(
            rt,
            "Cannot destructure property '0' of 'diff[diffIdx]' as it is null.",
        );
    }
    const operation = try conversions.get_value_property(rt, entry, object.index_key(0));
    const value = try conversions.get_value_property(rt, entry, object.index_key(1));
    return .{
        .operation = operation,
        .value = value,
    };
}

//
// function printSimpleMyersDiff(diff): the values in display order, each wrapped in the
// color of its operation, after a newline.
//
pub fn print_simple_myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const colors = define.slots_of(call.callee)[myers_slot_colors];
    assert(value_module.is_object(colors));
    const message = try print_simple_myers_diff(rt, colors, argument(call, 0));
    return constructed_result(rt, call, message);
}

//
// The body of printSimpleMyersDiff once its parameter is bound.
//
pub fn print_simple_myers_diff(rt: *Runtime, colors: Value, diff: Value) Thrown!Value {
    var message: Text = .{};
    defer message.deinit(rt);

    var diff_idx = try subtract(rt, try length_of(rt, diff), number(1));
    while (try operators.compare(rt, .greater_equal, diff_idx, number(0))) {
        const parts = try destructure_entry(rt, try member(rt, diff, diff_idx));
        var chosen = try color(rt, colors, "white");

        if (operators.strictly_equal(rt, parts.operation, number(operation_insert))) {
            chosen = try color(rt, colors, "green");
        } else if (operators.strictly_equal(rt, parts.operation, number(operation_delete))) {
            chosen = try color(rt, colors, "red");
        }

        var line: Text = .{};
        defer line.deinit(rt);
        try line.substitute(rt, chosen);
        try line.substitute(rt, parts.value);
        try line.substitute(rt, try color(rt, colors, "white"));
        try message.append_text(rt, &line);
        diff_idx = try operators.step_numeric(rt, diff_idx, -1);
    }

    var result: Text = .{};
    defer result.deinit(rt);
    try result.literal(rt, "\n");
    try result.append_text(rt, &message);
    return result.to_value(rt);
}

//
// function printMyersDiff(diff, operator): the diff as lines marked +, - or blank, with runs
// of unchanged lines longer than kNopLinesToCollapse collapsed, returned as { message,
// skipped }.
//
pub fn print_myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const colors = define.slots_of(call.callee)[myers_slot_colors];
    assert(value_module.is_object(colors));
    const result = try print_myers_diff(rt, colors, argument(call, 0), argument(call, 1));
    return constructed_result(rt, call, result);
}

//
// The value `${colors.white}  ${line}\n` that printMyersDiff appends for a kept line.
//
pub fn append_kept_line(rt: *Runtime, message: *Text, colors: Value, line_value: Value) Thrown!void {
    var line: Text = .{};
    defer line.deinit(rt);
    try line.substitute(rt, try color(rt, colors, "white"));
    try line.literal(rt, "  ");
    try line.substitute(rt, line_value);
    try line.literal(rt, "\n");
    try message.append_text(rt, &line);
}

//
// diff[index][key]: the entry read, then its property, which throws for a null or undefined
// entry.
//
pub fn entry_member(rt: *Runtime, diff: Value, index: Value, key: u32) Thrown!Value {
    const entry = try member(rt, diff, index);
    return conversions.get_value_property(rt, entry, object.index_key(key));
}

//
// The body of printMyersDiff once its parameters are bound.
//
pub fn print_myers_diff(rt: *Runtime, colors: Value, diff: Value, operator: Value) Thrown!Value {
    var message: Text = .{};
    defer message.deinit(rt);
    var skipped = false;
    var nop_count: f64 = 0;

    var diff_idx = try subtract(rt, try length_of(rt, diff), number(1));
    while (try operators.compare(rt, .greater_equal, diff_idx, number(0))) {
        const parts = try destructure_entry(rt, try member(rt, diff, diff_idx));
        var previous_operation = value_module.null_value;
        const last_index = try subtract(rt, try length_of(rt, diff), number(1));
        if (try operators.compare(rt, .less, diff_idx, last_index)) {
            const next_index = try operators.add(rt, diff_idx, number(1));
            previous_operation = try entry_member(rt, diff, next_index, 0);
        }

        // Avoid grouping if only one line would have been grouped otherwise
        if (operators.strictly_equal(rt, previous_operation, number(operation_nop)) and
            !operators.strictly_equal(rt, parts.operation, previous_operation))
        {
            if (nop_count == nop_lines_to_collapse + 1) {
                const index_1 = try operators.add(rt, diff_idx, number(1));
                try append_kept_line(rt, &message, colors, try entry_member(rt, diff, index_1, 1));
            } else if (nop_count == nop_lines_to_collapse + 2) {
                const index_2 = try operators.add(rt, diff_idx, number(2));
                try append_kept_line(rt, &message, colors, try entry_member(rt, diff, index_2, 1));
                const index_1 = try operators.add(rt, diff_idx, number(1));
                try append_kept_line(rt, &message, colors, try entry_member(rt, diff, index_1, 1));
            } else if (nop_count >= nop_lines_to_collapse + 3) {
                var dots: Text = .{};
                defer dots.deinit(rt);
                try dots.substitute(rt, try color(rt, colors, "blue"));
                try dots.literal(rt, "...");
                try dots.substitute(rt, try color(rt, colors, "white"));
                try dots.literal(rt, "\n");
                try message.append_text(rt, &dots);
                const index_1 = try operators.add(rt, diff_idx, number(1));
                try append_kept_line(rt, &message, colors, try entry_member(rt, diff, index_1, 1));
                skipped = true;
            }
            nop_count = 0;
        }

        if (operators.strictly_equal(rt, parts.operation, number(operation_insert))) {
            var line: Text = .{};
            defer line.deinit(rt);
            if (is_partial_operator(rt, operator)) {
                try line.substitute(rt, try color(rt, colors, "gray"));
                const has_colors = try color(rt, colors, "hasColors");
                if (conversions.to_boolean(has_colors)) {
                    try line.literal(rt, " ");
                } else {
                    try line.literal(rt, "+");
                }
                try line.literal(rt, " ");
                try line.substitute(rt, parts.value);
                try line.substitute(rt, try color(rt, colors, "white"));
                try line.literal(rt, "\n");
            } else {
                try line.substitute(rt, try color(rt, colors, "green"));
                try line.literal(rt, "+");
                try line.substitute(rt, try color(rt, colors, "white"));
                try line.literal(rt, " ");
                try line.substitute(rt, parts.value);
                try line.literal(rt, "\n");
            }
            try message.append_text(rt, &line);
        } else if (operators.strictly_equal(rt, parts.operation, number(operation_delete))) {
            var line: Text = .{};
            defer line.deinit(rt);
            try line.substitute(rt, try color(rt, colors, "red"));
            try line.literal(rt, "-");
            try line.substitute(rt, try color(rt, colors, "white"));
            try line.literal(rt, " ");
            try line.substitute(rt, parts.value);
            try line.literal(rt, "\n");
            try message.append_text(rt, &line);
        } else if (operators.strictly_equal(rt, parts.operation, number(operation_nop))) {
            if (nop_count < nop_lines_to_collapse) {
                try append_kept_line(rt, &message, colors, parts.value);
            }
            nop_count += 1;
        }
        diff_idx = try operators.step_numeric(rt, diff_idx, -1);
    }

    // message = message.trimEnd(): a method call on the string, through String.prototype.
    const trimmed = try node_shared.call_method(rt, message.to_value(rt), "trimEnd", &.{});

    var result_message: Text = .{};
    defer result_message.deinit(rt);
    try result_message.literal(rt, "\n");
    try result_message.substitute(rt, trimmed);

    const result = object.create_plain_object(rt);
    assert(value_module.is_object(result));
    define.define_value(rt, result, "message", result_message.to_value(rt), attribute.default_data);
    define.define_value(
        rt,
        result,
        "skipped",
        value_module.from_boolean(skipped),
        attribute.default_data,
    );
    return result;
}

//
// operator === 'partialDeepStrictEqual'.
//
pub fn is_partial_operator(rt: *Runtime, operator: Value) bool {
    if (!value_module.is_string(operator)) {
        return false;
    }
    return string.equals_latin1(rt, operator, "partialDeepStrictEqual");
}

//
// function diff(actual, expected): an empty array when the inputs are strictly equal,
// without validating either; otherwise each input validated in turn, actual first, then the
// Myers diff of the two reversed into display order with ArrayPrototypeReverse. Two empty
// inputs reach the reversal with the undefined myersDiff returns for them and throw there,
// as node's do.
//
pub fn util_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const actual = argument(call, 0);
    const expected = argument(call, 1);
    if (operators.strictly_equal(rt, actual, expected)) {
        return constructed_result(rt, call, array.create_array(rt, 0));
    }
    const validate_string = define.slots_of(call.callee)[diff_slot_validate_string];
    const validate_string_array = define.slots_of(call.callee)[diff_slot_validate_string_array];
    const myers_diff_function = define.slots_of(call.callee)[diff_slot_myers_diff];
    assert(value_module.is_object(myers_diff_function));

    try validate_input(rt, validate_string, validate_string_array, actual, "actual");
    try validate_input(rt, validate_string, validate_string_array, expected, "expected");

    const result = try function.call(
        rt,
        myers_diff_function,
        undefined_value,
        &.{ actual, expected },
    );
    const reversed = try node_shared.call_primordial(rt, &array_methods.reverse, result, &.{});
    return constructed_result(rt, call, reversed);
}

//
// function validateInput(value, name): an array goes to validateStringArray and anything
// else to validateString, each called with the value and its argument name.
//
pub fn validate_input(
    rt: *Runtime,
    validate_string: Value,
    validate_string_array: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    const name_value = string.string_from_latin1(rt, name);
    if (!try object.is_array_or_throw(rt, value)) {
        _ = try function.call(rt, validate_string, undefined_value, &.{ value, name_value });
        return;
    }
    _ = try function.call(rt, validate_string_array, undefined_value, &.{ value, name_value });
}

test {
    _ = @import("node-diff.test.zig");
}

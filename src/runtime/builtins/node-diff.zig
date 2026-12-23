//
// Implements node:internal/assert/myers_diff and node:internal/util/diff in Zig: the Myers
// diff node's util.diff and node:assert's messages use, with the two functions that print a
// diff for an assertion message. Each module's dependencies are the ones the JavaScript
// module imported, in the order evaluate_myers_diff and evaluate_util_diff document, and the
// values taken from them are kept in the slots of the functions made here, as a closure keeps
// its imports. The colors object is read on every call, so changing its properties changes
// later messages, as it does in node. docs/node-modules.md explains how native modules work.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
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
// The slot of a myers_diff function holding ERR_OUT_OF_RANGE of node:internal/errors, which
// myersDiff constructs when its inputs are too large together.
//
const myers_slot_error: usize = 1;

//
// The slot of the diff function holding validateString of node:internal/errors.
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
// The number of unchanged lines printMyersDiff prints before it collapses a longer run, as
// node's kNopLinesToCollapse has it.
//
const nop_lines_to_collapse: u64 = 5;

//
// The largest sum of input lengths myersDiff accepts: node's check throws ERR_OUT_OF_RANGE
// when the sum is above 2^31 - 1.
//
const input_size_max: f64 = 2147483647;

//
// Fills node:internal/assert/myers_diff's exports: myersDiff, printMyersDiff and
// printSimpleMyersDiff. The module's dependencies, in the order its description in the
// module table lists them, are node:internal/errors first and node:internal/util/colors
// second, which are the imports the JavaScript module had besides primordials, whose
// ArrayPrototypePush, Int32Array and StringPrototypeEndsWith the Zig code does itself.
//
pub fn evaluate_myers_diff(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const out_of_range = try node_modules.dependency_export(rt, index, 0, "ERR_OUT_OF_RANGE");
    const colors = try node_modules.dependency_export(rt, index, 1, "default");
    assert(value_module.is_object(out_of_range));
    assert(value_module.is_object(colors));
    const myers_diff = make_function(rt, myers_diff_body, "myersDiff", 2, colors, out_of_range);
    const print_myers = make_function(
        rt,
        print_myers_diff_body,
        "printMyersDiff",
        2,
        colors,
        out_of_range,
    );
    const print_simple = make_function(
        rt,
        print_simple_myers_diff_body,
        "printSimpleMyersDiff",
        1,
        colors,
        out_of_range,
    );
    try node_modules.set_export(rt, index, "myersDiff", myers_diff);
    try node_modules.set_export(rt, index, "printMyersDiff", print_myers);
    try node_modules.set_export(rt, index, "printSimpleMyersDiff", print_simple);
}

//
// Fills node:internal/util/diff's export: diff, node's util.diff. The module's dependencies,
// in the order its description in the module table lists them, are node:internal/errors
// first and node:internal/assert/myers_diff second, which are the imports the JavaScript
// module had besides primordials, whose ArrayIsArray and ArrayPrototypeReverse the Zig code
// does itself.
//
pub fn evaluate_util_diff(rt: *Runtime, index: u64) Thrown!void {
    const node_modules = @import("node-modules.zig");
    const validate_string = try node_modules.dependency_export(rt, index, 0, "validateString");
    const validate_string_array = try node_modules.dependency_export(
        rt,
        index,
        0,
        "validateStringArray",
    );
    const myers_diff = try node_modules.dependency_export(rt, index, 1, "myersDiff");
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    assert(value_module.is_object(myers_diff));
    const diff = make_diff_function(
        rt,
        validate_string,
        validate_string_array,
        myers_diff,
    );
    try node_modules.set_export(rt, index, "diff", diff);
}

//
// Makes one of the myers_diff module's functions: a native function with the name and length
// node's function declaration has, a prototype object as a function declaration gets, and
// the colors object and ERR_OUT_OF_RANGE in its slots for the body to read. The third slot
// stays undefined because these functions take two dependency values at most.
//
pub fn make_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    colors: Value,
    out_of_range: Value,
) Value {
    assert(name.len > 0);
    assert(length >= 1);
    assert(length <= 2);
    assert(value_module.is_object(colors));
    assert(value_module.is_object(out_of_range));
    const made = make_constructor_function(rt, body, name, length);
    define.slots_of(made)[myers_slot_colors] = colors;
    define.slots_of(made)[myers_slot_error] = out_of_range;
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
    myers_diff: Value,
) Value {
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    assert(value_module.is_object(myers_diff));
    const made = make_constructor_function(rt, util_diff_body, "diff", 2);
    define.slots_of(made)[diff_slot_validate_string] = validate_string;
    define.slots_of(made)[diff_slot_validate_string_array] = validate_string_array;
    define.slots_of(made)[diff_slot_myers_diff] = myers_diff;
    assert(define.slots_of(made)[diff_slot_myers_diff] == myers_diff);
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
// The inputs of one Myers search: the two values compared, their lengths and sum as numbers,
// whether a trailing comma alone counts as equal, and the code units of each input when
// both are strings, which the search compares without reading elements through the runtime.
//
pub const MyersInput = struct {
    //
    // The first value compared, an array, a string or another value with a length.
    //
    actual: Value,

    //
    // The second value compared.
    //
    expected: Value,

    //
    // The number the actual length reads as.
    //
    actual_length: f64,

    //
    // The number the expected length reads as.
    //
    expected_length: f64,

    //
    // The sum of the two lengths, which bounds the search levels.
    //
    max: f64,

    //
    // Whether lines differing only by a trailing comma count as equal.
    //
    check_comma: bool,

    //
    // The code units of actual when both inputs are strings, else null.
    //
    actual_units: ?string.Units,

    //
    // The code units of expected when both inputs are strings, else null.
    //
    expected_units: ?string.Units,
};

//
// The snapshots the backtrack reads: for each search level, the furthest-reaching values of
// the level before it, kept only for the diagonals that level could have written. Node keeps
// a whole copy of its value array per level; the band kept here holds every value the
// backtrack can read from that copy, including the stale values a changed length would make
// it read, at a square of the final level in place of a product of the level and the input
// size.
//
pub const Trace = struct {
    //
    // The snapshot values, level by level: level d holds 2d - 1 values for the diagonals
    // from -(d - 1) to d - 1, starting at index (d - 1) squared. Level 0 holds none,
    // because its snapshot is the zeroed array node starts with.
    //
    bands: std.ArrayList(i32),

    //
    // The sum of the input lengths the search ran with, which turns a diagonal into an
    // index of node's value array.
    //
    max_forward: f64,

    //
    // The length of node's value array, 2 * max_forward + 1 truncated, which bounds the
    // indexes a snapshot read can reach.
    //
    v_length: u64,
};

//
// Computes the Myers diff of actual and expected, as node's myersDiff does: an array of
// [operation, value] pairs in reverse order, operation 1 for a value only in actual, -1 for
// a value only in expected and 0 for a value in both, or undefined when the inputs are both
// empty or their lengths do not read as numbers the search can run on. The third argument
// counts lines differing only by a trailing comma as equal when it is truthy, and defaults
// to false when it is undefined. The lengths are read once here and again in the backtrack,
// and elements are read as the search reaches them, so getters run in node's order.
//
pub fn myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const actual = argument(call, 0);
    const expected = argument(call, 1);
    var check_comma = false;
    if (argument(call, 2) != undefined_value) {
        check_comma = conversions.to_boolean(argument(call, 2));
    }
    const actual_length_value = try length_value_of(rt, actual);
    const expected_length_value = try length_value_of(rt, expected);
    const max_value = try operators.add(rt, actual_length_value, expected_length_value);
    const limit = value_module.from_number(input_size_max);
    if (try operators.compare(rt, .greater, max_value, limit)) {
        const out_of_range = define.slots_of(call.callee)[myers_slot_error];
        assert(value_module.is_object(out_of_range));
        return throw_out_of_range(rt, out_of_range, max_value);
    }
    if (value_module.is_bigint(max_value)) {
        return operators.throw_mixed_bigint(rt);
    }
    const max_number = try conversions.to_number(rt, max_value);
    const v = try allocate_v(rt, max_number);

    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(v);

    if (value_module.is_string(max_value)) {
        return constructed_result(rt, call, undefined_value);
    }
    var input: MyersInput = .{
        .actual = actual,
        .expected = expected,
        .actual_length = try numeric_length(rt, actual_length_value),
        .expected_length = try numeric_length(rt, expected_length_value),
        .max = max_number,
        .check_comma = check_comma,
        .actual_units = null,
        .expected_units = null,
    };
    if (value_module.is_string(actual)) {
        if (value_module.is_string(expected)) {
            input.actual_units = string.units_of(rt, actual);
            input.expected_units = string.units_of(rt, expected);
        }
    }
    var trace = trace_init(max_number, v.len);
    defer trace_deinit(rt, &trace);

    const final_level = try run_myers_search(rt, &input, v, &trace);
    if (final_level == null) {
        return constructed_result(rt, call, undefined_value);
    }
    const result = try backtrack_myers(rt, &input, &trace, final_level.?);
    assert(value_module.is_object(result));
    return constructed_result(rt, call, result);
}

//
// Returns the length property of a value, as reading it in JavaScript does: through a
// getter when there is one, from a string's own length, and throwing for null and undefined.
//
pub fn length_value_of(rt: *Runtime, target: Value) Thrown!Value {
    const key = runtime_state.name_value(rt, .length);
    assert(value_module.is_string(key));
    const length = try conversions.get_value_property(rt, target, key);
    assert(length != value_module.empty_value);
    return length;
}

//
// Returns the number a length value reads as in the search comparisons. A BigInt length
// throws the mixed-types TypeError node's arithmetic throws for it; every other value
// converts as ToNumber converts it, which runs an object's valueOf once here where node
// runs it at each comparison.
//
pub fn numeric_length(rt: *Runtime, length_value: Value) Thrown!f64 {
    if (value_module.is_bigint(length_value)) {
        return operators.throw_mixed_bigint(rt);
    }
    const number = try conversions.to_number(rt, length_value);
    assert(!value_module.is_bigint(length_value));
    return number;
}

//
// Throws the ERR_OUT_OF_RANGE error node throws for inputs that are too large together,
// constructed from the dependency's export with the name, range and received sum node gives
// it, so its message and code are node's own.
//
pub fn throw_out_of_range(rt: *Runtime, constructor: Value, max_value: Value) Thrown {
    assert(value_module.is_object(constructor));
    assert(max_value != value_module.empty_value);
    const arguments = [_]Value{
        string.string_from_latin1(rt, "myersDiff input size"),
        string.string_from_latin1(rt, "< 2^31"),
        max_value,
    };
    const made = try function.construct(rt, constructor, &arguments, constructor);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Allocates the furthest-reaching value array node allocates as an Int32Array of
// 2 * max + 1 entries, zeroed, which the caller frees with the system allocator. A NaN sum
// gives an empty array, as the typed array length NaN gives; a sum making the length
// negative throws the RangeError the typed array constructor throws; a length whose bytes
// pass the runtime's array buffer limit, or an allocation the system refuses, throws the
// RangeError an array buffer allocation failure throws, before any element is read.
//
pub fn allocate_v(rt: *Runtime, max_number: f64) Thrown![]i32 {
    assert(!(max_number > input_size_max));
    if (std.math.isNan(max_number)) {
        return &.{};
    }
    const v_length_number = 2 * max_number + 1;
    if (@trunc(v_length_number) < 0) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid typed array length: ");
        errors.append_value(rt, &message, value_module.from_number(v_length_number));
        return errors.throw_built(rt, .range_error, &message);
    }
    const v_length: u64 = @intFromFloat(@trunc(v_length_number));
    assert(v_length <= 4294967295);
    if (v_length * 4 > typed_array_buffer.byte_length_max) {
        return errors.throw_range_error(rt, "Array buffer allocation failed");
    }
    const gpa = runtime_state.system_allocator(rt);
    const v = gpa.alloc(i32, @intCast(v_length)) catch {
        return errors.throw_range_error(rt, "Array buffer allocation failed");
    };
    @memset(v, 0);
    assert(v.len == v_length);
    return v;
}

//
// Makes an empty trace for a search with the given length sum and value array length. The
// caller frees it with trace_deinit.
//
pub fn trace_init(max_forward: f64, v_length: u64) Trace {
    assert(!(max_forward > input_size_max));
    assert(v_length <= 4294967295);
    return .{
        .bands = .empty,
        .max_forward = max_forward,
        .v_length = v_length,
    };
}

//
// Frees the snapshot values a trace holds.
//
pub fn trace_deinit(rt: *Runtime, trace: *Trace) void {
    const gpa = runtime_state.system_allocator(rt);
    trace.bands.deinit(gpa);
    trace.bands = .empty;
    assert(trace.bands.items.len == 0);
}

//
// Appends the snapshot of the value array the backtrack reads for `level`: the values the
// diagonals from -(level - 1) to level - 1 hold before the level runs, which is the state
// the level before it left. Level 0 appends nothing, because its snapshot is all zero. An
// allocation the system refuses throws the RangeError an array buffer allocation failure
// throws, as node's snapshot clone does when it cannot allocate.
//
pub fn trace_append_snapshot(
    rt: *Runtime,
    trace: *Trace,
    v: []const i32,
    level: u64,
) Thrown!void {
    assert(level <= 2147483647);
    if (level == 0) {
        assert(trace.bands.items.len == 0);
        return;
    }
    assert(trace.bands.items.len == (level - 1) * (level - 1));
    const band_count = 2 * level - 1;
    const gpa = runtime_state.system_allocator(rt);
    trace.bands.ensureUnusedCapacity(gpa, @intCast(band_count)) catch {
        return errors.throw_range_error(rt, "Array buffer allocation failed");
    };
    var position: u64 = 0;
    while (position < band_count) : (position += 1) {
        const diagonal = @as(f64, @floatFromInt(position)) -
            @as(f64, @floatFromInt(level - 1));
        const value = v_read(v, diagonal + trace.max_forward);
        var stored: i32 = 0;
        if (!std.math.isNan(value)) {
            stored = @intFromFloat(value);
        }
        trace.bands.appendAssumeCapacity(stored);
    }
    assert(trace.bands.items.len == level * level);
}

//
// Returns the value a snapshot holds at an index of node's value array, as a number, or NaN
// where node reads undefined: an index that is not a whole number inside the array. A
// diagonal the snapshot level had not written yet reads as the zero node started with, and
// a fractional length sum makes every written position fractional, so its snapshots read as
// zero at whole indexes.
//
pub fn trace_read(trace: *const Trace, level: u64, index: f64) f64 {
    assert(level <= 2147483647);
    if (integer_index(index, trace.v_length) == null) {
        return std.math.nan(f64);
    }
    if (level == 0) {
        return 0;
    }
    const diagonal = index - trace.max_forward;
    if (diagonal != @floor(diagonal)) {
        return 0;
    }
    const reach = @as(f64, @floatFromInt(level - 1));
    if (diagonal < -reach) {
        return 0;
    }
    if (diagonal > reach) {
        return 0;
    }
    const band_start = (level - 1) * (level - 1);
    const within: u64 = @intFromFloat(diagonal + reach);
    assert(within < 2 * level - 1);
    assert(band_start + within < trace.bands.items.len);
    return @floatFromInt(trace.bands.items[band_start + within]);
}

//
// Returns the whole-number index a number names inside a bound, or null when it is NaN,
// infinite, fractional, negative or at or past the bound.
//
pub fn integer_index(index: f64, bound: u64) ?u64 {
    if (std.math.isNan(index)) {
        return null;
    }
    if (index < 0) {
        return null;
    }
    if (index != @floor(index)) {
        return null;
    }
    if (index >= @as(f64, @floatFromInt(bound))) {
        return null;
    }
    const whole: u64 = @intFromFloat(index);
    assert(whole < bound);
    return whole;
}

//
// Returns the value array entry at an index, as a number, or NaN where node reads undefined
// for an index outside the array or not a whole number.
//
pub fn v_read(v: []const i32, index: f64) f64 {
    const position = integer_index(index, v.len) orelse {
        return std.math.nan(f64);
    };
    assert(position < v.len);
    return @floatFromInt(v[position]);
}

//
// Stores a furthest-reaching value in the value array at an index, converting it as an
// Int32Array store converts it, and storing nothing for an index outside the array or not a
// whole number, as node's store to such an index does nothing.
//
pub fn v_write(v: []i32, index: f64, value: f64) void {
    const position = integer_index(index, v.len) orelse {
        return;
    };
    assert(position < v.len);
    v[position] = conversions.number_to_int32(value);
    assert(v[position] == conversions.number_to_int32(value));
}

//
// Runs the Myers search over the inputs, level by level and diagonal by diagonal in node's
// order, appending each level's snapshot to the trace before the level runs, and returns
// the level at which the search reached the end of both inputs, or null when the levels run
// out first, which node returns undefined for. Elements are read as each diagonal's run of
// equal lines reaches them, actual before expected, so getters and the conversions a comma
// check runs happen in node's order and count.
//
pub fn run_myers_search(
    rt: *Runtime,
    input: *const MyersInput,
    v: []i32,
    trace: *Trace,
) Thrown!?u64 {
    assert(!(input.max > input_size_max));
    assert(trace.v_length == v.len);
    var level: u64 = 0;
    while (@as(f64, @floatFromInt(level)) <= input.max) : (level += 1) {
        try trace_append_snapshot(rt, trace, v, level);
        const level_number = @as(f64, @floatFromInt(level));
        var diagonal: i64 = -@as(i64, @intCast(level));
        while (diagonal <= @as(i64, @intCast(level))) : (diagonal += 2) {
            const diagonal_number = @as(f64, @floatFromInt(diagonal));
            const offset = diagonal_number + input.max;
            const previous_offset = v_read(v, offset - 1);
            const next_offset = v_read(v, offset + 1);
            var x: f64 = undefined;
            if (diagonal_number == -level_number) {
                x = next_offset;
            } else if (diagonal_number != level_number) {
                if (previous_offset < next_offset) {
                    x = next_offset;
                } else {
                    x = previous_offset + 1;
                }
            } else {
                x = previous_offset + 1;
            }
            var y = x - diagonal_number;
            while (true) {
                if (!(x < input.actual_length)) {
                    break;
                }
                if (!(y < input.expected_length)) {
                    break;
                }
                const equal = try lines_equal_at(rt, input, x, y);
                if (!equal) {
                    break;
                }
                x += 1;
                y += 1;
                assert(x <= input.actual_length + 1);
            }
            v_write(v, offset, x);
            if (x >= input.actual_length) {
                if (y >= input.expected_length) {
                    return level;
                }
            }
        }
        assert(level <= 2147483647);
    }
    return null;
}

//
// Returns whether the lines at the given positions count as equal for the search. When both
// inputs are strings their code units compare directly, which a comma check cannot change
// because a one-unit line with a comma added is two units and never equals a one-unit line.
// Otherwise the elements are read, actual before expected, and compared as node's
// areLinesEqual compares them.
//
pub fn lines_equal_at(
    rt: *Runtime,
    input: *const MyersInput,
    x: f64,
    y: f64,
) Thrown!bool {
    if (input.actual_units) |actual_units| {
        assert(x >= 0);
        assert(y >= 0);
        const expected_units = input.expected_units.?;
        const actual_unit = string.unit_at(actual_units, index_usize(x));
        const expected_unit = string.unit_at(expected_units, index_usize(y));
        return actual_unit == expected_unit;
    }
    const actual_item = try element_of(rt, input.actual, x);
    const expected_item = try element_of(rt, input.expected, y);
    return are_lines_equal(rt, actual_item, expected_item, input.check_comma);
}

//
// Returns a whole-number position as an index into code units. The caller has checked the
// position is inside a string length, which fits in 32 bits.
//
pub fn index_usize(position: f64) usize {
    assert(position >= 0);
    assert(position == @floor(position));
    assert(position <= 4294967295);
    return @intCast(@as(u64, @intFromFloat(position)));
}

//
// Returns whether two lines count as equal: strictly equal, or, when the comma check is on,
// equal once a comma is added to either, with the addition converting its operand as node's
// `actual + ','` does and the second addition running only when the first does not match.
//
pub fn are_lines_equal(
    rt: *Runtime,
    actual: Value,
    expected: Value,
    check_comma: bool,
) Thrown!bool {
    if (operators.strictly_equal(rt, actual, expected)) {
        return true;
    }
    if (!check_comma) {
        return false;
    }
    const comma = define.key_of(rt, ",");
    assert(value_module.is_string(comma));
    const actual_comma = try operators.add(rt, actual, comma);
    if (operators.strictly_equal(rt, actual_comma, expected)) {
        return true;
    }
    const expected_comma = try operators.add(rt, expected, comma);
    return operators.strictly_equal(rt, actual, expected_comma);
}

//
// Returns the element of a value at a numeric index, as reading it in JavaScript does:
// through a getter or the prototype chain when there is one, a one-code-unit string for a
// string input, and undefined for a hole.
//
pub fn element_of(rt: *Runtime, target: Value, index: f64) Thrown!Value {
    const key = object.key_from_number(rt, index);
    assert(object.is_property_key(key));
    const element = try conversions.get_value_property(rt, target, key);
    assert(element != value_module.empty_value);
    return element;
}

//
// Walks the trace back from the final level and builds the diff array node builds: pairs in
// reverse order, reading the lengths again first as node's backtrack does, then reading
// elements as it reaches them. An unchanged line under the comma check takes the expected
// line as its value when the actual line does not end with a comma, without reading the
// expected line when it does.
//
pub fn backtrack_myers(
    rt: *Runtime,
    input: *const MyersInput,
    trace: *const Trace,
    final_level: u64,
) Thrown!Value {
    assert(final_level <= 2147483647);
    assert(trace.bands.items.len == final_level * final_level);
    const actual_length_value = try length_value_of(rt, input.actual);
    const expected_length_value = try length_value_of(rt, input.expected);
    const max_value = try operators.add(rt, actual_length_value, expected_length_value);
    if (value_module.is_bigint(max_value)) {
        return operators.throw_mixed_bigint(rt);
    }
    const max_number = try conversions.to_number(rt, max_value);
    var x = try numeric_length(rt, actual_length_value);
    var y = try numeric_length(rt, expected_length_value);
    const result = array.create_array(rt, 0);
    assert(value_module.is_object(result));
    var level = final_level + 1;
    while (level > 0) {
        level -= 1;
        const level_number = @as(f64, @floatFromInt(level));
        const diagonal = x - y;
        const offset = diagonal + max_number;
        var previous_diagonal: f64 = undefined;
        if (diagonal == -level_number) {
            previous_diagonal = diagonal + 1;
        } else if (diagonal != level_number) {
            const previous_offset = trace_read(trace, level, offset - 1);
            const next_offset = trace_read(trace, level, offset + 1);
            if (previous_offset < next_offset) {
                previous_diagonal = diagonal + 1;
            } else {
                previous_diagonal = diagonal - 1;
            }
        } else {
            previous_diagonal = diagonal - 1;
        }
        const previous_x = trace_read(trace, level, previous_diagonal + max_number);
        const previous_y = previous_x - previous_diagonal;
        while (true) {
            if (!(x > previous_x)) {
                break;
            }
            if (!(y > previous_y)) {
                break;
            }
            const actual_item = try element_of(rt, input.actual, x - 1);
            var value = actual_item;
            if (input.check_comma) {
                if (!try ends_with_comma(rt, actual_item)) {
                    value = try element_of(rt, input.expected, y - 1);
                }
            }
            push_pair(rt, result, 0, value);
            x -= 1;
            y -= 1;
        }
        if (level > 0) {
            if (x > previous_x) {
                x -= 1;
                const value = try element_of(rt, input.actual, x);
                push_pair(rt, result, 1, value);
            } else {
                y -= 1;
                const value = try element_of(rt, input.expected, y);
                push_pair(rt, result, -1, value);
            }
        }
        assert(level <= final_level);
    }
    return result;
}

//
// Returns whether a value's text ends with a comma, as node's
// StringPrototypeEndsWith(actualItem, ',') answers: null and undefined throw the TypeError
// that method throws, and every other value converts to a string first, which throws for a
// Symbol and runs an object's toString.
//
pub fn ends_with_comma(rt: *Runtime, value: Value) Thrown!bool {
    if (value_module.is_nullish(value)) {
        return errors.throw_type_error(
            rt,
            "String.prototype.endsWith called on null or undefined",
        );
    }
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    const length = string.length_of(text);
    if (length == 0) {
        return false;
    }
    const units = string.units_of(rt, text);
    assert(string.units_length(units) == length);
    return string.unit_at(units, length - 1) == ',';
}

//
// Appends an [operation, value] pair to a diff array being built. The pair and the value
// are held in locals while the append allocates, so the collector's stack scan keeps them.
//
pub fn push_pair(rt: *Runtime, result: Value, operation: i32, value: Value) void {
    assert(value_module.is_object(result));
    assert(operation >= -1);
    assert(operation <= 1);
    const pair = array.create_array_from(rt, &.{
        value_module.from_number(@floatFromInt(operation)),
        value,
    });
    assert(value_module.is_object(pair));
    array.append(rt, result, pair);
}

//
// One printed diff: the message text and whether a run of unchanged lines was collapsed
// into an ellipsis, which printMyersDiff returns as an object holding both.
//
pub const PrintedDiff = struct {
    //
    // The message, starting with a newline.
    //
    message: Value,

    //
    // Whether unchanged lines were skipped behind an ellipsis.
    //
    skipped: bool,
};

//
// The operation and value of one diff entry, read by destructuring the entry as node does.
//
pub const EntryParts = struct {
    //
    // The entry's operation, at index 0.
    //
    operation: Value,

    //
    // The entry's value, at index 1.
    //
    value: Value,
};

//
// Prints a diff as node's printMyersDiff does and returns an object holding the message and
// whether unchanged lines were skipped. The diff is walked backwards, its length read again
// at every entry, and the colors object's properties are read as each line is written, so
// getters and changed colors take effect in node's order. The operator argument changes how
// an inserted line is marked only when it is the string partialDeepStrictEqual.
//
pub fn print_myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const colors = define.slots_of(call.callee)[myers_slot_colors];
    assert(value_module.is_object(colors));
    const printed = try build_myers_message(rt, colors, argument(call, 0), argument(call, 1));
    assert(value_module.is_string(printed.message));
    const result = object.create_plain_object(rt);
    assert(value_module.is_object(result));
    define.define_value(rt, result, "message", printed.message, attribute.default_data);
    const skipped = value_module.from_boolean(printed.skipped);
    define.define_value(rt, result, "skipped", skipped, attribute.default_data);
    return constructed_result(rt, call, result);
}

//
// Prints a diff as node's printSimpleMyersDiff does: the values in display order, each
// wrapped in the color of its operation, after a newline. The diff is walked backwards and
// the colors object's properties are read as each value is written.
//
pub fn print_simple_myers_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const colors = define.slots_of(call.callee)[myers_slot_colors];
    assert(value_module.is_object(colors));
    const message = try build_simple_message(rt, colors, argument(call, 0));
    assert(value_module.is_string(message));
    return constructed_result(rt, call, message);
}

//
// Builds the message printSimpleMyersDiff returns from a diff and the colors object,
// walking the diff backwards from its last entry. The length is read once, each entry is
// destructured, white is read before the operation chooses green or red in its place, and
// each template part converts to a string in the order node writes it, so a Symbol value or
// color throws where node throws.
//
pub fn build_simple_message(rt: *Runtime, colors: Value, diff: Value) Thrown!Value {
    assert(value_module.is_object(colors));
    var list: UnitList = .empty;
    const gpa = runtime_state.system_allocator(rt);
    errdefer list.deinit(gpa);

    var index = try diff_length(rt, diff) - 1;
    while (index >= 0) : (index -= 1) {
        const entry = try element_of(rt, diff, index);
        const parts = try entry_parts(rt, entry);
        var color = try object.get_property(rt, colors, define.key_of(rt, "white"));
        if (is_operation(parts.operation, 1)) {
            color = try object.get_property(rt, colors, define.key_of(rt, "green"));
        } else if (is_operation(parts.operation, -1)) {
            color = try object.get_property(rt, colors, define.key_of(rt, "red"));
        }
        try append_template_value(rt, &list, color);
        try append_template_value(rt, &list, parts.value);
        try append_color(rt, colors, "white", &list);
        assert(index >= 0);
    }
    return finish_message(rt, &list);
}

//
// Builds the message and skipped flag printMyersDiff returns from a diff, the colors object
// and the operator. The diff is walked backwards; at every entry its length is read again
// and the previous entry's operation is read when there is one, as node does. A run of
// unchanged lines longer than the collapse count is shortened when the run ends, with the
// lines node keeps and an ellipsis when the run is long enough to skip some, and the
// message's trailing white space is trimmed before the leading newline is added.
//
pub fn build_myers_message(
    rt: *Runtime,
    colors: Value,
    diff: Value,
    operator: Value,
) Thrown!PrintedDiff {
    assert(value_module.is_object(colors));
    var list: UnitList = .empty;
    const gpa = runtime_state.system_allocator(rt);
    errdefer list.deinit(gpa);

    var skipped = false;
    var nop_count: u64 = 0;
    var index = try diff_length(rt, diff) - 1;
    while (index >= 0) : (index -= 1) {
        const entry = try element_of(rt, diff, index);
        const parts = try entry_parts(rt, entry);
        var previous_operation: ?Value = null;
        if (index < try diff_length(rt, diff) - 1) {
            previous_operation = try operation_at(rt, diff, index + 1);
        }
        if (previous_operation) |previous| {
            if (is_operation(previous, 0)) {
                if (!is_operation(parts.operation, 0)) {
                    if (nop_count == nop_lines_to_collapse + 1) {
                        try append_color(rt, colors, "white", &list);
                        try append_ascii_text(rt, &list, "  ");
                        try append_template_value(rt, &list, try value_at(rt, diff, index + 1));
                        try append_ascii_text(rt, &list, "\n");
                    } else if (nop_count == nop_lines_to_collapse + 2) {
                        try append_color(rt, colors, "white", &list);
                        try append_ascii_text(rt, &list, "  ");
                        try append_template_value(rt, &list, try value_at(rt, diff, index + 2));
                        try append_ascii_text(rt, &list, "\n");
                        try append_color(rt, colors, "white", &list);
                        try append_ascii_text(rt, &list, "  ");
                        try append_template_value(rt, &list, try value_at(rt, diff, index + 1));
                        try append_ascii_text(rt, &list, "\n");
                    } else if (nop_count >= nop_lines_to_collapse + 3) {
                        try append_color(rt, colors, "blue", &list);
                        try append_ascii_text(rt, &list, "...");
                        try append_color(rt, colors, "white", &list);
                        try append_ascii_text(rt, &list, "\n");
                        try append_color(rt, colors, "white", &list);
                        try append_ascii_text(rt, &list, "  ");
                        try append_template_value(rt, &list, try value_at(rt, diff, index + 1));
                        try append_ascii_text(rt, &list, "\n");
                        skipped = true;
                    }
                    nop_count = 0;
                }
            }
        }
        if (is_operation(parts.operation, 1)) {
            if (is_partial_operator(rt, operator)) {
                try append_color(rt, colors, "gray", &list);
                const has_colors = try object.get_property(
                    rt,
                    colors,
                    define.key_of(rt, "hasColors"),
                );
                if (conversions.to_boolean(has_colors)) {
                    try append_ascii_text(rt, &list, " ");
                } else {
                    try append_ascii_text(rt, &list, "+");
                }
                try append_ascii_text(rt, &list, " ");
                try append_template_value(rt, &list, parts.value);
                try append_color(rt, colors, "white", &list);
                try append_ascii_text(rt, &list, "\n");
            } else {
                try append_color(rt, colors, "green", &list);
                try append_ascii_text(rt, &list, "+");
                try append_color(rt, colors, "white", &list);
                try append_ascii_text(rt, &list, " ");
                try append_template_value(rt, &list, parts.value);
                try append_ascii_text(rt, &list, "\n");
            }
        } else if (is_operation(parts.operation, -1)) {
            try append_color(rt, colors, "red", &list);
            try append_ascii_text(rt, &list, "-");
            try append_color(rt, colors, "white", &list);
            try append_ascii_text(rt, &list, " ");
            try append_template_value(rt, &list, parts.value);
            try append_ascii_text(rt, &list, "\n");
        } else if (is_operation(parts.operation, 0)) {
            if (nop_count < nop_lines_to_collapse) {
                try append_color(rt, colors, "white", &list);
                try append_ascii_text(rt, &list, "  ");
                try append_template_value(rt, &list, parts.value);
                try append_ascii_text(rt, &list, "\n");
            }
            nop_count += 1;
        }
        assert(index >= 0);
    }
    trim_end_units(&list);
    const message = try finish_message(rt, &list);
    assert(value_module.is_string(message));
    return .{
        .message = message,
        .skipped = skipped,
    };
}

//
// Returns the number a diff's length reads as, as node's diff.length - 1 arithmetic reads
// it: through a getter when there is one, throwing for null and undefined, and throwing the
// mixed-types TypeError for a BigInt length.
//
pub fn diff_length(rt: *Runtime, diff: Value) Thrown!f64 {
    const length_value = try length_value_of(rt, diff);
    const length = try numeric_length(rt, length_value);
    assert(length_value != value_module.empty_value);
    return length;
}

//
// Returns the operation and value of a diff entry by destructuring it as node does: index 0
// read before index 1, a primitive entry read through its wrapper, and a null or undefined
// entry throwing the TypeError destructuring it throws.
//
pub fn entry_parts(rt: *Runtime, entry: Value) Thrown!EntryParts {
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
    assert(operation != value_module.empty_value);
    assert(value != value_module.empty_value);
    return .{
        .operation = operation,
        .value = value,
    };
}

//
// Returns the operation of the diff entry at an index, reading the entry and then its index
// 0 as node's diff[diffIdx + 1][0] does, which throws for a null or undefined entry.
//
pub fn operation_at(rt: *Runtime, diff: Value, index: f64) Thrown!Value {
    const entry = try element_of(rt, diff, index);
    const operation = try conversions.get_value_property(rt, entry, object.index_key(0));
    assert(operation != value_module.empty_value);
    return operation;
}

//
// Returns the value of the diff entry at an index, reading the entry and then its index 1
// as node's diff[diffIdx + 1][1] does, which throws for a null or undefined entry.
//
pub fn value_at(rt: *Runtime, diff: Value, index: f64) Thrown!Value {
    const entry = try element_of(rt, diff, index);
    const value = try conversions.get_value_property(rt, entry, object.index_key(1));
    assert(value != value_module.empty_value);
    return value;
}

//
// Returns whether an operation value is the given operation, as node's strict equality with
// -1, 0 or 1 answers: only the number itself matches, so a string operation matches none.
//
pub fn is_operation(operation: Value, expected: i32) bool {
    assert(expected >= -1);
    assert(expected <= 1);
    if (!value_module.is_number(operation)) {
        return false;
    }
    return value_module.to_number_unchecked(operation) == @as(f64, @floatFromInt(expected));
}

//
// Returns whether the operator argument is the string partialDeepStrictEqual, the one
// operator printMyersDiff marks inserted lines differently for.
//
pub fn is_partial_operator(rt: *Runtime, operator: Value) bool {
    if (!value_module.is_string(operator)) {
        return false;
    }
    if (string.length_of(operator) != "partialDeepStrictEqual".len) {
        return false;
    }
    return string.equals_latin1(rt, operator, "partialDeepStrictEqual");
}

//
// Appends a color from the colors object to a message being built: the property is read at
// the point node reads it in its template, then converted to a string and appended, which
// throws for a Symbol color and runs an object's toString.
//
pub fn append_color(
    rt: *Runtime,
    colors: Value,
    name: []const u8,
    list: *UnitList,
) Thrown!void {
    assert(value_module.is_object(colors));
    assert(name.len > 0);
    const color = try object.get_property(rt, colors, define.key_of(rt, name));
    try append_template_value(rt, list, color);
}

//
// Appends a template substitution to a message being built: the value converts to a string
// as a template literal converts it, which throws for a Symbol and runs an object's
// toString, and its code units are appended whole, lone surrogates included. A message
// growing past the longest string throws the RangeError string concatenation throws.
//
pub fn append_template_value(rt: *Runtime, list: *UnitList, value: Value) Thrown!void {
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    if (list.items.len + string.length_of(text) > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    const units = string_methods.copy_units(rt, text);
    const gpa = runtime_state.system_allocator(rt);
    defer gpa.free(units);

    string_methods.append_units(rt, list, units);
    assert(list.items.len <= string.length_max);
}

//
// Appends ASCII text from a template literal to a message being built, throwing the
// RangeError string concatenation throws when the message would pass the longest string.
//
pub fn append_ascii_text(rt: *Runtime, list: *UnitList, text: []const u8) Thrown!void {
    assert(text.len > 0);
    if (list.items.len + text.len > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    string_methods.append_ascii(rt, list, text);
    assert(list.items.len <= string.length_max);
}

//
// Removes trailing white space and line terminators from a message being built, as
// String.prototype.trimEnd removes them, over the same set of code units.
//
pub fn trim_end_units(list: *UnitList) void {
    while (list.items.len > 0) {
        const last = list.items[list.items.len - 1];
        if (!string_methods.is_trimmed(last)) {
            break;
        }
        _ = list.pop();
    }
    if (list.items.len > 0) {
        assert(!string_methods.is_trimmed(list.items[list.items.len - 1]));
    }
}

//
// Finishes a message being built by putting the leading newline node puts before it and
// making the string, freeing the list. A message already at the longest string throws the
// RangeError adding the newline throws, and the list stays the caller's to free.
//
pub fn finish_message(rt: *Runtime, list: *UnitList) Thrown!Value {
    if (list.items.len + 1 > string.length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    const gpa = runtime_state.system_allocator(rt);
    list.insert(gpa, 0, '\n') catch {
        string_methods.out_of_memory(rt);
    };
    const message = string_methods.finish(rt, list);
    assert(value_module.is_string(message));
    assert(string.length_of(message) >= 1);
    return message;
}

//
// Computes node's util.diff of actual and expected: an empty array when they are strictly
// equal, without validating either; otherwise each input validated in turn, actual first,
// by the dependency's validators so their errors keep node's messages and codes, then the
// Myers diff of the two reversed in place into display order. Two empty inputs reach the
// reversal with the undefined myersDiff returns for them and throw there, as node does.
//
pub fn util_diff_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const actual = argument(call, 0);
    const expected = argument(call, 1);
    if (operators.strictly_equal(rt, actual, expected)) {
        const empty = array.create_array(rt, 0);
        assert(value_module.is_object(empty));
        return constructed_result(rt, call, empty);
    }
    const validate_string = define.slots_of(call.callee)[diff_slot_validate_string];
    const validate_string_array = define.slots_of(call.callee)[diff_slot_validate_string_array];
    const myers_diff = define.slots_of(call.callee)[diff_slot_myers_diff];
    assert(value_module.is_object(validate_string));
    assert(value_module.is_object(validate_string_array));
    assert(value_module.is_object(myers_diff));
    try validate_input(rt, validate_string, validate_string_array, actual, "actual");
    try validate_input(rt, validate_string, validate_string_array, expected, "expected");
    const result = try function.call(rt, myers_diff, undefined_value, &.{ actual, expected });
    const reversed = try reverse_result(rt, result);
    assert(value_module.is_object(reversed));
    return constructed_result(rt, call, reversed);
}

//
// Validates one util.diff input as node's validateInput does: an array goes to
// validateStringArray and anything else to validateString, each called with the value and
// its argument name, so the error a bad input throws is the dependency's own.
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
    if (try is_array_or_throw(rt, value)) {
        _ = try function.call(
            rt,
            validate_string_array,
            undefined_value,
            &.{ value, name_value },
        );
        return;
    }
    _ = try function.call(rt, validate_string, undefined_value, &.{ value, name_value });
}

//
// Returns whether a value is an array, as Array.isArray answers: through proxies to their
// target, and throwing the TypeError Array.isArray throws for a revoked proxy.
//
pub fn is_array_or_throw(rt: *Runtime, value: Value) Thrown!bool {
    var current = value;
    while (object_layout.is_class(current, .proxy)) {
        const target = proxy.target_of(current);
        if (target == value_module.null_value) {
            return errors.throw_type_error(
                rt,
                "Cannot perform 'IsArray' on a proxy that has been revoked",
            );
        }
        assert(value_module.is_object(target));
        current = target;
    }
    return object_layout.is_class(current, .array);
}

//
// Reverses a diff array in place and returns it, as node's ArrayPrototypeReverse does:
// null and undefined throw the TypeError converting them to an object throws, the length is
// read once, and entries swap through property reads, writes and deletes, so holes stay
// holes. The array myersDiff returns is dense, so the swaps are plain element moves there.
//
pub fn reverse_result(rt: *Runtime, result: Value) Thrown!Value {
    if (value_module.is_nullish(result)) {
        return errors.throw_type_error(
            rt,
            "Cannot convert undefined or null to object",
        );
    }
    const target = try conversions.to_object(rt, result);
    assert(value_module.is_object(target));
    const length = try conversions.length_of_array_like(rt, target);
    assert(length >= 0);
    var lower: f64 = 0;
    const middle = @floor(length / 2);
    while (lower < middle) : (lower += 1) {
        const upper = length - lower - 1;
        const lower_key = object.key_from_number(rt, lower);
        const upper_key = object.key_from_number(rt, upper);
        const lower_exists = try object.has_property(rt, target, lower_key);
        var lower_value = undefined_value;
        if (lower_exists) {
            lower_value = try object.get(rt, target, lower_key, target);
        }
        const upper_exists = try object.has_property(rt, target, upper_key);
        var upper_value = undefined_value;
        if (upper_exists) {
            upper_value = try object.get(rt, target, upper_key, target);
        }
        if (upper_exists) {
            try object.set_property(rt, target, lower_key, upper_value);
        } else if (lower_exists) {
            try delete_at_or_throw(rt, target, lower_key);
        }
        if (lower_exists) {
            try object.set_property(rt, target, upper_key, lower_value);
        } else if (upper_exists) {
            try delete_at_or_throw(rt, target, upper_key);
        }
        assert(lower < middle);
    }
    return target;
}

//
// Deletes a property of an object being reversed, throwing the TypeError a failed delete
// throws in strict code.
//
pub fn delete_at_or_throw(rt: *Runtime, target: Value, key: Value) Thrown!void {
    assert(value_module.is_object(target));
    assert(object.is_property_key(key));
    if (!try object.delete(rt, target, key)) {
        return errors.throw_type_error_key(
            rt,
            "Cannot delete property '",
            key,
            "' of object",
        );
    }
}

test {
    _ = @import("node-diff.test.zig");
}

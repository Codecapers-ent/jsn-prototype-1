//
// Tests node-diff.zig: the Myers diff, its printing and util.diff against the behaviour of
// node's internal/assert/myers_diff and internal/util/diff modules, with the dependency
// values made by hand as the module table gives them: a colors object whose properties the
// tests change, an ERR_OUT_OF_RANGE constructor recording its arguments, and validators
// recording their calls and throwing as node's do.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_diff = @import("node-diff.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const string_methods = @import("string-methods.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const Outcome = test_runtime.Outcome;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// A ProgramInfo followed by its module records, as the linker lays them out, for a program
// of `count` modules.
//
fn Program(comptime count: usize) type {
    return extern struct {
        program: ProgramInfo,
        modules: [count]ModuleInfo,
    };
}

//
// Returns an export record for `name` bound to program cell `slot`.
//
fn export_record(name: []const u8, slot: u64) ExportInfo {
    return .{
        .name_address = @intFromPtr(name.ptr),
        .name_length = name.len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = slot,
    };
}

//
// Returns a module record for the module at `path`, with the export records and requested
// module indexes given, which must outlive the test.
//
fn module_info(path: []const u8, exports: []const ExportInfo, requested: []const u64) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = @intFromPtr(requested.ptr),
        .requested_module_count = requested.len,
        .environment_cell_address = 0,
        .exports_address = @intFromPtr(exports.ptr),
        .export_count = exports.len,
    };
}

//
// Points the runtime at `program` and its global cells and makes its module records. The
// caller deinits the module records before the runtime.
//
fn install_program(rt: *Runtime, program: *ProgramInfo, globals: []u64) void {
    program.globals_address = @intFromPtr(globals.ptr);
    program.globals_count = globals.len;
    rt.program = program;
    module_records.init_module_records(rt);
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Sets property `name` of `target` to `value`, as an assignment does.
//
fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return test_runtime.number(value);
}

//
// Returns an array holding the given values.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

//
// Returns an array holding the given texts as strings.
//
fn array_of_texts(rt: *Runtime, texts: []const []const u8) Value {
    const made = array.create_array(rt, texts.len);
    for (texts) |item| {
        array.append(rt, made, text(rt, item));
    }
    return made;
}

//
// Returns an array-like object with the given length and indexed texts.
//
fn array_like(rt: *Runtime, length: Value, texts: []const []const u8) Value {
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, "length", length, attribute.default_data);
    for (texts, 0..) |item, index| {
        const key = object.index_key(@intCast(index));
        object.define_property_with_attributes(
            rt,
            made,
            key,
            text(rt, item),
            attribute.default_data,
        );
    }
    return made;
}

//
// Makes the colors object node:internal/util/colors exports, with every color empty and
// hasColors false, for a test to change as node's callers can.
//
fn make_colors(rt: *Runtime) Value {
    const colors = object.create_plain_object(rt);
    const names = [_][]const u8{
        "blue", "green", "white", "yellow", "red", "gray", "clear", "reset",
    };
    for (names) |name| {
        define.define_value(rt, colors, name, text(rt, ""), attribute.default_data);
    }
    define.define_value(rt, colors, "hasColors", value_module.false_value, attribute.default_data);
    return colors;
}

//
// Makes the error object the mock ERR_OUT_OF_RANGE constructor returns, holding its name,
// code and the arguments it was constructed with.
//
fn out_of_range_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, "name", text(rt, "RangeError"), attribute.default_data);
    define.define_value(rt, made, "code", text(rt, "ERR_OUT_OF_RANGE"), attribute.default_data);
    define.define_value(rt, made, "arg0", define.argument(call, 0), attribute.default_data);
    define.define_value(rt, made, "arg1", define.argument(call, 1), attribute.default_data);
    define.define_value(rt, made, "arg2", define.argument(call, 2), attribute.default_data);
    return made;
}

//
// Makes a mock ERR_OUT_OF_RANGE constructor recording its arguments on the error it makes.
//
fn make_out_of_range(rt: *Runtime) Value {
    const prototype = object.create_plain_object(rt);
    return define.create_constructor(rt, out_of_range_body, "ERR_OUT_OF_RANGE", 3, prototype, 0);
}

//
// Records a validator call in the log array in the callee's first slot and throws the
// ERR_INVALID_ARG_TYPE error node's validators throw when the value is not a string.
//
fn validate_string_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const log = define.slots_of(call.callee)[0];
    array.append(rt, log, define.argument(call, 1));
    if (value_module.is_string(define.argument(call, 0))) {
        return undefined_value;
    }
    return throw_invalid_argument(rt, define.argument(call, 1));
}

//
// Records a validator call in the log array in the callee's first slot and throws the
// ERR_INVALID_ARG_TYPE error node's validateStringArray throws, naming the first element
// that is not a string as name[index].
//
fn validate_string_array_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const log = define.slots_of(call.callee)[0];
    array.append(rt, log, define.argument(call, 1));
    const value = define.argument(call, 0);
    const length_value = try object.get_property(rt, value, define.key_of(rt, "length"));
    const length: u64 = @intFromFloat(value_module.to_number_unchecked(length_value));
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const element = try object.get(rt, value, object.index_key(@intCast(index)), value);
        if (!value_module.is_string(element)) {
            var message: std.ArrayList(u8) = .empty;
            const gpa = runtime_state.system_allocator(rt);
            defer message.deinit(gpa);
            const name = define.argument(call, 1);
            const units = string.units_of(rt, name);
            var position: usize = 0;
            while (position < string.units_length(units)) : (position += 1) {
                const unit = string.unit_at(units, position);
                message.append(gpa, @intCast(unit)) catch unreachable;
            }
            message.append(gpa, '[') catch unreachable;
            var digits: [20]u8 = undefined;
            const written = std.fmt.bufPrint(&digits, "{d}", .{index}) catch unreachable;
            message.appendSlice(gpa, written) catch unreachable;
            message.append(gpa, ']') catch unreachable;
            return throw_invalid_argument(rt, text(rt, message.items));
        }
    }
    return undefined_value;
}

//
// Throws an error object with node's ERR_INVALID_ARG_TYPE code and the argument name it
// names, for the mock validators.
//
fn throw_invalid_argument(rt: *Runtime, name: Value) runtime_state.Thrown {
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, "name", text(rt, "TypeError"), attribute.default_data);
    define.define_value(rt, made, "code", text(rt, "ERR_INVALID_ARG_TYPE"), attribute.default_data);
    define.define_value(rt, made, "argName", name, attribute.default_data);
    return runtime_state.throw_value(rt, made);
}

//
// Makes mock validateString and validateStringArray functions recording their argument
// names in the given log array.
//
fn make_validators(rt: *Runtime, log: Value) [2]Value {
    const validate_string = define.create_function(
        rt,
        validate_string_body,
        define.key_of(rt, "validateString"),
        2,
    );
    define.slots_of(validate_string)[0] = log;
    const validate_string_array = define.create_function(
        rt,
        validate_string_array_body,
        define.key_of(rt, "validateStringArray"),
        2,
    );
    define.slots_of(validate_string_array)[0] = log;
    return .{ validate_string, validate_string_array };
}

//
// Makes the three myers_diff functions over fresh dependency values and returns them in
// export order. The colors object is returned through the pointer for a test to change.
//
fn make_myers_functions(rt: *Runtime, colors_out: *Value) [3]Value {
    const colors = make_colors(rt);
    colors_out.* = colors;
    const out_of_range = make_out_of_range(rt);
    return .{
        node_diff.make_function(
            rt,
            node_diff.myers_diff_body,
            "myersDiff",
            2,
            colors,
            out_of_range,
        ),
        node_diff.make_function(
            rt,
            node_diff.print_myers_diff_body,
            "printMyersDiff",
            2,
            colors,
            out_of_range,
        ),
        node_diff.make_function(
            rt,
            node_diff.print_simple_myers_diff_body,
            "printSimpleMyersDiff",
            1,
            colors,
            out_of_range,
        ),
    };
}

//
// Calls a function with undefined this and returns the outcome.
//
fn call_function(rt: *Runtime, callee: Value, arguments: []const Value) Outcome {
    return test_runtime.outcome_of(rt, function.call(rt, callee, undefined_value, arguments));
}

//
// Turns a result that is not a value into an Outcome, taking the pending exception when
// one was thrown and undefined as the value otherwise.
//
fn outcome_of_result(rt: *Runtime, result: anytype) Outcome {
    _ = result catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return .{
            .thrown = thrown,
        };
    };
    return .{
        .value = undefined_value,
    };
}

//
// Checks that a value is a diff array holding exactly the expected pairs.
//
fn expect_diff(
    rt: *Runtime,
    result: Value,
    operations: []const f64,
    texts: []const ?[]const u8,
) !void {
    try testing.expect(object.is_array(result));
    try testing.expectEqual(@as(u64, operations.len), array.length_of(result));
    try testing.expectEqual(operations.len, texts.len);
    for (operations, texts, 0..) |operation_wanted, text_wanted, index| {
        const entry = try object.get(rt, result, object.index_key(@intCast(index)), result);
        try testing.expect(object.is_array(entry));
        try testing.expectEqual(@as(u64, 2), array.length_of(entry));
        const operation = try object.get(rt, entry, object.index_key(0), entry);
        try testing.expectEqual(operation_wanted, value_module.to_number_unchecked(operation));
        const value = try object.get(rt, entry, object.index_key(1), entry);
        if (text_wanted) |item| {
            try testing.expect(string.equals_latin1(rt, value, item));
        } else {
            try testing.expectEqual(undefined_value, value);
        }
    }
}

//
// Checks that an outcome threw an error object with the given name and code.
//
fn expect_thrown_code(rt: *Runtime, outcome: Outcome, name: []const u8, code: []const u8) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try testing.expect(string.equals_latin1(rt, try property(rt, thrown, "name"), name));
            try testing.expect(string.equals_latin1(rt, try property(rt, thrown, "code"), code));
        },
    }
}

//
// Checks that an outcome threw an error whose name is the given name and whose message
// holds the given text.
//
fn expect_thrown_message(
    rt: *Runtime,
    outcome: Outcome,
    name: []const u8,
    message_part: []const u8,
) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try testing.expect(string.equals_latin1(rt, try property(rt, thrown, "name"), name));
            const message = try property(rt, thrown, "message");
            try testing.expect(value_module.is_string(message));
            const units = string.units_of(rt, message);
            var found = false;
            if (units.latin1) |bytes| {
                found = std.mem.indexOf(u8, bytes, message_part) != null;
            }
            try testing.expect(found);
        },
    }
}

test "evaluate_myers_diff fills the three exports from its dependencies" {
    //
    // The module's dependencies are node:internal/errors first and
    // node:internal/util/colors second; its exports are the three functions with node's
    // names and lengths, each a constructor with a prototype object as a function
    // declaration gets.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const colors = make_colors(rt);
    const out_of_range = make_out_of_range(rt);
    const errors_exports = [_]ExportInfo{export_record("ERR_OUT_OF_RANGE", 0)};
    const colors_exports = [_]ExportInfo{export_record("default", 1)};
    const myers_exports = [_]ExportInfo{
        export_record("myersDiff", 2),
        export_record("printMyersDiff", 3),
        export_record("printSimpleMyersDiff", 4),
    };
    const requested = [_]u64{ 0, 1 };
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:internal/errors", &errors_exports, &.{}),
            module_info("node:internal/util/colors", &colors_exports, &.{}),
            module_info("node:internal/assert/myers_diff", &myers_exports, &requested),
        },
    };
    var globals = [_]u64{ out_of_range, colors } ++ [_]u64{value_module.empty_value} ** 3;
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    try node_diff.evaluate_myers_diff(rt, 2);
    const names = [_][]const u8{ "myersDiff", "printMyersDiff", "printSimpleMyersDiff" };
    const lengths = [_]f64{ 2, 2, 1 };
    for (names, lengths, 0..) |name, length, index| {
        const made = globals[2 + index];
        try testing.expect(object.is_callable(made));
        try testing.expect(object.is_constructor(made));
        try testing.expect(string.equals_latin1(rt, try property(rt, made, "name"), name));
        const length_value = try property(rt, made, "length");
        try testing.expectEqual(length, value_module.to_number_unchecked(length_value));
        const prototype = try property(rt, made, "prototype");
        try testing.expect(value_module.is_object(prototype));
        try testing.expectEqual(made, try property(rt, prototype, "constructor"));
    }
    const actual = array_of_texts(rt, &.{ "a", "b" });
    const expected = array_of_texts(rt, &.{ "a", "c" });
    const outcome = call_function(rt, globals[2], &.{ actual, expected });
    try expect_diff(rt, outcome.value, &.{ -1, 1, 0 }, &.{ "c", "b", "a" });
}

test "evaluate_util_diff fills the diff export from its dependencies" {
    //
    // The module's dependencies are node:internal/errors first and
    // node:internal/assert/myers_diff second; its one export is diff, with node's name and
    // length, computing the display-order diff through the myersDiff it was given.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const log = array.create_array(rt, 0);
    const validators = make_validators(rt, log);
    var colors: Value = undefined;
    const myers_functions = make_myers_functions(rt, &colors);
    const errors_exports = [_]ExportInfo{
        export_record("validateString", 0),
        export_record("validateStringArray", 1),
    };
    const myers_exports = [_]ExportInfo{export_record("myersDiff", 2)};
    const diff_exports = [_]ExportInfo{export_record("diff", 3)};
    const requested = [_]u64{ 0, 1 };
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:internal/errors", &errors_exports, &.{}),
            module_info("node:internal/assert/myers_diff", &myers_exports, &.{}),
            module_info("node:internal/util/diff", &diff_exports, &requested),
        },
    };
    var globals = [_]u64{
        validators[0],
        validators[1],
        myers_functions[0],
        value_module.empty_value,
    };
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    try node_diff.evaluate_util_diff(rt, 2);
    const diff = globals[3];
    try testing.expect(string.equals_latin1(rt, try property(rt, diff, "name"), "diff"));
    const length_value = try property(rt, diff, "length");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(length_value));
    const outcome = call_function(rt, diff, &.{ text(rt, "abc"), text(rt, "adc") });
    try expect_diff(rt, outcome.value, &.{ 0, 1, -1, 0 }, &.{ "a", "b", "d", "c" });
}

test "myersDiff diffs arrays, strings and array-like values in reverse order" {
    //
    // The pairs come back last line first, operation 1 for a line only in actual and -1 for
    // a line only in expected, over arrays of lines, over strings code unit by code unit,
    // and over a plain object with a length and indexed properties. Holes read as
    // undefined and count as equal to each other.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "a", "b", "c" }),
        array_of_texts(rt, &.{ "a", "x", "c", "d" }),
    });
    try expect_diff(rt, outcome.value, &.{ -1, 0, -1, 1, 0 }, &.{ "d", "c", "x", "b", "a" });

    outcome = call_function(rt, myers_diff, &.{ text(rt, "kitten"), text(rt, "sitting") });
    try testing.expect(object.is_array(outcome.value));
    try testing.expect(array.length_of(outcome.value) > 0);

    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, number(2), &.{ "a", "b" }),
        array_like(rt, number(1), &.{"a"}),
    });
    try expect_diff(rt, outcome.value, &.{ 1, 0 }, &.{ "b", "a" });

    const holes_actual = array.create_array(rt, 2);
    array.append(rt, holes_actual, undefined_value);
    array.append(rt, holes_actual, undefined_value);
    const holes_expected = array.create_array(rt, 1);
    array.append(rt, holes_expected, undefined_value);
    outcome = call_function(rt, myers_diff, &.{ holes_actual, holes_expected });
    try expect_diff(rt, outcome.value, &.{ 1, 0 }, &.{ null, null });

    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{"a"}),
        array_of_texts(rt, &.{}),
    });
    try expect_diff(rt, outcome.value, &.{ 1 }, &.{ "a" });
    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{}),
        array_of_texts(rt, &.{"a"}),
    });
    try expect_diff(rt, outcome.value, &.{ -1 }, &.{ "a" });
}

test "myersDiff returns undefined for empty and non-numeric-length inputs" {
    //
    // Node's search reads past its value array when both inputs are empty and returns
    // undefined, and the same happens when a length does not read as a number the offsets
    // can use, such as a missing length or a string length. A number input has no length,
    // and null throws reading its length.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{}),
        array_of_texts(rt, &.{}),
    });
    try testing.expectEqual(undefined_value, outcome.value);
    outcome = call_function(rt, myers_diff, &.{ text(rt, ""), text(rt, "") });
    try testing.expectEqual(undefined_value, outcome.value);
    outcome = call_function(rt, myers_diff, &.{ number(5), array_of_texts(rt, &.{}) });
    try testing.expectEqual(undefined_value, outcome.value);
    const no_length = object.create_plain_object(rt);
    outcome = call_function(rt, myers_diff, &.{ no_length, no_length });
    try testing.expectEqual(undefined_value, outcome.value);
    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, text(rt, "2"), &.{ "a", "b" }),
        array_like(rt, text(rt, "1"), &.{"a"}),
    });
    try testing.expectEqual(undefined_value, outcome.value);

    outcome = call_function(rt, myers_diff, &.{
        value_module.null_value,
        array_of_texts(rt, &.{}),
    });
    try expect_thrown_message(rt, outcome, "TypeError", "reading 'length'");
    outcome = call_function(rt, myers_diff, &.{
        undefined_value,
        array_of_texts(rt, &.{}),
    });
    try expect_thrown_message(rt, outcome, "TypeError", "reading 'length'");
}

test "myersDiff reads string inputs as UTF-16 code units" {
    //
    // A character outside the basic plane is two code units, and the diff holds each unit
    // as its own one-unit string, as reading a string by index gives in node.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const actual_units = [_]u16{ 'a', 0xD83D, 0xDE00, 'b' };
    const expected_units = [_]u16{ 'a', 0xD83D, 0xDE00, 'c' };
    const actual = string.string_from_utf16(rt, &actual_units);
    const expected = string.string_from_utf16(rt, &expected_units);
    const outcome = call_function(rt, functions[0], &.{ actual, expected });
    const result = outcome.value;
    try testing.expectEqual(@as(u64, 5), array.length_of(result));
    const wanted = [_]u16{ 'c', 'b', 0xDE00, 0xD83D, 'a' };
    const operations = [_]f64{ -1, 1, 0, 0, 0 };
    for (wanted, operations, 0..) |unit, operation, index| {
        const entry = try object.get(rt, result, object.index_key(@intCast(index)), result);
        const entry_operation = try object.get(rt, entry, object.index_key(0), entry);
        try testing.expectEqual(operation, value_module.to_number_unchecked(entry_operation));
        const value = try object.get(rt, entry, object.index_key(1), entry);
        try testing.expectEqual(@as(u32, 1), string.length_of(value));
        const units = string.units_of(rt, value);
        try testing.expectEqual(unit, string.unit_at(units, 0));
    }
}

test "myersDiff counts a trailing comma alone as equal when asked" {
    //
    // With the comma check on, lines differing only by a trailing comma are unchanged, and
    // the pair holds the line ending with the comma; with it off, or undefined so it
    // defaults off, they are a deletion and an insertion. A truthy non-boolean turns it on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "a", "b," }),
        array_of_texts(rt, &.{ "a,", "b" }),
        value_module.true_value,
    });
    try expect_diff(rt, outcome.value, &.{ 0, 0 }, &.{ "b,", "a," });

    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{"a"}),
        array_of_texts(rt, &.{"a,"}),
        value_module.false_value,
    });
    try expect_diff(rt, outcome.value, &.{ -1, 1 }, &.{ "a,", "a" });

    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{"a"}),
        array_of_texts(rt, &.{"a,"}),
        undefined_value,
    });
    try expect_diff(rt, outcome.value, &.{ -1, 1 }, &.{ "a,", "a" });

    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{"a"}),
        array_of_texts(rt, &.{"a,"}),
        object.create_plain_object(rt),
    });
    try expect_diff(rt, outcome.value, &.{ 0 }, &.{ "a," });
}

test "myersDiff comma check converts non-string lines as node does" {
    //
    // The comma addition converts its operand: a number line matches its text with a comma,
    // a Symbol line throws converting to a string, and an unchanged undefined line throws
    // in the backtrack's endsWith check on null or undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_of(rt, &.{number(1)}),
        array_of_texts(rt, &.{"1,"}),
        value_module.true_value,
    });
    try expect_diff(rt, outcome.value, &.{ 0 }, &.{ "1," });

    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{text(rt, "s")});
    outcome = call_function(rt, myers_diff, &.{
        array_of(rt, &.{symbol}),
        array_of_texts(rt, &.{"x"}),
        value_module.true_value,
    });
    try expect_thrown_message(rt, outcome, "TypeError", "Symbol");

    outcome = call_function(rt, myers_diff, &.{
        array_of(rt, &.{undefined_value}),
        array_of_texts(rt, &.{"undefined,"}),
        value_module.true_value,
    });
    try expect_thrown_message(rt, outcome, "TypeError", "endsWith called on null or undefined");
}

test "myersDiff throws ERR_OUT_OF_RANGE past the input size limit" {
    //
    // Lengths summing past 2^31 - 1 throw the dependency's ERR_OUT_OF_RANGE constructed
    // with node's name, range and the sum, before any element is read. A negative length
    // sum throws the typed array length RangeError instead.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_like(rt, number(2147483648), &.{}),
        array_like(rt, number(1), &.{}),
    });
    try expect_thrown_code(rt, outcome, "RangeError", "ERR_OUT_OF_RANGE");
    const thrown = outcome.thrown;
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, thrown, "arg0"),
        "myersDiff input size",
    ));
    try testing.expect(string.equals_latin1(rt, try property(rt, thrown, "arg1"), "< 2^31"));
    const received = try property(rt, thrown, "arg2");
    try testing.expectEqual(@as(f64, 2147483649), value_module.to_number_unchecked(received));

    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, number(-1), &.{}),
        array_like(rt, number(0), &.{}),
    });
    try expect_thrown_message(rt, outcome, "RangeError", "Invalid typed array length: -1");

    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, number(-1.5), &.{}),
        array_like(rt, number(0), &.{}),
    });
    try expect_thrown_message(rt, outcome, "RangeError", "Invalid typed array length: -2");
}

test "myersDiff runs length and element getters in node's order" {
    //
    // The lengths are read actual then expected, elements as the search reaches them, the
    // lengths again in the backtrack, and elements again as the backtrack reaches them,
    // with no expected read for an unchanged line when the comma check is off.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const log = array.create_array(rt, 0);
    const actual = getter_object(rt, log, "a", &.{ "x", "y" });
    const expected = getter_object(rt, log, "b", &.{ "x", "z" });
    const outcome = call_function(rt, functions[0], &.{ actual, expected });
    try expect_diff(rt, outcome.value, &.{ -1, 1, 0 }, &.{ "z", "y", "x" });
    const wanted = [_][]const u8{
        "alen", "blen", "a0", "b0", "a1", "b1", "alen", "blen", "b1", "a1", "a0",
    };
    try testing.expectEqual(@as(u64, wanted.len), array.length_of(log));
    for (wanted, 0..) |label, index| {
        const entry = try object.get(rt, log, object.index_key(@intCast(index)), log);
        try testing.expect(string.equals_latin1(rt, entry, label));
    }
}

//
// Records its label in the log array in the callee's first slot and returns the value in
// the third slot, for the getter order test.
//
fn logging_getter_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const slots = define.slots_of(call.callee);
    array.append(rt, slots[0], slots[1]);
    return slots[2];
}

//
// Makes an object whose length and indexed properties are getters recording each read in
// the log under the given prefix: alen, a0, a1 and so on.
//
fn getter_object(rt: *Runtime, log: Value, prefix: []const u8, texts: []const []const u8) Value {
    const made = object.create_plain_object(rt);
    define_logging_getter(
        rt,
        made,
        define.key_of(rt, "length"),
        log,
        text(rt, prefix),
        "len",
        number(@floatFromInt(texts.len)),
    );
    for (texts, 0..) |item, index| {
        var digits: [20]u8 = undefined;
        const label = std.fmt.bufPrint(&digits, "{d}", .{index}) catch unreachable;
        define_logging_getter(
            rt,
            made,
            object.index_key(@intCast(index)),
            log,
            text(rt, prefix),
            label,
            text(rt, item),
        );
    }
    return made;
}

//
// Defines a getter on an object recording prefix and suffix joined in the log and returning
// the given value.
//
fn define_logging_getter(
    rt: *Runtime,
    target: Value,
    key: Value,
    log: Value,
    prefix: Value,
    suffix: []const u8,
    returned: Value,
) void {
    const getter = define.create_function(
        rt,
        logging_getter_body,
        define.key_of(rt, "get"),
        0,
    );
    const label = string.concat(rt, prefix, text(rt, suffix)) catch unreachable;
    define.slots_of(getter)[0] = log;
    define.slots_of(getter)[1] = label;
    define.slots_of(getter)[2] = returned;
    object.define_accessor_with_attributes(
        rt,
        target,
        key,
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

test "myersDiff handles boolean, null and fractional lengths as node does" {
    //
    // A boolean or null length reads as its number in the comparisons, and fractional
    // lengths run the search with fractional bounds, reading elements at fractional
    // indexes in the backtrack, which are undefined there.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_like(rt, value_module.true_value, &.{"a"}),
        array_like(rt, value_module.false_value, &.{}),
    });
    try expect_diff(rt, outcome.value, &.{ 1 }, &.{ "a" });

    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, value_module.null_value, &.{}),
        array_like(rt, number(1), &.{"a"}),
    });
    try expect_diff(rt, outcome.value, &.{ -1 }, &.{ "a" });

    outcome = call_function(rt, myers_diff, &.{
        array_like(rt, number(2.5), &.{ "a", "b", "c" }),
        array_like(rt, number(1.5), &.{ "a", "b" }),
    });
    try expect_diff(rt, outcome.value, &.{ 1, 0, 0 }, &.{ null, null, null });
}

//
// Makes a diff array in myersDiff order from pairs written in display order, for the print
// tests.
//
fn diff_in_display_order(
    rt: *Runtime,
    operations: []const f64,
    texts: []const ?[]const u8,
) Value {
    const made = array.create_array(rt, operations.len);
    var index = operations.len;
    while (index > 0) {
        index -= 1;
        var value = undefined_value;
        if (texts[index]) |item| {
            value = text(rt, item);
        }
        array.append(rt, made, array_of(rt, &.{ number(operations[index]), value }));
    }
    return made;
}

//
// Makes a diff array holding the given entries as they are, for entries that are not pairs.
//
fn diff_of_entries(rt: *Runtime, entries: []const Value) Value {
    return array_of(rt, entries);
}

test "printSimpleMyersDiff wraps each value in its operation color" {
    //
    // Values print in display order after a newline, inserted in green, deleted in red and
    // unchanged or unknown operations in white, reading the colors object on every call so
    // changed colors take effect.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_simple = functions[2];
    const diff = diff_in_display_order(rt, &.{ 1, -1, 0, 2 }, &.{ "a", "b", "c", "d" });

    var outcome = call_function(rt, print_simple, &.{diff});
    try test_runtime.expect_text(rt, outcome, "\nabcd");

    try set_property(rt, colors, "green", text(rt, "<G>"));
    try set_property(rt, colors, "red", text(rt, "<R>"));
    try set_property(rt, colors, "white", text(rt, "<W>"));
    outcome = call_function(rt, print_simple, &.{diff});
    try test_runtime.expect_text(rt, outcome, "\n<G>a<W><R>b<W><W>c<W><W>d<W>");

    try set_property(rt, colors, "white", number(42));
    outcome = call_function(rt, print_simple, &.{diff_in_display_order(rt, &.{ 0 }, &.{ "x" })});
    try test_runtime.expect_text(rt, outcome, "\n42x42");
}

test "printSimpleMyersDiff destructures entries and converts values as node does" {
    //
    // An entry that is a string destructures into its code units, a number entry into
    // undefined operation and value, a Symbol value or color throws converting to a string,
    // a hole entry throws destructuring undefined, and a null diff throws reading length.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_simple = functions[2];

    var outcome = call_function(rt, print_simple, &.{diff_of_entries(rt, &.{text(rt, "ab")})});
    try test_runtime.expect_text(rt, outcome, "\nb");
    outcome = call_function(rt, print_simple, &.{diff_of_entries(rt, &.{number(5)})});
    try test_runtime.expect_text(rt, outcome, "\nundefined");
    outcome = call_function(rt, print_simple, &.{text(rt, "ab")});
    try test_runtime.expect_text(rt, outcome, "\nundefinedundefined");

    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{text(rt, "s")});
    outcome = call_function(rt, print_simple, &.{diff_of_entries(rt, &.{
        array_of(rt, &.{ number(1), symbol }),
    })});
    try expect_thrown_message(rt, outcome, "TypeError", "Symbol");

    try set_property(rt, colors, "white", symbol);
    outcome = call_function(rt, print_simple, &.{diff_in_display_order(rt, &.{ 0 }, &.{ "x" })});
    try expect_thrown_message(rt, outcome, "TypeError", "Symbol");
    try set_property(rt, colors, "white", text(rt, ""));

    const hole = array.create_array(rt, 1);
    array.append(rt, hole, undefined_value);
    outcome = call_function(rt, print_simple, &.{hole});
    try expect_thrown_message(rt, outcome, "TypeError", "Cannot destructure property '0'");

    outcome = call_function(rt, print_simple, &.{value_module.null_value});
    try expect_thrown_message(rt, outcome, "TypeError", "reading 'length'");
}

test "printMyersDiff marks inserted, deleted and unchanged lines" {
    //
    // Inserted lines take a green plus, deleted a red minus and unchanged two spaces, with
    // white after the mark, in display order after a newline, and the result object holds
    // message before skipped, both writable, enumerable and configurable.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_myers = functions[1];
    const diff = diff_in_display_order(rt, &.{ 1, -1, 0 }, &.{ "a", "b", "c" });

    var outcome = call_function(rt, print_myers, &.{ diff, text(rt, "deepStrictEqual") });
    var result = outcome.value;
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, result, "message"),
        "\n+ a\n- b\n  c",
    ));
    try testing.expectEqual(value_module.false_value, try property(rt, result, "skipped"));

    const keys = try object.own_property_keys(rt, result);
    try testing.expectEqual(@as(usize, 2), object.keys_of(keys).len);
    const first_key = object.key_to_value(rt, object.keys_of(keys)[0]);
    const second_key = object.key_to_value(rt, object.keys_of(keys)[1]);
    try testing.expect(string.equals_latin1(rt, first_key, "message"));
    try testing.expect(string.equals_latin1(rt, second_key, "skipped"));
    var descriptor: object.PropertyDescriptor = .{};
    const found = object.ordinary_get_own_property(
        rt,
        result,
        define.key_of(rt, "message"),
        &descriptor,
    );
    try testing.expect(found);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);

    try set_property(rt, colors, "green", text(rt, "<Gr>"));
    try set_property(rt, colors, "red", text(rt, "<R>"));
    try set_property(rt, colors, "white", text(rt, "<W>"));
    outcome = call_function(rt, print_myers, &.{ diff, text(rt, "deepStrictEqual") });
    result = outcome.value;
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, result, "message"),
        "\n<Gr>+<W> a\n<R>-<W> b\n<W>  c",
    ));
}

test "printMyersDiff marks partialDeepStrictEqual insertions in gray" {
    //
    // Under partialDeepStrictEqual an inserted line takes gray and a plus, or a space in
    // place of the plus when hasColors is truthy, reading hasColors from the colors object
    // on every inserted line. Any other operator, string or not, takes the green plus.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_myers = functions[1];
    const diff = diff_in_display_order(rt, &.{ 1, -1, 0 }, &.{ "a", "b", "c" });

    var outcome = call_function(rt, print_myers, &.{ diff, text(rt, "partialDeepStrictEqual") });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n+ a\n- b\n  c",
    ));

    try set_property(rt, colors, "gray", text(rt, "<G>"));
    try set_property(rt, colors, "white", text(rt, "<W>"));
    try set_property(rt, colors, "red", text(rt, "<R>"));
    try set_property(rt, colors, "hasColors", value_module.true_value);
    outcome = call_function(rt, print_myers, &.{ diff, text(rt, "partialDeepStrictEqual") });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n<G>  a<W>\n<R>-<W> b\n<W>  c",
    ));

    outcome = call_function(rt, print_myers, &.{ diff, number(7) });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n+<W> a\n<R>-<W> b\n<W>  c",
    ));
}

test "printMyersDiff collapses long unchanged runs as node does" {
    //
    // Five unchanged lines print whole; six and seven print whole too, the last lines
    // added back when the run ends; eight or more print five, an ellipsis in blue and the
    // last line, with skipped true. A run at the end of the message is cut at five by the
    // trim, and a run of nothing but unchanged lines never sets skipped.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_myers = functions[1];

    const counts = [_]u64{ 5, 6, 7, 8, 9 };
    const messages = [_][]const u8{
        "\n+ NEW\n  line0\n  line1\n  line2\n  line3\n  line4\n- OLD",
        "\n+ NEW\n  line0\n  line1\n  line2\n  line3\n  line4\n  line5\n- OLD",
        "\n+ NEW\n  line0\n  line1\n  line2\n  line3\n  line4\n  line5\n  line6\n- OLD",
        "\n+ NEW\n  line0\n  line1\n  line2\n  line3\n  line4\n...\n  line7\n- OLD",
        "\n+ NEW\n  line0\n  line1\n  line2\n  line3\n  line4\n...\n  line8\n- OLD",
    };
    for (counts, messages) |count, message| {
        const diff = unchanged_run_diff(rt, count);
        const outcome = call_function(rt, print_myers, &.{ diff, text(rt, "deepStrictEqual") });
        try testing.expect(string.equals_latin1(
            rt,
            try property(rt, outcome.value, "message"),
            message,
        ));
        const skipped = try property(rt, outcome.value, "skipped");
        if (count >= 8) {
            try testing.expectEqual(value_module.true_value, skipped);
        } else {
            try testing.expectEqual(value_module.false_value, skipped);
        }
    }

    const end_run = diff_in_display_order(
        rt,
        &.{ 1, 0, 0, 0, 0, 0, 0, 0, 0 },
        &.{ "x", "a", "b", "c", "d", "e", "f", "g", "h" },
    );
    var outcome = call_function(rt, print_myers, &.{ end_run, text(rt, "op") });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n+ x\n  a\n  b\n  c\n  d\n  e",
    ));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, outcome.value, "skipped"),
    );

    const all_unchanged = diff_in_display_order(
        rt,
        &.{ 0, 0, 0, 0, 0, 0, 0, 0 },
        &.{ "l0", "l1", "l2", "l3", "l4", "l5", "l6", "l7" },
    );
    outcome = call_function(rt, print_myers, &.{ all_unchanged, text(rt, "op") });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n  l0\n  l1\n  l2\n  l3\n  l4",
    ));
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, outcome.value, "skipped"),
    );
}

//
// Makes a diff in myersDiff order holding an inserted line, `count` unchanged lines named
// line0 and so on, and a deleted line, in display order.
//
fn unchanged_run_diff(rt: *Runtime, count: u64) Value {
    const made = array.create_array(rt, count + 2);
    array.append(rt, made, array_of(rt, &.{ number(-1), text(rt, "OLD") }));
    var index = count;
    while (index > 0) {
        index -= 1;
        var digits: [20]u8 = undefined;
        const label = std.fmt.bufPrint(&digits, "line{d}", .{index}) catch unreachable;
        array.append(rt, made, array_of(rt, &.{ number(0), text(rt, label) }));
    }
    array.append(rt, made, array_of(rt, &.{ number(1), text(rt, "NEW") }));
    return made;
}

test "printMyersDiff trims trailing white space from the message" {
    //
    // The message is trimmed at the end over the JavaScript white space set, so the
    // spaces and tab ending the last printed line go, while the no-break space and other
    // white space ending an earlier line stay.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const print_myers = functions[1];
    const trailing_units = [_]u16{ 'b', 0x00A0, 0x2003, 0xFEFF };
    const trailing = string.string_from_utf16(rt, &trailing_units);
    const diff = array_of(rt, &.{
        array_of(rt, &.{ number(0), text(rt, "a  \t") }),
        array_of(rt, &.{ number(1), trailing }),
    });
    const outcome = call_function(rt, print_myers, &.{ diff, text(rt, "op") });
    const expected_units = [_]u16{
        '\n', '+', ' ', 'b', 0x00A0, 0x2003, 0xFEFF, '\n', ' ', ' ', 'a',
    };
    const expected = string.string_from_utf16(rt, &expected_units);
    try testing.expect(string.equals(rt, try property(rt, outcome.value, "message"), expected));
}

test "printMyersDiff reads the diff length again at every entry" {
    //
    // The length is read once to start the walk and once per entry for the previous
    // operation check, so a two-entry diff reads it three times, where
    // printSimpleMyersDiff reads it once.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const log = array.create_array(rt, 0);
    const diff = object.create_plain_object(rt);
    define_logging_getter(
        rt,
        diff,
        define.key_of(rt, "length"),
        log,
        text(rt, "len"),
        "",
        number(2),
    );
    object.define_property_with_attributes(
        rt,
        diff,
        object.index_key(0),
        array_of(rt, &.{ number(1), text(rt, "a") }),
        attribute.default_data,
    );
    object.define_property_with_attributes(
        rt,
        diff,
        object.index_key(1),
        array_of(rt, &.{ number(0), text(rt, "b") }),
        attribute.default_data,
    );

    const outcome = call_function(rt, functions[1], &.{ diff, text(rt, "op") });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.value, "message"),
        "\n  b\n+ a",
    ));
    try testing.expectEqual(@as(u64, 3), array.length_of(log));

    const simple_log = array.create_array(rt, 0);
    const simple_diff = object.create_plain_object(rt);
    define_logging_getter(
        rt,
        simple_diff,
        define.key_of(rt, "length"),
        simple_log,
        text(rt, "len"),
        "",
        number(2),
    );
    object.define_property_with_attributes(
        rt,
        simple_diff,
        object.index_key(0),
        array_of(rt, &.{ number(1), text(rt, "a") }),
        attribute.default_data,
    );
    object.define_property_with_attributes(
        rt,
        simple_diff,
        object.index_key(1),
        array_of(rt, &.{ number(0), text(rt, "b") }),
        attribute.default_data,
    );
    const simple_outcome = call_function(rt, functions[2], &.{simple_diff});
    try test_runtime.expect_text(rt, simple_outcome, "\nba");
    try testing.expectEqual(@as(u64, 1), array.length_of(simple_log));
}

//
// Makes the diff function over mock validators and a real myersDiff, returning the log the
// validators record their argument names in through the pointer.
//
fn make_diff_function(rt: *Runtime, log_out: *Value) Value {
    const log = array.create_array(rt, 0);
    log_out.* = log;
    const validators = make_validators(rt, log);
    var colors: Value = undefined;
    const myers_functions = make_myers_functions(rt, &colors);
    return node_diff.make_diff_function(
        rt,
        validators[0],
        validators[1],
        myers_functions[0],
    );
}

test "diff returns an empty array for strictly equal inputs without validating" {
    //
    // The same array, the same string and equal strings are strictly equal and return a
    // fresh empty array; the validators are not called. NaN is not strictly equal to
    // itself, so it is validated and throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);

    const same = array_of_texts(rt, &.{"x"});
    var outcome = call_function(rt, diff, &.{ same, same });
    try expect_diff(rt, outcome.value, &.{}, &.{});
    outcome = call_function(rt, diff, &.{ text(rt, "same"), text(rt, "same") });
    try expect_diff(rt, outcome.value, &.{}, &.{});
    outcome = call_function(rt, diff, &.{ number(3), number(3) });
    try expect_diff(rt, outcome.value, &.{}, &.{});
    try testing.expectEqual(@as(u64, 0), array.length_of(log));

    outcome = call_function(rt, diff, &.{ number(std.math.nan(f64)), number(std.math.nan(f64)) });
    try expect_thrown_code(rt, outcome, "TypeError", "ERR_INVALID_ARG_TYPE");
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.thrown, "argName"),
        "actual",
    ));
}

test "diff validates actual before expected through the dependency validators" {
    //
    // A bad actual throws before expected is looked at, a bad expected throws after actual
    // passes, and an array holding a non-string names the element, each error coming from
    // the validator for that input.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);

    var outcome = call_function(rt, diff, &.{ number(1), number(2) });
    try expect_thrown_code(rt, outcome, "TypeError", "ERR_INVALID_ARG_TYPE");
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.thrown, "argName"),
        "actual",
    ));
    try testing.expectEqual(@as(u64, 1), array.length_of(log));

    outcome = call_function(rt, diff, &.{ text(rt, "a"), value_module.null_value });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.thrown, "argName"),
        "expected",
    ));

    outcome = call_function(rt, diff, &.{
        array_of(rt, &.{ text(rt, "a"), number(1) }),
        array_of(rt, &.{number(2)}),
    });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.thrown, "argName"),
        "actual[1]",
    ));

    outcome = call_function(rt, diff, &.{
        text(rt, "a"),
        array_of(rt, &.{ text(rt, "b"), number(2) }),
    });
    try testing.expect(string.equals_latin1(
        rt,
        try property(rt, outcome.thrown, "argName"),
        "expected[1]",
    ));
}

test "diff reverses the Myers diff into display order" {
    //
    // Strings diff code unit by code unit and arrays of strings line by line, each pair
    // in display order, and a string against an array of one-unit strings diffs the same
    // way node does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);

    var outcome = call_function(rt, diff, &.{ text(rt, "abc"), text(rt, "adc") });
    try expect_diff(rt, outcome.value, &.{ 0, 1, -1, 0 }, &.{ "a", "b", "d", "c" });

    outcome = call_function(rt, diff, &.{
        array_of_texts(rt, &.{"a"}),
        array_of_texts(rt, &.{ "a", "b" }),
    });
    try expect_diff(rt, outcome.value, &.{ 0, -1 }, &.{ "a", "b" });

    outcome = call_function(rt, diff, &.{ text(rt, "ab"), array_of_texts(rt, &.{ "a", "c" }) });
    try expect_diff(rt, outcome.value, &.{ 0, 1, -1 }, &.{ "a", "b", "c" });
    try testing.expectEqual(@as(u64, 6), array.length_of(log));
}

test "diff throws reversing the undefined diff of two empty inputs" {
    //
    // Two distinct empty arrays, an empty string against an empty array and the reverse
    // each reach the in-place reversal with undefined and throw the TypeError converting
    // it to an object throws, as node does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);

    var outcome = call_function(rt, diff, &.{ array_of_texts(rt, &.{}), array_of_texts(rt, &.{}) });
    try expect_thrown_message(
        rt,
        outcome,
        "TypeError",
        "Cannot convert undefined or null to object",
    );
    outcome = call_function(rt, diff, &.{ text(rt, ""), array_of_texts(rt, &.{}) });
    try expect_thrown_message(
        rt,
        outcome,
        "TypeError",
        "Cannot convert undefined or null to object",
    );
    outcome = call_function(rt, diff, &.{ array_of_texts(rt, &.{}), text(rt, "") });
    try expect_thrown_message(
        rt,
        outcome,
        "TypeError",
        "Cannot convert undefined or null to object",
    );
}

test "diff accepts a proxy of an array and throws for a revoked proxy" {
    //
    // Array.isArray answers through a proxy to its target, so a proxy of a string array
    // validates and diffs, while a revoked proxy throws the IsArray TypeError before any
    // validator runs.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);
    const proxy_constructor = test_runtime.lookup(rt, "Proxy");
    const handler = object.create_plain_object(rt);
    const target = array_of_texts(rt, &.{"a"});
    const proxy_value = try function.construct(
        rt,
        proxy_constructor,
        &.{ target, handler },
        proxy_constructor,
    );
    var outcome = call_function(rt, diff, &.{ proxy_value, array_of_texts(rt, &.{"b"}) });
    try expect_diff(rt, outcome.value, &.{ 1, -1 }, &.{ "a", "b" });

    const revocable = try property(rt, proxy_constructor, "revocable");
    const pair = try function.call(
        rt,
        revocable,
        proxy_constructor,
        &.{ array_of_texts(rt, &.{"a"}), handler },
    );
    const revoked = try property(rt, pair, "proxy");
    const revoke = try property(rt, pair, "revoke");
    _ = try function.call(rt, revoke, undefined_value, &.{});
    const log_length = array.length_of(log);
    outcome = call_function(rt, diff, &.{ revoked, array_of_texts(rt, &.{"b"}) });
    try expect_thrown_message(rt, outcome, "TypeError", "IsArray");
    try testing.expectEqual(log_length, array.length_of(log));
}

test "the functions keep node's names, lengths and prototype under new" {
    //
    // Each function is a constructor with a writable, non-enumerable, non-configurable
    // prototype property whose constructor is the function. Under new, a primitive result
    // gives a fresh object with the function's prototype and an object result is the
    // result itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    var log: Value = undefined;
    const diff = make_diff_function(rt, &log);
    const all = [_]Value{ functions[0], functions[1], functions[2], diff };
    for (all) |made| {
        var descriptor: object.PropertyDescriptor = .{};
        const found = object.ordinary_get_own_property(
            rt,
            made,
            define.key_of(rt, "prototype"),
            &descriptor,
        );
        try testing.expect(found);
        try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
        try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
        try testing.expect(descriptor.fields & object.descriptor_field.configurable == 0);
    }

    const empty_actual = array_of_texts(rt, &.{});
    const empty_expected = array_of_texts(rt, &.{});
    var outcome = test_runtime.outcome_of(rt, function.construct(
        rt,
        functions[0],
        &.{ empty_actual, empty_expected },
        functions[0],
    ));
    try testing.expect(value_module.is_object(outcome.value));
    const prototype = try property(rt, functions[0], "prototype");
    const made_prototype = try object.get_prototype_of(rt, outcome.value);
    try testing.expectEqual(prototype, made_prototype);

    const simple_diff = diff_in_display_order(rt, &.{ 0 }, &.{ "x" });
    outcome = test_runtime.outcome_of(rt, function.construct(
        rt,
        functions[2],
        &.{simple_diff},
        functions[2],
    ));
    try testing.expect(value_module.is_object(outcome.value));

    outcome = test_runtime.outcome_of(rt, function.construct(
        rt,
        diff,
        &.{ text(rt, "ab"), text(rt, "ac") },
        diff,
    ));
    try expect_diff(rt, outcome.value, &.{ 0, 1, -1 }, &.{ "a", "b", "c" });
}

test "are_lines_equal and ends_with_comma convert as node does" {
    //
    // Strict equality needs no comma check; the comma addition converts numbers and
    // BigInts to text and throws for a Symbol; endsWith throws for null and undefined and
    // answers on the converted text otherwise.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try testing.expect(try node_diff.are_lines_equal(rt, text(rt, "a"), text(rt, "a"), false));
    try testing.expect(!try node_diff.are_lines_equal(rt, text(rt, "a"), text(rt, "a,"), false));
    try testing.expect(try node_diff.are_lines_equal(rt, text(rt, "a"), text(rt, "a,"), true));
    try testing.expect(try node_diff.are_lines_equal(rt, number(1), text(rt, "1,"), true));
    const bigint_constructor = test_runtime.lookup(rt, "BigInt");
    const one = try function.call(rt, bigint_constructor, undefined_value, &.{number(1)});
    try testing.expect(try node_diff.are_lines_equal(rt, one, text(rt, "1,"), true));
    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{text(rt, "s")});
    const outcome = outcome_of_result(
        rt,
        node_diff.are_lines_equal(rt, symbol, text(rt, "x"), true),
    );
    try expect_thrown_message(rt, outcome, "TypeError", "Symbol");

    try testing.expect(try node_diff.ends_with_comma(rt, text(rt, "a,")));
    try testing.expect(!try node_diff.ends_with_comma(rt, text(rt, "a")));
    try testing.expect(!try node_diff.ends_with_comma(rt, text(rt, "")));
    try testing.expect(try node_diff.ends_with_comma(rt, number(1)) == false);
    const null_outcome = outcome_of_result(
        rt,
        node_diff.ends_with_comma(rt, value_module.null_value),
    );
    try expect_thrown_message(rt, null_outcome, "TypeError", "endsWith called on null");
}

test "length helpers read and convert lengths as node does" {
    //
    // The length property is read through getters and from strings, a numeric length
    // converts booleans, null and numeric text, and a BigInt length throws the
    // mixed-types TypeError. Elements read by numeric index, holes as undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    try testing.expectEqual(
        @as(f64, 3),
        value_module.to_number_unchecked(try node_diff.length_value_of(rt, text(rt, "abc"))),
    );
    try testing.expectEqual(@as(f64, 1), try node_diff.numeric_length(rt, value_module.true_value));
    try testing.expectEqual(@as(f64, 0), try node_diff.numeric_length(rt, value_module.null_value));
    try testing.expectEqual(@as(f64, 2), try node_diff.numeric_length(rt, text(rt, "2")));
    try testing.expect(std.math.isNan(try node_diff.numeric_length(rt, undefined_value)));
    const bigint_constructor = test_runtime.lookup(rt, "BigInt");
    const one = try function.call(rt, bigint_constructor, undefined_value, &.{number(1)});
    const outcome = outcome_of_result(rt, node_diff.numeric_length(rt, one));
    try expect_thrown_message(rt, outcome, "TypeError", "Cannot mix BigInt");

    const values = array_of_texts(rt, &.{ "a", "b" });
    try testing.expect(string.equals_latin1(rt, try node_diff.element_of(rt, values, 1), "b"));
    try testing.expectEqual(undefined_value, try node_diff.element_of(rt, values, 5));
    const first_unit = try node_diff.element_of(rt, text(rt, "ab"), 0);
    try testing.expect(string.equals_latin1(rt, first_unit, "a"));
    try testing.expectEqual(@as(f64, 2), try node_diff.diff_length(rt, values));
    const bigint_length = array_like(rt, one, &.{});
    const length_outcome = outcome_of_result(rt, node_diff.diff_length(rt, bigint_length));
    try expect_thrown_message(rt, length_outcome, "TypeError", "Cannot mix BigInt");
}

test "allocate_v and the value array helpers mirror the Int32Array" {
    //
    // The array is 2 * max + 1 zeroed entries, empty for a NaN sum, a RangeError for a
    // negative length or a length past the array buffer limit, and stores convert to
    // Int32 with wrapping while reads outside the array are NaN for undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = runtime_state.system_allocator(rt);

    const v = try node_diff.allocate_v(rt, 4);
    defer gpa.free(v);
    try testing.expectEqual(@as(usize, 9), v.len);
    for (v) |entry| {
        try testing.expectEqual(@as(i32, 0), entry);
    }
    const empty = try node_diff.allocate_v(rt, std.math.nan(f64));
    try testing.expectEqual(@as(usize, 0), empty.len);

    var outcome = outcome_of_result(rt, node_diff.allocate_v(rt, -1));
    try expect_thrown_message(rt, outcome, "RangeError", "Invalid typed array length: -1");
    outcome = outcome_of_result(rt, node_diff.allocate_v(rt, 536870912));
    try expect_thrown_message(rt, outcome, "RangeError", "Array buffer allocation failed");

    node_diff.v_write(v, 4, 3);
    try testing.expectEqual(@as(f64, 3), node_diff.v_read(v, 4));
    node_diff.v_write(v, 4, 3000000000);
    try testing.expect(node_diff.v_read(v, 4) < 0);
    node_diff.v_write(v, 4, std.math.nan(f64));
    try testing.expectEqual(@as(f64, 0), node_diff.v_read(v, 4));
    node_diff.v_write(v, 100, 7);
    node_diff.v_write(v, 1.5, 7);
    try testing.expect(std.math.isNan(node_diff.v_read(v, 100)));
    try testing.expect(std.math.isNan(node_diff.v_read(v, -1)));
    try testing.expect(std.math.isNan(node_diff.v_read(v, 1.5)));
    try testing.expectEqual(@as(?u64, 3), node_diff.integer_index(3, 9));
    try testing.expectEqual(@as(?u64, null), node_diff.integer_index(9, 9));
    try testing.expectEqual(@as(?u64, null), node_diff.integer_index(-0.5, 9));
    try testing.expectEqual(@as(usize, 7), node_diff.index_usize(7));
}

test "trace snapshots hold the band the backtrack reads" {
    //
    // Level 0 reads as zero, each later level holds the diagonals the level before it
    // wrote including stale values between them, and reads at fractional or outside
    // indexes are NaN for undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var trace = node_diff.trace_init(4, 9);
    defer node_diff.trace_deinit(rt, &trace);
    var v = [_]i32{0} ** 9;

    try node_diff.trace_append_snapshot(rt, &trace, &v, 0);
    try testing.expectEqual(@as(f64, 0), node_diff.trace_read(&trace, 0, 5));
    v[4] = 2;
    try node_diff.trace_append_snapshot(rt, &trace, &v, 1);
    try testing.expectEqual(@as(f64, 2), node_diff.trace_read(&trace, 1, 4));
    v[3] = 1;
    v[5] = 3;
    try node_diff.trace_append_snapshot(rt, &trace, &v, 2);
    try testing.expectEqual(@as(f64, 1), node_diff.trace_read(&trace, 2, 3));
    try testing.expectEqual(@as(f64, 2), node_diff.trace_read(&trace, 2, 4));
    try testing.expectEqual(@as(f64, 3), node_diff.trace_read(&trace, 2, 5));
    try testing.expectEqual(@as(f64, 0), node_diff.trace_read(&trace, 2, 0));
    try testing.expect(std.math.isNan(node_diff.trace_read(&trace, 2, 9)));
    try testing.expect(std.math.isNan(node_diff.trace_read(&trace, 2, 4.5)));
    try testing.expect(std.math.isNan(node_diff.trace_read(&trace, 2, -1)));
}

test "run_myers_search and backtrack_myers build the diff together" {
    //
    // The search returns the level reaching the end of both inputs and the backtrack
    // builds the reverse-order pairs from its snapshots; a NaN length sum runs no levels
    // and returns null.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = runtime_state.system_allocator(rt);
    const actual = array_of_texts(rt, &.{ "a", "b" });
    const expected = array_of_texts(rt, &.{ "a", "c" });
    const input: node_diff.MyersInput = .{
        .actual = actual,
        .expected = expected,
        .actual_length = 2,
        .expected_length = 2,
        .max = 4,
        .check_comma = false,
        .actual_units = null,
        .expected_units = null,
    };
    const v = try node_diff.allocate_v(rt, 4);
    defer gpa.free(v);
    var trace = node_diff.trace_init(4, v.len);
    defer node_diff.trace_deinit(rt, &trace);
    const final_level = try node_diff.run_myers_search(rt, &input, v, &trace);
    try testing.expectEqual(@as(?u64, 2), final_level);
    const result = try node_diff.backtrack_myers(rt, &input, &trace, final_level.?);
    try expect_diff(rt, result, &.{ -1, 1, 0 }, &.{ "c", "b", "a" });

    const nan_input: node_diff.MyersInput = .{
        .actual = actual,
        .expected = expected,
        .actual_length = std.math.nan(f64),
        .expected_length = 2,
        .max = std.math.nan(f64),
        .check_comma = false,
        .actual_units = null,
        .expected_units = null,
    };
    var nan_trace = node_diff.trace_init(std.math.nan(f64), 0);
    defer node_diff.trace_deinit(rt, &nan_trace);
    var no_v = [_]i32{};
    const no_level = try node_diff.run_myers_search(rt, &nan_input, &no_v, &nan_trace);
    try testing.expectEqual(@as(?u64, null), no_level);
}

test "lines_equal_at compares string units and array elements" {
    //
    // With both inputs strings the code units compare directly; otherwise the elements at
    // the positions compare, with the comma check when it is on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const actual_text = text(rt, "ab");
    const expected_text = text(rt, "ac");
    const string_input: node_diff.MyersInput = .{
        .actual = actual_text,
        .expected = expected_text,
        .actual_length = 2,
        .expected_length = 2,
        .max = 4,
        .check_comma = true,
        .actual_units = string.units_of(rt, actual_text),
        .expected_units = string.units_of(rt, expected_text),
    };
    try testing.expect(try node_diff.lines_equal_at(rt, &string_input, 0, 0));
    try testing.expect(!try node_diff.lines_equal_at(rt, &string_input, 1, 1));

    const array_input: node_diff.MyersInput = .{
        .actual = array_of_texts(rt, &.{"a"}),
        .expected = array_of_texts(rt, &.{"a,"}),
        .actual_length = 1,
        .expected_length = 1,
        .max = 2,
        .check_comma = true,
        .actual_units = null,
        .expected_units = null,
    };
    try testing.expect(try node_diff.lines_equal_at(rt, &array_input, 0, 0));
}

test "push_pair appends an operation and value pair" {
    //
    // The pair is a two-element array holding the operation number and the value itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const result = array.create_array(rt, 0);
    const value = object.create_plain_object(rt);
    node_diff.push_pair(rt, result, -1, value);
    try testing.expectEqual(@as(u64, 1), array.length_of(result));
    const entry = try object.get(rt, result, object.index_key(0), result);
    const operation = try object.get(rt, entry, object.index_key(0), entry);
    try testing.expectEqual(@as(f64, -1), value_module.to_number_unchecked(operation));
    try testing.expectEqual(value, try object.get(rt, entry, object.index_key(1), entry));
}

test "throw_out_of_range constructs and throws the dependency error" {
    //
    // The thrown value is what constructing ERR_OUT_OF_RANGE with node's name, range and
    // received sum makes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = make_out_of_range(rt);
    const outcome = test_runtime.outcome_of(
        rt,
        node_diff.throw_out_of_range(rt, constructor, number(2147483649)),
    );
    try expect_thrown_code(rt, outcome, "RangeError", "ERR_OUT_OF_RANGE");
    const received = try property(rt, outcome.thrown, "arg2");
    try testing.expectEqual(@as(f64, 2147483649), value_module.to_number_unchecked(received));
}

test "entry helpers destructure and read diff entries" {
    //
    // Destructuring reads index 0 before index 1 and throws node's message for null and
    // undefined entries; reading an operation or value by entry index throws reading the
    // index of a null entry. Only the operation number itself matches an operation.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const entry = array_of(rt, &.{ number(1), text(rt, "a") });
    const parts = try node_diff.entry_parts(rt, entry);
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(parts.operation));
    try testing.expect(string.equals_latin1(rt, parts.value, "a"));

    var outcome = outcome_of_result(rt, node_diff.entry_parts(rt, undefined_value));
    try expect_thrown_message(rt, outcome, "TypeError", "as it is undefined");
    outcome = outcome_of_result(rt, node_diff.entry_parts(rt, value_module.null_value));
    try expect_thrown_message(rt, outcome, "TypeError", "as it is null");

    const diff = diff_of_entries(rt, &.{ entry, value_module.null_value });
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try node_diff.operation_at(rt, diff, 0)),
    );
    try testing.expect(string.equals_latin1(rt, try node_diff.value_at(rt, diff, 0), "a"));
    outcome = test_runtime.outcome_of(rt, node_diff.operation_at(rt, diff, 1));
    try expect_thrown_message(rt, outcome, "TypeError", "reading '0'");
    outcome = test_runtime.outcome_of(rt, node_diff.value_at(rt, diff, 1));
    try expect_thrown_message(rt, outcome, "TypeError", "reading '1'");

    try testing.expect(node_diff.is_operation(number(0), 0));
    try testing.expect(node_diff.is_operation(number(-0.0), 0));
    try testing.expect(!node_diff.is_operation(text(rt, "1"), 1));
    try testing.expect(!node_diff.is_operation(number(std.math.nan(f64)), 0));
    try testing.expect(node_diff.is_partial_operator(rt, text(rt, "partialDeepStrictEqual")));
    try testing.expect(!node_diff.is_partial_operator(rt, text(rt, "deepStrictEqual")));
    try testing.expect(!node_diff.is_partial_operator(rt, number(1)));
}

test "message building helpers append, trim and finish as node does" {
    //
    // Template values convert to text with lone surrogates kept, colors read from the
    // colors object at append time, trailing white space trims over the JavaScript set
    // while a zero-width space stays, and finishing puts the leading newline on.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const colors = make_colors(rt);
    try set_property(rt, colors, "green", text(rt, "<G>"));
    var list: string_methods.UnitList = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer list.deinit(gpa);

    try node_diff.append_color(rt, colors, "green", &list);
    try node_diff.append_ascii_text(rt, &list, "+ ");
    const surrogate_units = [_]u16{0xD83D};
    try node_diff.append_template_value(rt, &list, string.string_from_utf16(rt, &surrogate_units));
    try node_diff.append_template_value(rt, &list, number(42));
    try testing.expectEqual(@as(usize, 8), list.items.len);
    try testing.expectEqual(@as(u16, 0xD83D), list.items[5]);

    const symbol_constructor = test_runtime.lookup(rt, "Symbol");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{text(rt, "s")});
    const outcome = outcome_of_result(rt, node_diff.append_template_value(rt, &list, symbol));
    try expect_thrown_message(rt, outcome, "TypeError", "Symbol");

    var trim_list: string_methods.UnitList = .empty;
    errdefer trim_list.deinit(gpa);
    try trim_list.appendSlice(gpa, &.{ 'a', 0x200B, ' ', '\t', 0x00A0, 0x2028, 0xFEFF });
    node_diff.trim_end_units(&trim_list);
    try testing.expectEqual(@as(usize, 2), trim_list.items.len);
    try testing.expectEqual(@as(u16, 0x200B), trim_list.items[1]);

    const message = try node_diff.finish_message(rt, &trim_list);
    const units = string.units_of(rt, message);
    try testing.expectEqual(@as(usize, 3), string.units_length(units));
    try testing.expectEqual(@as(u16, '\n'), string.unit_at(units, 0));
    try testing.expectEqual(@as(u16, 'a'), string.unit_at(units, 1));
}

test "build_simple_message and build_myers_message print from values directly" {
    //
    // The builders take the colors object and diff as values, so a changed colors object
    // and a diff that is not an array print the same way the function bodies print them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const colors = make_colors(rt);
    try set_property(rt, colors, "blue", text(rt, "<B>"));
    try set_property(rt, colors, "white", text(rt, "<W>"));
    const diff = unchanged_run_diff(rt, 8);
    const printed = try node_diff.build_myers_message(rt, colors, diff, text(rt, "op"));
    try testing.expect(printed.skipped);
    try testing.expect(string.equals_latin1(
        rt,
        printed.message,
        "\n+<W> NEW\n<W>  line0\n<W>  line1\n<W>  line2\n<W>  line3\n<W>  line4\n" ++
            "<B>...<W>\n<W>  line7\n-<W> OLD",
    ));
    const simple = try node_diff.build_simple_message(rt, colors, text(rt, "ab"));
    try testing.expect(string.equals_latin1(rt, simple, "\n<W>undefined<W><W>undefined<W>"));
}

test "validate_input routes arrays and other values to their validators" {
    //
    // An array goes to validateStringArray and anything else to validateString, each with
    // the value and its argument name, and a validator's throw passes through.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const log = array.create_array(rt, 0);
    const validators = make_validators(rt, log);

    try node_diff.validate_input(
        rt,
        validators[0],
        validators[1],
        array_of_texts(rt, &.{"a"}),
        "actual",
    );
    try node_diff.validate_input(rt, validators[0], validators[1], text(rt, "a"), "expected");
    try testing.expectEqual(@as(u64, 2), array.length_of(log));
    const first = try object.get(rt, log, object.index_key(0), log);
    try testing.expect(string.equals_latin1(rt, first, "actual"));
    const second = try object.get(rt, log, object.index_key(1), log);
    try testing.expect(string.equals_latin1(rt, second, "expected"));

    const outcome = outcome_of_result(rt, node_diff.validate_input(
        rt,
        validators[0],
        validators[1],
        number(1),
        "actual",
    ));
    try expect_thrown_code(rt, outcome, "TypeError", "ERR_INVALID_ARG_TYPE");
}

test "is_array_or_throw answers through proxies and throws when revoked" {
    //
    // Arrays and proxies of arrays answer true, other values false, and a revoked proxy
    // throws the IsArray TypeError.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(try node_diff.is_array_or_throw(rt, array_of_texts(rt, &.{})));
    try testing.expect(!try node_diff.is_array_or_throw(rt, text(rt, "a")));
    try testing.expect(!try node_diff.is_array_or_throw(rt, value_module.null_value));

    const proxy_constructor = test_runtime.lookup(rt, "Proxy");
    const handler = object.create_plain_object(rt);
    const proxy_value = try function.construct(
        rt,
        proxy_constructor,
        &.{ array_of_texts(rt, &.{}), handler },
        proxy_constructor,
    );
    try testing.expect(try node_diff.is_array_or_throw(rt, proxy_value));
    const revocable = try property(rt, proxy_constructor, "revocable");
    const pair = try function.call(
        rt,
        revocable,
        proxy_constructor,
        &.{ array_of_texts(rt, &.{}), handler },
    );
    const revoked = try property(rt, pair, "proxy");
    const revoke = try property(rt, pair, "revoke");
    _ = try function.call(rt, revoke, undefined_value, &.{});
    const outcome = outcome_of_result(rt, node_diff.is_array_or_throw(rt, revoked));
    try expect_thrown_message(rt, outcome, "TypeError", "IsArray");
}

test "reverse_result reverses in place keeping holes" {
    //
    // The same array comes back with its entries swapped, a hole stays a hole at its
    // mirrored index, an array-like object reverses through its properties, and null and
    // undefined throw converting to an object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const values = array.create_array(rt, 3);
    array.append(rt, values, text(rt, "a"));
    array.append(rt, values, undefined_value);
    array.append(rt, values, text(rt, "c"));
    _ = try object.delete(rt, values, object.index_key(1));
    const reversed = try node_diff.reverse_result(rt, values);
    try testing.expectEqual(values, reversed);
    try testing.expect(string.equals_latin1(
        rt,
        try object.get(rt, values, object.index_key(0), values),
        "c",
    ));
    try testing.expect(!try object.has_property(rt, values, object.index_key(1)));
    try testing.expect(string.equals_latin1(
        rt,
        try object.get(rt, values, object.index_key(2), values),
        "a",
    ));

    const like = array_like(rt, number(2), &.{ "a", "b" });
    _ = try node_diff.reverse_result(rt, like);
    try testing.expect(string.equals_latin1(
        rt,
        try object.get(rt, like, object.index_key(0), like),
        "b",
    ));

    var outcome = test_runtime.outcome_of(rt, node_diff.reverse_result(rt, undefined_value));
    try expect_thrown_message(rt, outcome, "TypeError", "Cannot convert undefined or null");
    outcome = test_runtime.outcome_of(rt, node_diff.reverse_result(rt, value_module.null_value));
    try expect_thrown_message(rt, outcome, "TypeError", "Cannot convert undefined or null");
}

test "delete_at_or_throw deletes and throws for a fixed property" {
    //
    // A configurable property deletes; a non-configurable one throws the TypeError a
    // strict delete throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    define.define_value(rt, target, "gone", number(1), attribute.default_data);
    try node_diff.delete_at_or_throw(rt, target, define.key_of(rt, "gone"));
    try testing.expect(!try object.has_property(rt, target, define.key_of(rt, "gone")));

    define.define_value(rt, target, "fixed", number(1), attribute.writable);
    const outcome = outcome_of_result(
        rt,
        node_diff.delete_at_or_throw(rt, target, define.key_of(rt, "fixed")),
    );
    try expect_thrown_message(rt, outcome, "TypeError", "Cannot delete property 'fixed' of #<Object>");
}

test "make_constructor_function and constructed_result follow function declarations" {
    //
    // The made function is a constructor whose prototype's constructor is itself; a plain
    // call result passes through, an object result under new is itself, and a primitive
    // result under new gives a fresh object with new.target's prototype.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = node_diff.make_constructor_function(
        rt,
        node_diff.print_simple_myers_diff_body,
        "printSimpleMyersDiff",
        1,
    );
    try testing.expect(object.is_constructor(made));
    const prototype = try property(rt, made, "prototype");
    try testing.expectEqual(made, try property(rt, prototype, "constructor"));

    const plain_call: define.NativeCall = .{
        .callee = made,
        .this = undefined_value,
        .arguments = &.{},
        .new_target = undefined_value,
    };
    const primitive = try node_diff.constructed_result(rt, &plain_call, text(rt, "x"));
    try testing.expect(string.equals_latin1(rt, primitive, "x"));

    const object_result = object.create_plain_object(rt);
    const new_call: define.NativeCall = .{
        .callee = made,
        .this = undefined_value,
        .arguments = &.{},
        .new_target = made,
    };
    try testing.expectEqual(
        object_result,
        try node_diff.constructed_result(rt, &new_call, object_result),
    );
    const fresh = try node_diff.constructed_result(rt, &new_call, text(rt, "x"));
    try testing.expect(value_module.is_object(fresh));
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, fresh));
}

test "myersDiff matches node's tie-breaking on mixed lines" {
    //
    // Cases taken from node's own myersDiff over repeated lines with commas, where
    // several shortest diffs exist and the diagonal order decides which one comes back,
    // with and without the comma check.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var colors: Value = undefined;
    const functions = make_myers_functions(rt, &colors);
    const myers_diff = functions[0];

    var outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "a,", "d", "a,", "a," }),
        array_of_texts(rt, &.{ "a", "d" }),
    });
    try expect_diff(rt, outcome.value, &.{ 1, 1, 0, -1, 1 }, &.{ "a,", "a,", "d", "a", "a," });
    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "a,", "d", "a,", "a," }),
        array_of_texts(rt, &.{ "a", "d" }),
        value_module.true_value,
    });
    try expect_diff(rt, outcome.value, &.{ 1, 1, 0, 0 }, &.{ "a,", "a,", "d", "a," });

    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "c", "c", "d", "a", "a", "b" }),
        array_of_texts(rt, &.{ "b", "c", "d", "c", "a,", "b" }),
    });
    try expect_diff(
        rt,
        outcome.value,
        &.{ 0, -1, -1, 1, 1, 0, 1, 0, -1 },
        &.{ "b", "a,", "c", "a", "a", "d", "c", "c", "b" },
    );
    outcome = call_function(rt, myers_diff, &.{
        array_of_texts(rt, &.{ "c", "c", "d", "a", "a", "b" }),
        array_of_texts(rt, &.{ "b", "c", "d", "c", "a,", "b" }),
        value_module.true_value,
    });
    try expect_diff(
        rt,
        outcome.value,
        &.{ 0, 1, 0, -1, 0, 1, 0, -1 },
        &.{ "b", "a", "a,", "c", "d", "c", "c", "b" },
    );
}

//
// Tests node-dom-exception.zig: the DOMException constructor, its getters, legacy codes and
// constants, against a full runtime.
//

const std = @import("std");
const define = @import("define.zig");
const dom_exception = @import("node-dom-exception.zig");
const function = @import("../function.zig");
const object = @import("../object.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = @import("../runtime-state.zig").Runtime;
const Value = value_module.Value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns whether the string `value` holds `text`.
//
fn holds(rt: *Runtime, value: Value, text: []const u8) bool {
    return string.equals_latin1(rt, value, text);
}

test "create_dom_exception makes a constructor with getters, codes and constants" {
    //
    // A DOMException holds its name and message behind getters, its code is the legacy code
    // of its name, the constants sit on the constructor and the prototype, and a getter on
    // another object throws ERR_INVALID_THIS.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try dom_exception.create_dom_exception(rt);
    const message = string.string_from_latin1(rt, "boom");
    const name = string.string_from_latin1(rt, "AbortError");
    const made = try function.construct(rt, constructor, &.{ message, name }, constructor);
    try testing.expect(holds(rt, try property(rt, made, "name"), "AbortError"));
    try testing.expect(holds(rt, try property(rt, made, "message"), "boom"));
    try testing.expectEqual(@as(f64, 20), value_module.to_number_unchecked(
        try property(rt, made, "code"),
    ));
    try testing.expectEqual(@as(f64, 20), value_module.to_number_unchecked(
        try property(rt, constructor, "ABORT_ERR"),
    ));
    const prototype = try property(rt, constructor, "prototype");
    try testing.expectEqual(@as(f64, 25), value_module.to_number_unchecked(
        try property(rt, prototype, "DATA_CLONE_ERR"),
    ));
    const stack = try property(rt, made, "stack");
    try testing.expect(string.length_of(stack) > 0);
    try testing.expectError(error.Thrown, property(rt, prototype, "name"));
    const thrown = rt.pending_exception;
    try testing.expect(holds(rt, try property(rt, thrown, "code"), "ERR_INVALID_THIS"));
}

test "dom_exception_constructor defaults, options and cause" {
    //
    // With no arguments the name is Error and the message empty; an options object gives
    // the name and a non-enumerable cause; calling without new throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = try dom_exception.create_dom_exception(rt);
    const empty = try function.construct(rt, constructor, &.{}, constructor);
    try testing.expect(holds(rt, try property(rt, empty, "name"), "Error"));
    try testing.expectEqual(@as(u32, 0), string.length_of(try property(rt, empty, "message")));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(
        try property(rt, empty, "code"),
    ));
    const options = object.create_plain_object(rt);
    define.define_value(
        rt,
        options,
        "name",
        string.string_from_latin1(rt, "DataCloneError"),
        7,
    );
    define.define_value(rt, options, "cause", value_module.from_number(5), 7);
    const message = string.string_from_latin1(rt, "m");
    const caused = try function.construct(rt, constructor, &.{ message, options }, constructor);
    try testing.expect(holds(rt, try property(rt, caused, "name"), "DataCloneError"));
    try testing.expectEqual(@as(f64, 25), value_module.to_number_unchecked(
        try property(rt, caused, "code"),
    ));
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(
        try property(rt, caused, "cause"),
    ));
    try testing.expectError(
        error.Thrown,
        function.call(rt, constructor, value_module.undefined_value, &.{}),
    );
}

test "legacy_code_of and frames_of" {
    //
    // A name with a legacy code gives it, another gives 0, and the frames of a stack start
    // at its first newline.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const abort = string.string_from_latin1(rt, "AbortError");
    try testing.expectEqual(@as(u32, 20), dom_exception.legacy_code_of(rt, abort));
    const other = string.string_from_latin1(rt, "SomethingElse");
    try testing.expectEqual(@as(u32, 0), dom_exception.legacy_code_of(rt, other));
    const stack = string.string_from_latin1(rt, "Error: m\n    at <anonymous>");
    try testing.expect(holds(rt, dom_exception.frames_of(rt, stack), "\n    at <anonymous>"));
    const bare = string.string_from_latin1(rt, "Error");
    try testing.expectEqual(@as(u32, 0), string.length_of(dom_exception.frames_of(rt, bare)));
}

//
// Tests of eval.zig.
//

const std = @import("std");
const eval = @import("eval.zig");
const json_test = @import("json.test.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Value = value_module.Value;

test "eval throws an EvalError for source text and for other values" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const text = [_]Value{string.string_from_latin1(rt, "1 + 1")};
    try testing.expectError(error.Thrown, json_test.call_body(rt, eval.eval_function, &text));
    const thrown = rt.pending_exception;
    try testing.expect(value_module.is_object(thrown));
    const expected = runtime_state.intrinsic(rt, .eval_error_prototype);
    try testing.expectEqual(expected, try object.get_prototype_of(rt, thrown));
    rt.pending_exception = value_module.undefined_value;
    const number = [_]Value{value_module.from_number(1)};
    try testing.expectError(error.Thrown, json_test.call_body(rt, eval.eval_function, &number));
    rt.pending_exception = value_module.undefined_value;
}

test "eval's message matches the compiler's error for a direct eval" {
    try testing.expectEqualStrings("eval is not supported: jsn compiles programs ahead of time", eval.not_supported_message);
}

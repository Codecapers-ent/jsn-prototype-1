//
// Implements Bun.JSONC.parse, as src/runtime/api/JSONCObject.rs of Bun 1.4.5 does: it reads the
// text with bun-jsonc-core.zig and makes JavaScript values of it.
//

const std = @import("std");
const core = @import("bun-jsonc-core.zig");
const data_tree = @import("bun-data-tree.zig");
const data_values = @import("bun-data-values.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const text_format = @import("bun-text-format.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// What the message of a syntax error starts with.
//
pub const parse_prefix = "JSONC Parse error: ";

//
// Defines Bun.JSONC, an object with parse, on `bun`.
//
pub fn define_jsonc(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const jsonc = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, jsonc, "parse", parse, 1, state, true);
    node_modules.define_enumerable(rt, bun, "JSONC", jsonc);
}

//
// Bun.JSONC.parse(input): the value of JSON with comments and trailing commas.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const input = argument(call, 0);
    if (value_module.is_nullish(input)) {
        return errors.throw_type_error(rt, "input must be a string");
    }
    const gpa = node_url.allocator_of(rt);
    const text = try node_url.text_argument(rt, input);
    defer gpa.free(text);
    if (text.len == 0) {
        return text_format.throw_parse_error(rt, parse_prefix, "Unexpected end of input");
    }
    if (text.len > std.math.maxInt(i32)) {
        return errors.throw_range_error(rt, "input.byteLength is too large");
    }
    var tree: data_tree.Tree = .{};
    defer data_tree.free_tree(gpa, &tree);
    var message: []u8 = &.{};
    defer gpa.free(message);
    const floor = stack_limit.stack_limit_of(rt);
    const root = core.parse(gpa, &tree, text, floor, &message) catch |err| switch (err) {
        error.OutOfMemory => node_url.out_of_memory(rt),
        error.StackOverflow => return stack_limit.throw_stack_overflow(rt),
        error.SyntaxError => {
            return text_format.throw_parse_error(rt, parse_prefix, message);
        },
    };
    return data_values.value_of_tree(rt, &tree, root);
}

test {
    _ = @import("bun-jsonc.test.zig");
}

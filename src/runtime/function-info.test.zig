//
// Tests function-info.zig.
//

const std = @import("std");
const function_info = @import("function-info.zig");
const runtime_state = @import("runtime-state.zig");

const testing = std.testing;

//
// A FunctionInfo record followed by its name bytes, as lowering lays them out.
//
const NamedRecord = extern struct {
    info: function_info.FunctionInfo,
    name: [8]u8,
};

test "name_of reads the bytes after the record" {
    var record: NamedRecord = .{
        .info = .{
            .code_address = 0,
            .kind = 0,
            .flags = 0,
            .length = 0,
            .name_length = 3,
            .module_index = 0,
            .source_address = 0,
            .source_start = 0,
            .source_length = 0,
        },
        .name = "abc\x00\x00\x00\x00\x00".*,
    };
    try testing.expectEqualStrings("abc", function_info.name_of(&record.info));
}

test "source_of gives the function's slice of the module source, or null without one" {
    const module_source = "let a = 1;\nfunction f(x) { return x; }\n";
    var info: function_info.FunctionInfo = .{
        .code_address = 0,
        .kind = 0,
        .flags = 0,
        .length = 1,
        .name_length = 0,
        .module_index = 0,
        .source_address = 0,
        .source_start = 11,
        .source_length = 27,
    };
    try testing.expectEqual(@as(?[]const u8, null), function_info.source_of(&info));
    info.source_address = @intFromPtr(module_source.ptr);
    try testing.expectEqualStrings("function f(x) { return x; }", function_info.source_of(&info).?);
}

fn compiled_stub(
    runtime: *runtime_state.Runtime,
    callee: u64,
    this: u64,
    argument_count: u64,
    arguments: [*]const u64,
    new_target: u64,
) callconv(.c) u64 {
    _ = runtime;
    _ = callee;
    _ = this;
    _ = arguments;
    _ = new_target;
    return argument_count + 1;
}

test "kind_of and code_of read the record's kind and code address" {
    var info: function_info.FunctionInfo = .{
        .code_address = @intFromPtr(&compiled_stub),
        .kind = @intFromEnum(function_info.FunctionKind.async_module_body),
        .flags = 0,
        .length = 0,
        .name_length = 0,
        .module_index = 0,
        .source_address = 0,
        .source_start = 0,
        .source_length = 0,
    };
    try testing.expectEqual(function_info.FunctionKind.async_module_body, function_info.kind_of(&info));
    info.kind = @intFromEnum(function_info.FunctionKind.normal);
    try testing.expectEqual(function_info.FunctionKind.normal, function_info.kind_of(&info));
    const code = function_info.code_of(&info);
    try testing.expectEqual(@intFromPtr(&compiled_stub), @intFromPtr(code));
}

test "the kind predicates match the spec's function kinds" {
    const Kind = function_info.FunctionKind;
    const constructors = [_]Kind{ .normal, .base_class_constructor, .derived_class_constructor };
    const arrows = [_]Kind{ .arrow, .async_arrow };
    const generators = [_]Kind{ .generator, .generator_method };
    const async_generators = [_]Kind{ .async_generator, .async_generator_method };
    const asyncs = [_]Kind{ .async_function, .async_arrow, .async_method, .async_module_body };
    for (std.enums.values(Kind)) |kind| {
        const in = struct {
            fn has(list: []const Kind, wanted: Kind) bool {
                return std.mem.indexOfScalar(Kind, list, wanted) != null;
            }
        };
        try testing.expectEqual(in.has(&constructors, kind), function_info.is_constructor_kind(kind));
        try testing.expectEqual(in.has(&arrows, kind), function_info.is_arrow_kind(kind));
        try testing.expectEqual(in.has(&generators, kind), function_info.is_generator_kind(kind));
        try testing.expectEqual(in.has(&async_generators, kind), function_info.is_async_generator_kind(kind));
        try testing.expectEqual(in.has(&asyncs, kind), function_info.is_async_kind(kind));
    }
}

//
// Tests function-info.zig.
//

const std = @import("std");
const function_info = @import("function-info.zig");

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

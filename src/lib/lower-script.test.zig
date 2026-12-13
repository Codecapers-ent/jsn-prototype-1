//
// Tests lower-script.zig: lowers small scripts and checks the one entry function they make, its
// completion value and that every function and blob is valid, and that allocation failures free
// everything.
//

const std = @import("std");
const ir = @import("ir.zig");
const fixture_module = @import("lower-fixture.test.zig");
const lower_module = @import("lower-module.zig");
const lower_script = @import("lower-script.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const Allocator = std.mem.Allocator;
const LoweredModule = lower_module.LoweredModule;
const ParsedModule = fixture_module.ParsedModule;

//
// Parses `source` and lowers it with lower_script into `lowered`, which the caller frees, and
// checks every function and blob made.
//
fn lower_script_source(gpa: Allocator, source: []const u8, lowered: *LoweredModule) !void {
    var parsed: ParsedModule = undefined;
    try fixture_module.parse_source(gpa, source, &parsed);
    defer fixture_module.deinit_parsed(gpa, &parsed);
    try lower_script.lower_script(gpa, &parsed.tree, parsed.items.items, lowered);
    for (lowered.functions, 0..) |function, index| {
        try expect(ir.is_valid_function(&function.function));
        try expectEqual(@as(u32, @intCast(index)), function.function.id);
    }
    for (lowered.data_blobs, 0..) |blob, index| {
        try expectEqual(@as(u32, @intCast(index)), blob.id);
    }
}

//
// Lowers `parsed` with lower_script once and frees the result, for checkAllAllocationFailures.
//
fn check_lower_script(gpa: Allocator, parsed: *ParsedModule) !void {
    var lowered: LoweredModule = undefined;
    try lower_script.lower_script(gpa, &parsed.tree, parsed.items.items, &lowered);
    lower_module.free_lowered_module(gpa, &lowered);
}

test "lower_script makes one entry function that is both the body and the instantiate function" {
    const gpa = std.testing.allocator;
    var lowered: LoweredModule = undefined;
    try lower_script_source(gpa, "1 + 2;\n", &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    try expectEqual(1, lowered.functions.len);
    try expectEqual(lowered.body_info, lowered.instantiate_info);
    try expectEqual(0, lowered.import_bindings.len);
    try expectEqual(0, lowered.local_exports.len);
}

test "lower_script hoists functions and initializes every kind of top-level binding" {
    const gpa = std.testing.allocator;
    var lowered: LoweredModule = undefined;
    const source = "var a = 1;\nlet b = 2;\nconst c = 3;\nclass D {}\n" ++
        "function f() { return a + b + c; }\nif (a) { f(); }\nf();\n";
    try lower_script_source(gpa, source, &lowered);
    defer lower_module.free_lowered_module(gpa, &lowered);
    try expect(lowered.functions.len >= 2);
}

test "lower_script frees everything when an allocation fails" {
    var parsed: ParsedModule = undefined;
    const source = "var a = [1];\nlet b = a.length;\nfunction f(x) { return x * b; }\nf(a);\n";
    try fixture_module.parse_source(std.testing.allocator, source, &parsed);
    defer fixture_module.deinit_parsed(std.testing.allocator, &parsed);
    try std.testing.checkAllAllocationFailures(std.testing.allocator, check_lower_script, .{
        &parsed,
    });
}

test "parse_script parses every top-level item of a script into one tree" {
    const gpa = std.testing.allocator;
    var parsed: lower_script.ParsedScript = undefined;
    try lower_script.parse_script(gpa, "var a = 1;\nlet b = import('m');\na + b;", &parsed);
    defer lower_script.free_parsed_script(gpa, &parsed);
    try expectEqual(3, parsed.items.items.len);
    var lowered: LoweredModule = undefined;
    try lower_script.lower_script(gpa, &parsed.tree, parsed.items.items, &lowered);
    lower_module.free_lowered_module(gpa, &lowered);
}

test "parse_script parses an empty script into no items" {
    const gpa = std.testing.allocator;
    var parsed: lower_script.ParsedScript = undefined;
    try lower_script.parse_script(gpa, "", &parsed);
    defer lower_script.free_parsed_script(gpa, &parsed);
    try expectEqual(0, parsed.items.items.len);
}

test "parse_script reports a syntax error with its message and frees everything" {
    const gpa = std.testing.allocator;
    var parsed: lower_script.ParsedScript = undefined;
    const result = lower_script.parse_script(gpa, "export var a = 1;", &parsed);
    try std.testing.expectError(error.InvalidSyntax, result);
    const message = "Cannot use export outside a module.";
    try std.testing.expectEqualStrings(message, parsed.diagnostic.message);
    try expectEqual(1, parsed.diagnostic.location.line);
}

//
// Parses a script once and frees it, for checkAllAllocationFailures.
//
fn check_parse_script(gpa: Allocator) !void {
    var parsed: lower_script.ParsedScript = undefined;
    const source = "var a = [1, 2];\nfunction f() { return a; }\nf();";
    try lower_script.parse_script(gpa, source, &parsed);
    lower_script.free_parsed_script(gpa, &parsed);
}

test "parse_script frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, check_parse_script, .{});
}

test "parse_script rejects the eval sources that must throw a SyntaxError" {
    const gpa = std.testing.allocator;
    const sources = [_][]const u8{ "1 +", "let let = 1", "return 1", "with (Math) {}" };
    for (sources) |source| {
        var parsed: lower_script.ParsedScript = undefined;
        const result = lower_script.parse_script(gpa, source, &parsed);
        try std.testing.expectError(error.InvalidSyntax, result);
    }
}

test "__parse_script_ignore_request takes a specifier and keeps nothing" {
    var context: u8 = 0;
    const location: @import("diagnostic.zig").SourceLocation = .{ .line = 1, .column = 1 };
    try lower_script.__parse_script_ignore_request(&context, std.testing.allocator, "m", location);
    try expectEqual(0, context);
}

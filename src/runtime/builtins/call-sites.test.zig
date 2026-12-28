//
// Tests of call-sites.zig: the capture and the formatting through Error.captureStackTrace and
// Error.prepareStackTrace, CallSite objects made for frames, their methods, and the lookups in the
// program's tables of functions and call positions.
//

const std = @import("std");
const call_sites = @import("call-sites.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const FunctionInfo = function_info.FunctionInfo;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// A FunctionInfo record followed by its name, as lowering lays one out, for a frame made by hand.
//
const NamedInfo = extern struct {
    //
    // The record.
    //
    info: FunctionInfo,

    //
    // The name's bytes after it.
    //
    name: [8]u8,
};

//
// Returns a record for a function named `name`, at most 8 bytes, of `kind` with `flags`.
//
fn named_info(name: []const u8, kind: function_info.FunctionKind, flags: u32) NamedInfo {
    var made: NamedInfo = .{
        .info = .{
            .code_address = 0,
            .kind = @intFromEnum(kind),
            .flags = flags,
            .length = 0,
            .name_length = @intCast(name.len),
            .module_index = 0,
            .source_address = 0,
            .source_start = 0,
            .source_length = 0,
        },
        .name = @splat(0),
    };
    @memcpy(made.name[0..name.len], name);
    return made;
}

//
// Calls the CallSite method `name` on `site`.
//
fn method(rt: *Runtime, site: Value, name: []const u8) Thrown!Value {
    const callee = try object.get_property(rt, site, object.key_from_bytes(rt, name));
    return function.call(rt, callee, site, &.{});
}

//
// An Error.prepareStackTrace that gives back the call sites it is passed.
//
fn give_sites(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    return define.argument(call, 1);
}

test "the stack of an object is what Error.prepareStackTrace makes of its call sites" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const constructor = test_runtime.lookup(rt, "Error");
    const key = object.key_from_bytes(rt, "prepareStackTrace");
    const prepare = define.create_function(rt, give_sites, key, 2);
    try object.set_property(rt, constructor, key, prepare);
    const target = object.create_plain_object(rt);
    try test_runtime.expect_value(test_runtime.call(rt, "Error.captureStackTrace", undefined_value, &.{target}), undefined_value);
    const sites = try object.get_property(rt, target, object.key_from_bytes(rt, "stack"));
    try testing.expect(value_module.is_object(sites));
    // A test's frames are not compiled frames, so there are none.
    try testing.expectEqual(@as(u64, 0), @import("../array.zig").length_of(sites));
    // With Error.prepareStackTrace no function, the stack is the usual text.
    try object.set_property(rt, constructor, key, undefined_value);
    const plain = object.create_plain_object(rt);
    try test_runtime.expect_value(test_runtime.call(rt, "Error.captureStackTrace", undefined_value, &.{plain}), undefined_value);
    const stack = try object.get_property(rt, plain, object.key_from_bytes(rt, "stack"));
    try testing.expect(value_module.is_string(stack));
}

test "a CallSite answers V8's methods for a function, a method and a constructor" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var plain_info = named_info("helper", .normal, 0);
    const callee = test_runtime.lookup(rt, "Array.of");
    const plain = try call_sites.create_call_site(rt, &.{
        .info = &plain_info.info,
        .callee = callee,
        .this = undefined_value,
        .new_target = undefined_value,
        .line = 3,
        .column = 7,
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, plain, "getFunctionName")), "helper");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, method(rt, plain, "getLineNumber")), 3);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, method(rt, plain, "getColumnNumber")), 7);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "isToplevel")), value_module.true_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getTypeName")), null_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getMethodName")), null_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getFunction")), callee);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getFileName")), null_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getEvalOrigin")), undefined_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "isEval")), value_module.false_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "isConstructor")), value_module.false_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, plain, "getPromiseIndex")), null_value);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, plain, "toString")), "helper (<anonymous>:3:7)");

    // A method of an object, found by its key, in strict mode code.
    var method_info = named_info("find", .method, function_info.flag_strict);
    const holder = object.create_plain_object(rt);
    try object.set_property(rt, holder, object.key_from_bytes(rt, "find"), callee);
    const in_method = try call_sites.create_call_site(rt, &.{
        .info = &method_info.info,
        .callee = callee,
        .this = holder,
        .new_target = undefined_value,
        .line = 0,
        .column = 0,
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, in_method, "getTypeName")), "Object");
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, in_method, "getMethodName")), "find");
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, in_method, "getThis")), undefined_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, in_method, "getFunction")), undefined_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, in_method, "getLineNumber")), null_value);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, in_method, "toString")), "Object.find (<anonymous>)");

    // A function with no name stored under another key, and one held under two keys.
    var anonymous_info = named_info("", .normal, 0);
    const other = object.create_plain_object(rt);
    try object.set_property(rt, other, object.key_from_bytes(rt, "run"), callee);
    const anonymous = try call_sites.create_call_site(rt, &.{
        .info = &anonymous_info.info,
        .callee = callee,
        .this = other,
        .new_target = undefined_value,
        .line = 1,
        .column = 2,
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, anonymous, "getMethodName")), "run");
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, anonymous, "toString")), "Object.run (<anonymous>:1:2)");
    try object.set_property(rt, other, object.key_from_bytes(rt, "again"), callee);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, anonymous, "getMethodName")), null_value);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, anonymous, "toString")), "Object.<anonymous> (<anonymous>:1:2)");

    // A constructor.
    var constructor_info = named_info("Point", .base_class_constructor, function_info.flag_strict);
    const made = try call_sites.create_call_site(rt, &.{
        .info = &constructor_info.info,
        .callee = callee,
        .this = object.create_plain_object(rt),
        .new_target = callee,
        .line = 5,
        .column = 1,
    });
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, made, "isConstructor")), value_module.true_value);
    try test_runtime.expect_value(test_runtime.outcome_of(rt, method(rt, made, "getTypeName")), null_value);
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, made, "toString")), "new Point (<anonymous>:5:1)");

    // Top-level code with no name is its location alone.
    var body_info = named_info("", .module_body, function_info.flag_strict);
    const top = try call_sites.create_call_site(rt, &.{
        .info = &body_info.info,
        .callee = callee,
        .this = undefined_value,
        .new_target = undefined_value,
        .line = 9,
        .column = 4,
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, method(rt, top, "toString")), "<anonymous>:9:4");

    // A method called on something that is not a CallSite throws V8's TypeError.
    const get_file_name = try object.get_property(rt, plain, object.key_from_bytes(rt, "getFileName"));
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, get_file_name, object.create_plain_object(rt), &.{})), "TypeError");
}

//
// A ProgramInfo record with its tables after it, laid out as the linker writes them.
//
const Tables = extern struct {
    //
    // The record.
    //
    program: program_info.ProgramInfo,

    //
    // Two functions, at 0x1000 and 0x2000, 0x100 bytes each.
    //
    functions: [2][24]u8,

    //
    // Two call positions in the first function and one in the second.
    //
    positions: [3][16]u8,
};

test "a return address finds its function and the call position before it" {
    var tables: Tables = undefined;
    @memset(std.mem.asBytes(&tables), 0);
    const base = @intFromPtr(&tables);
    tables.program.call_site_functions_offset = @offsetOf(Tables, "functions");
    tables.program.call_site_function_count = 2;
    tables.program.call_site_positions_offset = @offsetOf(Tables, "positions");
    tables.program.call_site_position_count = 3;
    const starts = [_]u64{ 0x1000, 0x2000 };
    for (starts, 0..) |start, index| {
        std.mem.writeInt(u64, tables.functions[index][0..8], base + start -% base, .little);
        std.mem.writeInt(u32, tables.functions[index][8..12], 0x100, .little);
        std.mem.writeInt(u32, tables.functions[index][12..16], 64, .little);
    }
    const marks = [_][3]u64{ .{ 0x1010, 4, 2 }, .{ 0x1040, 6, 9 }, .{ 0x2008, 11, 1 } };
    for (marks, 0..) |mark, index| {
        std.mem.writeInt(u64, tables.positions[index][0..8], mark[0], .little);
        std.mem.writeInt(u32, tables.positions[index][8..12], @intCast(mark[1]), .little);
        std.mem.writeInt(u32, tables.positions[index][12..16], @intCast(mark[2]), .little);
    }
    const program = &tables.program;
    try testing.expect(call_sites.find_function(program, base + 0x0800) == null);
    try testing.expect(call_sites.find_function(program, base + 0x1000) == null);
    try testing.expectEqual(&tables.functions[0], call_sites.find_function(program, base + 0x1050).?);
    try testing.expectEqual(&tables.functions[1], call_sites.find_function(program, base + 0x2004).?);
    try testing.expect(call_sites.find_function(program, base + 0x2200) == null);
    try testing.expectEqual(&tables.positions[1], call_sites.find_position(program, base + 0x1000, base + 0x1050).?);
    try testing.expectEqual(&tables.positions[0], call_sites.find_position(program, base + 0x1000, base + 0x1020).?);
    try testing.expect(call_sites.find_position(program, base + 0x1000, base + 0x1008) == null);
    try testing.expect(call_sites.find_position(program, base + 0x2000, base + 0x2004) == null);
    try testing.expectEqual(&tables.positions[2], call_sites.find_position(program, base + 0x2000, base + 0x2010).?);
    var empty: program_info.ProgramInfo = undefined;
    @memset(std.mem.asBytes(&empty), 0);
    try testing.expect(call_sites.find_function(&empty, 0x1000) == null);
    try testing.expect(call_sites.find_position(&empty, 0, 0x1000) == null);
}

test "the walk ends at a frame pointer that is not the next frame" {
    try testing.expect(call_sites.next_frame_pointer(0, 0x10000) == null);
    try testing.expect(call_sites.next_frame_pointer(0x1004, 0x10000) == null);
    try testing.expect(call_sites.next_frame_pointer(0xfff8, 0x10000) == null);
    var frame = [2]u64{ 0, 0 };
    const at = @intFromPtr(&frame);
    frame[0] = at - 16;
    try testing.expect(call_sites.next_frame_pointer(at, at + 4096) == null);
    frame[0] = at + 64;
    try testing.expectEqual(at + 64, call_sites.next_frame_pointer(at, at + 4096).?);
    try testing.expect(call_sites.next_frame_pointer(at, at + 32) == null);
}

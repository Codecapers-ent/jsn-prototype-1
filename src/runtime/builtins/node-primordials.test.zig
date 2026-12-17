//
// Tests node-primordials.zig: evaluating node:internal/primordials against module records
// made by hand, the frozen null-prototype object it fills, copied constructors, prototypes,
// accessors and symbol keys in own-keys order, bound and uncurried function names and
// lengths, the Safe functions, Promise's bound statics, and reading values from the global
// object when the module evaluates and when the Safe promise functions run.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_primordials = @import("node-primordials.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A ProgramInfo followed by its one module record, as the linker lays them out.
//
const Program = extern struct {
    program: ProgramInfo,
    modules: [1]ModuleInfo,
};

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Returns a global's value by name.
//
fn global_value(rt: *Runtime, name: []const u8) !Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    return property(rt, global, name);
}

//
// Records a call: appends its first argument and its `this` to the arrays in the first two
// slots and returns the value in the third slot.
//
fn record_call(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const slots = define.slots_of(call.callee);
    array.append(rt, slots[0], define.argument(call, 0));
    array.append(rt, slots[1], call.this);
    return slots[2];
}

//
// A recorder function and the arrays it records its first arguments and `this` values in.
//
const Recorder = struct {
    function_value: Value,
    arguments: Value,
    thises: Value,
};

//
// Makes a recorder function named `name` returning `result`.
//
fn make_recorder(rt: *Runtime, name: []const u8, result: Value) Recorder {
    const made = define.create_function(rt, record_call, define.key_of(rt, name), 1);
    const arguments = array.create_array(rt, 0);
    const thises = array.create_array(rt, 0);
    define.slots_of(made)[0] = arguments;
    define.slots_of(made)[1] = thises;
    define.slots_of(made)[2] = result;
    return .{
        .function_value = made,
        .arguments = arguments,
        .thises = thises,
    };
}

//
// Returns element `index` of an array a recorder filled.
//
fn element(rt: *Runtime, values: Value, index: u32) !Value {
    return object.get_property(rt, values, object.index_key(index));
}

//
// Checks a function's name and length.
//
fn expect_name_length(rt: *Runtime, target: Value, name: []const u8, length: f64) !void {
    const actual_name = try property(rt, target, "name");
    try testing.expect(string.equals_latin1(rt, actual_name, name));
    const actual_length = try property(rt, target, "length");
    try testing.expectEqual(length, value_module.to_number_unchecked(actual_length));
}

//
// Returns the position of `name` in an object's own string keys, or null when it has no
// such key.
//
fn key_position(rt: *Runtime, target: Value, name: []const u8) !?usize {
    const keys = try object.own_property_keys(rt, target);
    for (object.keys_of(keys), 0..) |key, position| {
        if (value_module.is_string(key)) {
            if (string.equals_latin1(rt, key, name)) {
                return position;
            }
        }
    }
    return null;
}

//
// Checks that a call threw an error whose name is `name`, clearing the pending exception.
//
fn expect_thrown_name(rt: *Runtime, result: anytype, name: []const u8) !void {
    if (result) |_| {
        return error.TestExpectedThrow;
    } else |_| {}
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    try testing.expect(value_module.is_object(thrown));
    const actual = try property(rt, thrown, "name");
    try testing.expect(string.equals_latin1(rt, actual, name));
}

//
// Attaches a recorder to a promise's then, runs the jobs and returns the recorder, whose
// first recorded argument is the value the promise resolved with.
//
fn record_resolution(rt: *Runtime, promise_value: Value) !Recorder {
    const recorder = make_recorder(rt, "onFulfilled", undefined_value);
    const then_function = try property(rt, promise_value, "then");
    _ = try function.call(rt, then_function, promise_value, &.{recorder.function_value});
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    return recorder;
}

test "evaluate_primordials fills the frozen primordials object" {
    //
    // The default export is a frozen null-prototype object whose properties are enumerable
    // and, after freezing, neither writable nor configurable. Constructors, namespaces and
    // globals are the global object's own values, prototype functions are uncurried bound
    // call functions with Apply variants, accessors become Get and Set functions, symbol
    // keys are named Symbol<Name>, and overwritten names keep the place of their first
    // assignment, before the Safe functions at the end.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const exports = [_]ExportInfo{.{
        .name_address = @intFromPtr("default".ptr),
        .name_length = "default".len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = 0,
    }};
    var program: Program = .{
        .program = .{
            .module_count = 1,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{.{
            .instantiate_info = 0,
            .body_info = 0,
            .flags = 0,
            .path_address = @intFromPtr("node:internal/primordials".ptr),
            .path_length = "node:internal/primordials".len,
            .requested_modules_address = 0,
            .requested_module_count = 0,
            .environment_cell_address = 0,
            .exports_address = @intFromPtr(&exports),
            .export_count = exports.len,
        }},
    };
    var globals = [_]u64{value_module.empty_value};
    program.program.globals_address = @intFromPtr(&globals);
    program.program.globals_count = globals.len;
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);
    try node_primordials.evaluate_primordials(rt, 0);
    const primordials = globals[0];
    try testing.expect(value_module.is_object(primordials));
    try testing.expectEqual(
        value_module.null_value,
        try object.get_prototype_of(rt, primordials),
    );
    try testing.expect(!try object.is_extensible(rt, primordials));
    var descriptor: object.PropertyDescriptor = .{};
    const array_key = define.key_of(rt, "Array");
    try testing.expect(try object.get_own_property(rt, primordials, array_key, &descriptor));
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable == 0);
    const keys = try object.own_property_keys(rt, primordials);
    try testing.expect(object.keys_of(keys).len > 500);
    const last_key = object.keys_of(keys)[object.keys_of(keys).len - 1];
    try testing.expect(string.equals_latin1(rt, last_key, "hardenRegExp"));

    try testing.expectEqual(try global_value(rt, "Array"), try property(rt, primordials, "Array"));
    try testing.expectEqual(
        test_runtime.number(1),
        try property(rt, primordials, "ArrayLength"),
    );
    const array_name = try property(rt, primordials, "ArrayName");
    try testing.expect(string.equals_latin1(rt, array_name, "Array"));
    const push = try property(rt, primordials, "ArrayPrototypePush");
    try expect_name_length(rt, push, "bound call", 1);
    const list = array.create_array_from(rt, &.{test_runtime.number(1)});
    const pushed = try function.call(
        rt,
        push,
        undefined_value,
        &.{ list, test_runtime.number(2) },
    );
    try testing.expectEqual(test_runtime.number(2), pushed);
    try testing.expectEqual(@as(u64, 2), array.length_of(list));
    const push_apply = try property(rt, primordials, "ArrayPrototypePushApply");
    try expect_name_length(rt, push_apply, "bound apply", 2);
    const arguments = array.create_array_from(rt, &.{test_runtime.number(3)});
    _ = try function.call(rt, push_apply, undefined_value, &.{ list, arguments });
    try testing.expectEqual(@as(u64, 3), array.length_of(list));

    const get_size = try property(rt, primordials, "MapPrototypeGetSize");
    try expect_name_length(rt, get_size, "bound call", 1);
    const map_constructor = try global_value(rt, "Map");
    const map = try function.construct(rt, map_constructor, &.{}, map_constructor);
    const size = try function.call(rt, get_size, undefined_value, &.{map});
    try testing.expectEqual(test_runtime.number(0), size);
    const species_getter = try property(rt, primordials, "PromiseGetSymbolSpecies");
    try expect_name_length(rt, species_getter, "get [Symbol.species]", 0);
    const iterator_symbol = runtime_state.well_known_symbol(rt, .iterator);
    try testing.expectEqual(iterator_symbol, try property(rt, primordials, "SymbolIterator"));
    const get_proto = try property(rt, primordials, "ObjectPrototypeGet__proto__");
    try expect_name_length(rt, get_proto, "bound call", 1);
    const set_proto = try property(rt, primordials, "ObjectPrototypeSet__proto__");
    try expect_name_length(rt, set_proto, "bound call", 1);
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "ArrayPrototypeConstructor"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FunctionPrototypeCaller"),
    );

    const uint8_array = try global_value(rt, "Uint8Array");
    const typed_array = try object.get_prototype_of(rt, uint8_array);
    try testing.expectEqual(typed_array, try property(rt, primordials, "TypedArray"));
    const typed_length = try property(rt, primordials, "TypedArrayPrototypeGetLength");
    try testing.expect(typed_length != undefined_value);
    try testing.expectEqual(try global_value(rt, "JSON"), try property(rt, primordials, "JSON"));
    try testing.expectEqual(
        try property(rt, try global_value(rt, "JSON"), "parse"),
        try property(rt, primordials, "JSONParse"),
    );
    try testing.expectEqual(try global_value(rt, "Math"), try property(rt, primordials, "Math"));
    try testing.expectEqual(
        try global_value(rt, "Reflect"),
        try property(rt, primordials, "Reflect"),
    );
    try testing.expectEqual(
        try global_value(rt, "Atomics"),
        try property(rt, primordials, "Atomics"),
    );
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(global, try property(rt, primordials, "globalThis"));
    try testing.expectEqual(
        try global_value(rt, "decodeURI"),
        try property(rt, primordials, "decodeURI"),
    );
    try testing.expectEqual(
        try global_value(rt, "parseInt"),
        try property(rt, primordials, "parseInt"),
    );

    const uncurry_this = try property(rt, primordials, "uncurryThis");
    try expect_name_length(rt, uncurry_this, "bound bind", 1);
    const apply_bind = try property(rt, primordials, "applyBind");
    try expect_name_length(rt, apply_bind, "bound bind", 1);
    try testing.expectEqual(
        try global_value(rt, "Map"),
        try property(rt, primordials, "SafeMap"),
    );
    try testing.expectEqual(
        try global_value(rt, "WeakRef"),
        try property(rt, primordials, "SafeWeakRef"),
    );
    const has_instance = try property(rt, primordials, "FunctionPrototypeSymbolHasInstance");
    try expect_name_length(rt, has_instance, "bound call", 1);
    const array_constructor = try global_value(rt, "Array");
    const is_instance = try function.call(
        rt,
        has_instance,
        undefined_value,
        &.{ array_constructor, list },
    );
    try testing.expectEqual(value_module.true_value, is_instance);
    const array_iterator = try property(rt, primordials, "ArrayPrototypeSymbolIterator");
    try expect_name_length(rt, array_iterator, "bound call", 1);
    const iterator = try function.call(rt, array_iterator, undefined_value, &.{list});
    try testing.expect(value_module.is_object(iterator));

    const safe_map_position = (try key_position(rt, primordials, "SafeMap")).?;
    const has_instance_position = (try key_position(
        rt,
        primordials,
        "FunctionPrototypeSymbolHasInstance",
    )).?;
    const array_iterator_position = (try key_position(
        rt,
        primordials,
        "ArrayPrototypeSymbolIterator",
    )).?;
    const promise_resolve_position = (try key_position(rt, primordials, "PromiseResolve")).?;
    try testing.expect(has_instance_position < safe_map_position);
    try testing.expect(array_iterator_position < safe_map_position);
    try testing.expect(promise_resolve_position < safe_map_position);
}

test "Safe functions and bound Promise statics behave as the JavaScript did" {
    //
    // The Safe promise arrows are anonymous, SafeArrayIterator and SafeStringIterator are
    // named constructible functions returning the value's iterator, hardenRegExp returns its
    // argument, and Promise's statics are bound to Promise under their copied names.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = try node_primordials.__make_primordials(rt);

    const safe_finally = try property(rt, primordials, "SafePromisePrototypeFinally");
    try expect_name_length(rt, safe_finally, "", 2);
    const safe_all = try property(rt, primordials, "SafePromiseAll");
    try expect_name_length(rt, safe_all, "", 1);
    const safe_all_void = try property(rt, primordials, "SafePromiseAllReturnVoid");
    try expect_name_length(rt, safe_all_void, "", 1);
    const harden = try property(rt, primordials, "hardenRegExp");
    try expect_name_length(rt, harden, "", 1);
    try testing.expect(!object.is_constructor(safe_all));
    try testing.expect(!object.is_constructor(harden));
    try expect_thrown_name(
        rt,
        function.construct(rt, harden, &.{test_runtime.number(1)}, harden),
        "TypeError",
    );
    const regexp = object.create_plain_object(rt);
    try testing.expectEqual(
        regexp,
        try function.call(rt, harden, undefined_value, &.{regexp}),
    );

    const promise_resolve = try property(rt, primordials, "PromiseResolve");
    try expect_name_length(rt, promise_resolve, "bound resolve", 1);
    const resolved = try function.call(
        rt,
        promise_resolve,
        undefined_value,
        &.{test_runtime.number(5)},
    );
    const resolution = try record_resolution(rt, resolved);
    try testing.expectEqual(test_runtime.number(5), try element(rt, resolution.arguments, 0));

    const all_result = try function.call(
        rt,
        safe_all,
        undefined_value,
        &.{array.create_array_from(rt, &.{resolved})},
    );
    const all_resolution = try record_resolution(rt, all_result);
    const all_values = try element(rt, all_resolution.arguments, 0);
    try testing.expectEqual(test_runtime.number(5), try element(rt, all_values, 0));
    const void_result = try function.call(
        rt,
        safe_all_void,
        undefined_value,
        &.{array.create_array_from(rt, &.{resolved})},
    );
    const void_resolution = try record_resolution(rt, void_result);
    try testing.expectEqual(undefined_value, try element(rt, void_resolution.arguments, 0));

    const on_finally = make_recorder(rt, "onFinally", undefined_value);
    const finally_result = try function.call(
        rt,
        safe_finally,
        undefined_value,
        &.{ resolved, on_finally.function_value },
    );
    const finally_resolution = try record_resolution(rt, finally_result);
    try testing.expectEqual(@as(u64, 1), array.length_of(on_finally.arguments));
    try testing.expectEqual(
        test_runtime.number(5),
        try element(rt, finally_resolution.arguments, 0),
    );

    const safe_array_iterator = try property(rt, primordials, "SafeArrayIterator");
    try expect_name_length(rt, safe_array_iterator, "SafeArrayIterator", 1);
    try testing.expect(object.is_constructor(safe_array_iterator));
    const list = array.create_array_from(rt, &.{ test_runtime.number(1), test_runtime.number(2) });
    const list_iterator = try function.call(rt, safe_array_iterator, undefined_value, &.{list});
    const next_function = try property(rt, list_iterator, "next");
    const first = try function.call(rt, next_function, list_iterator, &.{});
    try testing.expectEqual(test_runtime.number(1), try property(rt, first, "value"));
    try expect_thrown_name(
        rt,
        function.call(rt, safe_array_iterator, undefined_value, &.{value_module.null_value}),
        "TypeError",
    );
    try expect_thrown_name(
        rt,
        function.call(
            rt,
            safe_array_iterator,
            undefined_value,
            &.{object.create_plain_object(rt)},
        ),
        "TypeError",
    );
    const made_iterator = try function.construct(
        rt,
        safe_array_iterator,
        &.{list},
        safe_array_iterator,
    );
    try testing.expect(value_module.is_object(made_iterator));
    try testing.expect(try property(rt, made_iterator, "next") != undefined_value);

    const safe_string_iterator = try property(rt, primordials, "SafeStringIterator");
    try expect_name_length(rt, safe_string_iterator, "SafeStringIterator", 1);
    const text_iterator = try function.call(
        rt,
        safe_string_iterator,
        undefined_value,
        &.{test_runtime.text(rt, "ab")},
    );
    const text_next = try property(rt, text_iterator, "next");
    const first_letter = try function.call(rt, text_next, text_iterator, &.{});
    const letter = try property(rt, first_letter, "value");
    try testing.expect(string.equals_latin1(rt, letter, "a"));
    try expect_thrown_name(
        rt,
        function.call(rt, safe_string_iterator, undefined_value, &.{test_runtime.number(42)}),
        "TypeError",
    );
}

test "Safe promise functions read Promise from the global object at call time" {
    //
    // Replacing the Promise global after the primordials are made changes what
    // SafePromiseAll, SafePromiseAllReturnVoid and SafePromisePrototypeFinally call, as the
    // arrow functions reading the Promise identifier did.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = try node_primordials.__make_primordials(rt);
    const sentinel = object.create_plain_object(rt);
    const all_recorder = make_recorder(rt, "all", sentinel);
    const fake_promise = object.create_plain_object(rt);
    define.define_value(rt, fake_promise, "all", all_recorder.function_value, 7);
    const global = runtime_state.intrinsic(rt, .global_object);
    try object.set_property(rt, global, define.key_of(rt, "Promise"), fake_promise);

    const safe_all = try property(rt, primordials, "SafePromiseAll");
    const promises = array.create_array(rt, 0);
    const all_result = try function.call(rt, safe_all, undefined_value, &.{promises});
    try testing.expectEqual(sentinel, all_result);
    try testing.expectEqual(fake_promise, try element(rt, all_recorder.thises, 0));
    try testing.expectEqual(promises, try element(rt, all_recorder.arguments, 0));

    const then_sentinel = object.create_plain_object(rt);
    const then_recorder = make_recorder(rt, "then", then_sentinel);
    define.define_value(rt, sentinel, "then", then_recorder.function_value, 7);
    const safe_all_void = try property(rt, primordials, "SafePromiseAllReturnVoid");
    const void_result = try function.call(rt, safe_all_void, undefined_value, &.{promises});
    try testing.expectEqual(then_sentinel, void_result);
    try testing.expectEqual(sentinel, try element(rt, then_recorder.thises, 0));
    const callback = try element(rt, then_recorder.arguments, 0);
    try expect_name_length(rt, callback, "", 0);
    try testing.expectEqual(
        undefined_value,
        try function.call(rt, callback, undefined_value, &.{}),
    );

    const finally_recorder = make_recorder(rt, "finally", then_sentinel);
    const fake_prototype = object.create_plain_object(rt);
    define.define_value(rt, fake_prototype, "finally", finally_recorder.function_value, 7);
    define.define_value(rt, fake_promise, "prototype", fake_prototype, 7);
    const safe_finally = try property(rt, primordials, "SafePromisePrototypeFinally");
    const on_finally = make_recorder(rt, "onFinally", undefined_value);
    const finally_result = try function.call(
        rt,
        safe_finally,
        undefined_value,
        &.{ sentinel, on_finally.function_value },
    );
    try testing.expectEqual(then_sentinel, finally_result);
    try testing.expectEqual(sentinel, try element(rt, finally_recorder.thises, 0));
    const finally_argument = try element(rt, finally_recorder.arguments, 0);
    try testing.expectEqual(on_finally.function_value, finally_argument);
}

test "primordials values come from the global object when the module evaluates" {
    //
    // A replaced Array is the one copied, a deleted Float16Array and Atomics are skipped, a
    // deleted decodeURI is present as undefined, and a deleted Array makes the copy throw a
    // ReferenceError, as reading the identifiers did.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const global = runtime_state.intrinsic(rt, .global_object);
    const fake_array = define.create_function(rt, record_call, define.key_of(rt, "FakeArray"), 1);
    const fake_prototype = object.create_plain_object(rt);
    const fake_push = make_recorder(rt, "push", test_runtime.number(1));
    define.define_value(rt, fake_prototype, "push", fake_push.function_value, 7);
    define.define_value(rt, fake_array, "prototype", fake_prototype, 7);
    try object.set_property(rt, global, define.key_of(rt, "Array"), fake_array);
    _ = try object.delete(rt, global, define.key_of(rt, "Float16Array"));
    _ = try object.delete(rt, global, define.key_of(rt, "Atomics"));
    _ = try object.delete(rt, global, define.key_of(rt, "decodeURI"));
    const primordials = try node_primordials.__make_primordials(rt);
    try testing.expectEqual(fake_array, try property(rt, primordials, "Array"));
    const push = try property(rt, primordials, "ArrayPrototypePush");
    try expect_name_length(rt, push, "bound call", 1);
    const list = array.create_array(rt, 0);
    _ = try function.call(rt, push, undefined_value, &.{ list, test_runtime.number(2) });
    try testing.expectEqual(list, try element(rt, fake_push.thises, 0));
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "Float16Array"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "Atomics"),
    );
    try testing.expect(try key_position(rt, primordials, "decodeURI") != null);
    try testing.expectEqual(undefined_value, try property(rt, primordials, "decodeURI"));

    var second_host: test_runtime.TestRuntime = undefined;
    second_host.init();
    defer second_host.deinit();
    const second_rt = second_host.rt;
    const second_global = runtime_state.intrinsic(second_rt, .global_object);
    _ = try object.delete(second_rt, second_global, define.key_of(second_rt, "Array"));
    try expect_thrown_name(
        second_rt,
        node_primordials.__make_primordials(second_rt),
        "ReferenceError",
    );
}

test "copying properties skips, names and uncurries as the JavaScript did" {
    //
    // Data functions copied with uncurry get bound call and bound apply variants, values and
    // accessor halves are copied under Get and Set names, constructor, prototype, caller and
    // arguments and symbols without a "Symbol." description are skipped, a "Symbol." symbol
    // and an index key are copied, and a primitive source and an empty key throw TypeErrors.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = object.create_object(rt, value_module.null_value);
    const context: node_primordials.CopyContext = .{
        .primordials = primordials,
        .uncurry_this = try node_primordials.__make_uncurry_this(rt),
        .apply_bind = try node_primordials.__make_apply_bind(rt),
    };
    const source = object.create_plain_object(rt);
    const method = make_recorder(rt, "method", test_runtime.number(3));
    define.define_value(rt, source, "method", method.function_value, 7);
    define.define_value(rt, source, "answer", test_runtime.number(42), 7);
    define.define_value(rt, source, "constructor", test_runtime.number(1), 7);
    define.define_value(rt, source, "prototype", test_runtime.number(1), 7);
    define.define_value(rt, source, "caller", test_runtime.number(1), 7);
    define.define_value(rt, source, "arguments", test_runtime.number(1), 7);
    define.define_value(rt, source, "0", test_runtime.text(rt, "zero"), 7);
    const getter = make_recorder(rt, "get size", test_runtime.number(9));
    const setter = make_recorder(rt, "set size", undefined_value);
    object.define_accessor_with_attributes(
        rt,
        source,
        define.key_of(rt, "size"),
        getter.function_value,
        setter.function_value,
        7,
    );
    const only_getter = make_recorder(rt, "get only", test_runtime.number(4));
    object.define_accessor_with_attributes(
        rt,
        source,
        define.key_of(rt, "only"),
        only_getter.function_value,
        undefined_value,
        7,
    );
    const foo_symbol = symbol.create_symbol(rt, test_runtime.text(rt, "Symbol.fooBar"));
    try object.set_property(rt, source, foo_symbol, test_runtime.number(11));
    const plain_symbol = symbol.create_symbol(rt, test_runtime.text(rt, "plain"));
    try object.set_property(rt, source, plain_symbol, test_runtime.number(12));
    const no_description = symbol.create_symbol(rt, undefined_value);
    try object.set_property(rt, source, no_description, test_runtime.number(13));

    try node_primordials.__copy_properties(
        rt,
        &context,
        source,
        string.string_from_latin1(rt, "FakePrototype"),
        true,
    );
    const copied_method = try property(rt, primordials, "FakePrototypeMethod");
    try expect_name_length(rt, copied_method, "bound call", 1);
    const receiver = object.create_plain_object(rt);
    const method_result = try function.call(
        rt,
        copied_method,
        undefined_value,
        &.{ receiver, test_runtime.number(8) },
    );
    try testing.expectEqual(test_runtime.number(3), method_result);
    try testing.expectEqual(receiver, try element(rt, method.thises, 0));
    try testing.expectEqual(test_runtime.number(8), try element(rt, method.arguments, 0));
    const copied_apply = try property(rt, primordials, "FakePrototypeMethodApply");
    try expect_name_length(rt, copied_apply, "bound apply", 2);
    try testing.expectEqual(
        test_runtime.number(42),
        try property(rt, primordials, "FakePrototypeAnswer"),
    );
    const zero = try property(rt, primordials, "FakePrototype0");
    try testing.expect(string.equals_latin1(rt, zero, "zero"));
    try testing.expectEqual(
        test_runtime.number(11),
        try property(rt, primordials, "FakePrototypeSymbolFooBar"),
    );
    const get_size = try property(rt, primordials, "FakePrototypeGetSize");
    try expect_name_length(rt, get_size, "bound call", 1);
    const set_size = try property(rt, primordials, "FakePrototypeSetSize");
    try expect_name_length(rt, set_size, "bound call", 1);
    try testing.expect(try key_position(rt, primordials, "FakePrototypeGetOnly") != null);
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeSetOnly"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeConstructor"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypePrototype"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeCaller"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeArguments"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeSymbolPlain"),
    );

    const uncurried_context: node_primordials.CopyContext = .{
        .primordials = object.create_object(rt, value_module.null_value),
        .uncurry_this = context.uncurry_this,
        .apply_bind = context.apply_bind,
    };
    try node_primordials.__copy_properties(
        rt,
        &uncurried_context,
        source,
        string.string_from_latin1(rt, "Fake"),
        false,
    );
    try testing.expectEqual(
        method.function_value,
        try property(rt, uncurried_context.primordials, "FakeMethod"),
    );
    try testing.expectEqual(
        getter.function_value,
        try property(rt, uncurried_context.primordials, "FakeGetSize"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, uncurried_context.primordials, "FakeMethodApply"),
    );

    try expect_thrown_name(
        rt,
        node_primordials.__copy_properties(
            rt,
            &context,
            test_runtime.number(42),
            string.string_from_latin1(rt, "Fake"),
            false,
        ),
        "TypeError",
    );
    const empty_key_source = object.create_plain_object(rt);
    const empty_key = object.key_from_string(rt, string.string_from_latin1(rt, ""));
    try object.set_property(rt, empty_key_source, empty_key, test_runtime.number(1));
    try expect_thrown_name(
        rt,
        node_primordials.__copy_properties(
            rt,
            &context,
            empty_key_source,
            string.string_from_latin1(rt, "Fake"),
            false,
        ),
        "TypeError",
    );
}

test "copying a constructor copies its prototype only when truthy" {
    //
    // The constructor and its own properties are copied under its name, its prototype's
    // under `<Name>Prototype`, a falsy prototype is not copied, and a primitive constructor
    // is assigned before the copy throws.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = object.create_object(rt, value_module.null_value);
    const context: node_primordials.CopyContext = .{
        .primordials = primordials,
        .uncurry_this = try node_primordials.__make_uncurry_this(rt),
        .apply_bind = try node_primordials.__make_apply_bind(rt),
    };
    const fake = define.create_function(rt, record_call, define.key_of(rt, "Fake"), 2);
    define.define_value(rt, fake, "answer", test_runtime.number(42), 7);
    const prototype = object.create_plain_object(rt);
    const method = make_recorder(rt, "method", undefined_value);
    define.define_value(rt, prototype, "method", method.function_value, 7);
    define.define_value(rt, fake, "prototype", prototype, 7);
    try node_primordials.__copy_constructor(rt, &context, "Fake", fake);
    try testing.expectEqual(fake, try property(rt, primordials, "Fake"));
    try testing.expectEqual(test_runtime.number(42), try property(rt, primordials, "FakeAnswer"));
    const copied = try property(rt, primordials, "FakePrototypeMethod");
    try expect_name_length(rt, copied, "bound call", 1);

    const bare = define.create_function(rt, record_call, define.key_of(rt, "Bare"), 0);
    define.define_value(rt, bare, "prototype", value_module.false_value, 7);
    try node_primordials.__copy_constructor(rt, &context, "Bare", bare);
    try testing.expectEqual(bare, try property(rt, primordials, "Bare"));
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "BarePrototypeMethod"),
    );

    try expect_thrown_name(
        rt,
        node_primordials.__copy_constructor(rt, &context, "Numberish", test_runtime.number(7)),
        "TypeError",
    );
    try testing.expectEqual(test_runtime.number(7), try property(rt, primordials, "Numberish"));
}

test "key names capitalise the first code unit" {
    //
    // String and index keys capitalise their first unit, a symbol key is named from its
    // description after "Symbol.", ß and ﬀ grow to SS and FF, a lone surrogate stays, and
    // an empty name throws. Skipped keys and the starts-with check follow the JavaScript.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const push_name = try node_primordials.__key_name(rt, define.key_of(rt, "push"));
    try testing.expect(string.equals_latin1(rt, push_name, "Push"));
    const index_name = try node_primordials.__key_name(rt, object.index_key(0));
    try testing.expect(string.equals_latin1(rt, index_name, "0"));
    const iterator_name = try node_primordials.__key_name(
        rt,
        runtime_state.well_known_symbol(rt, .iterator),
    );
    try testing.expect(string.equals_latin1(rt, iterator_name, "SymbolIterator"));
    const foo = symbol.create_symbol(rt, test_runtime.text(rt, "Symbol.fooBar"));
    const foo_name = try node_primordials.__key_name(rt, foo);
    try testing.expect(string.equals_latin1(rt, foo_name, "SymbolFooBar"));

    const sharp = try node_primordials.__capitalised(
        rt,
        string.string_from_wtf8(rt, "ßeta"),
    );
    try testing.expect(string.equals(rt, sharp, string.string_from_wtf8(rt, "SSeta")));
    const ligature = try node_primordials.__capitalised(rt, string.string_from_wtf8(rt, "ﬀ"));
    try testing.expect(string.equals_latin1(rt, ligature, "FF"));
    const accented = try node_primordials.__capitalised(
        rt,
        string.string_from_wtf8(rt, "éclair"),
    );
    try testing.expect(string.equals(rt, accented, string.string_from_wtf8(rt, "Éclair")));
    const lone = string.string_from_utf16(rt, &.{ 0xD800, 'a' });
    const lone_capitalised = try node_primordials.__capitalised(rt, lone);
    try testing.expect(string.equals(rt, lone, lone_capitalised));
    try expect_thrown_name(
        rt,
        node_primordials.__capitalised(rt, string.string_from_latin1(rt, "")),
        "TypeError",
    );
    const upper = node_primordials.__upper_cased_unit(rt, 'ß');
    try testing.expect(string.equals_latin1(rt, upper, "SS"));

    try testing.expect(node_primordials.__is_skipped_key(rt, define.key_of(rt, "constructor")));
    try testing.expect(node_primordials.__is_skipped_key(rt, define.key_of(rt, "arguments")));
    try testing.expect(!node_primordials.__is_skipped_key(rt, define.key_of(rt, "push")));
    try testing.expect(!node_primordials.__is_skipped_key(rt, object.index_key(3)));
    const plain = symbol.create_symbol(rt, test_runtime.text(rt, "plain"));
    try testing.expect(node_primordials.__is_skipped_key(rt, plain));
    try testing.expect(!node_primordials.__is_skipped_key(rt, foo));
    const no_description = symbol.create_symbol(rt, undefined_value);
    try testing.expect(node_primordials.__is_skipped_key(rt, no_description));
    const symbol_x = test_runtime.text(rt, "Symbol.x");
    try testing.expect(node_primordials.__starts_with(rt, symbol_x, "Symbol."));
    const sym = test_runtime.text(rt, "Sym");
    try testing.expect(!node_primordials.__starts_with(rt, sym, "Symbol."));
    const symbolx = test_runtime.text(rt, "Symbolx");
    try testing.expect(!node_primordials.__starts_with(rt, symbolx, "Symbol."));
}

test "assigning, joining names and binding helpers" {
    //
    // Assigning a name already present replaces its value and keeps its place, joined names
    // join prefix, middle and key name, and the uncurry and apply helpers make bound call
    // and bound apply functions.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = object.create_object(rt, value_module.null_value);
    try node_primordials.__assign_named(rt, primordials, "First", test_runtime.number(1));
    try node_primordials.__assign_named(rt, primordials, "Second", test_runtime.number(2));
    try node_primordials.__assign(
        rt,
        primordials,
        string.string_from_latin1(rt, "First"),
        test_runtime.number(3),
    );
    try testing.expectEqual(test_runtime.number(3), try property(rt, primordials, "First"));
    try testing.expectEqual(@as(?usize, 0), try key_position(rt, primordials, "First"));
    try testing.expectEqual(@as(?usize, 1), try key_position(rt, primordials, "Second"));

    const joined = try node_primordials.__joined_name(
        rt,
        string.string_from_latin1(rt, "MapPrototype"),
        "Get",
        string.string_from_latin1(rt, "Size"),
    );
    try testing.expect(string.equals_latin1(rt, joined, "MapPrototypeGetSize"));
    const joined_plain = try node_primordials.__joined_name(
        rt,
        string.string_from_latin1(rt, "MapPrototype"),
        "",
        string.string_from_latin1(rt, "Get"),
    );
    try testing.expect(string.equals_latin1(rt, joined_plain, "MapPrototypeGet"));

    const context: node_primordials.CopyContext = .{
        .primordials = primordials,
        .uncurry_this = try node_primordials.__make_uncurry_this(rt),
        .apply_bind = try node_primordials.__make_apply_bind(rt),
    };
    const target = make_recorder(rt, "target", test_runtime.number(1));
    const uncurried = try node_primordials.__uncurried(rt, &context, target.function_value);
    try expect_name_length(rt, uncurried, "bound call", 1);
    const receiver = object.create_plain_object(rt);
    _ = try function.call(rt, uncurried, undefined_value, &.{receiver});
    try testing.expectEqual(receiver, try element(rt, target.thises, 0));
    const apply_bound = try node_primordials.__apply_bound(rt, &context, target.function_value);
    try expect_name_length(rt, apply_bound, "bound apply", 2);
    const arguments = array.create_array_from(rt, &.{test_runtime.number(6)});
    _ = try function.call(rt, apply_bound, undefined_value, &.{ receiver, arguments });
    try testing.expectEqual(receiver, try element(rt, target.thises, 1));
    try testing.expectEqual(test_runtime.number(6), try element(rt, target.arguments, 1));
}

test "reading globals, constructors and symbol properties" {
    //
    // An identifier read throws for a missing global, a globalThis read gives undefined, the
    // TypedArray read is Uint8Array's prototype, constructor entries read each way, and a
    // symbol property read reaches Function.prototype[Symbol.hasInstance].
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(
        try global_value(rt, "Array"),
        try node_primordials.__read_global(rt, "Array"),
    );
    try expect_thrown_name(
        rt,
        node_primordials.__read_global(rt, "noSuchGlobalForPrimordials"),
        "ReferenceError",
    );
    try testing.expectEqual(
        undefined_value,
        try node_primordials.__read_global_property(rt, "noSuchGlobalForPrimordials"),
    );
    const typed_array = try node_primordials.__read_typed_array(rt);
    const uint8_array = try global_value(rt, "Uint8Array");
    try testing.expectEqual(try object.get_prototype_of(rt, uint8_array), typed_array);

    const identifier_entry: node_primordials.ConstructorEntry = .{
        .name = "Array",
        .read = .identifier,
    };
    try testing.expectEqual(
        try global_value(rt, "Array"),
        try node_primordials.__read_constructor(rt, identifier_entry, typed_array),
    );
    const missing_entry: node_primordials.ConstructorEntry = .{
        .name = "noSuchGlobalForPrimordials",
        .read = .global_property,
    };
    try testing.expectEqual(
        undefined_value,
        try node_primordials.__read_constructor(rt, missing_entry, typed_array),
    );
    const typed_entry: node_primordials.ConstructorEntry = .{
        .name = "TypedArray",
        .read = .typed_array,
    };
    try testing.expectEqual(
        typed_array,
        try node_primordials.__read_constructor(rt, typed_entry, typed_array),
    );

    const bind = try node_primordials.__read_function_prototype_property(rt, "bind");
    const function_constructor = try global_value(rt, "Function");
    const function_prototype = try property(rt, function_constructor, "prototype");
    try testing.expectEqual(try property(rt, function_prototype, "bind"), bind);
    const has_instance = try node_primordials.__read_symbol_property(rt, "Function", .has_instance);
    const has_instance_key = runtime_state.well_known_symbol(rt, .has_instance);
    const expected = try object.get_property(rt, function_prototype, has_instance_key);
    try testing.expectEqual(expected, has_instance);
    const array_iterator = try node_primordials.__read_symbol_property(rt, "Array", .iterator);
    const array_prototype = try property(rt, try global_value(rt, "Array"), "prototype");
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    try testing.expectEqual(
        try object.get_property(rt, array_prototype, iterator_key),
        array_iterator,
    );
}

test "binding Promise statics skips accessors and non-functions" {
    //
    // Only Promise's own function properties are bound to Promise under capitalised names;
    // a data value, an accessor and a symbol-keyed function keep what was copied, and an
    // empty-named function throws when its name is capitalised.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = object.create_object(rt, value_module.null_value);
    try node_primordials.__assign_named(rt, primordials, "PromiseCount", test_runtime.number(99));
    try node_primordials.__assign_named(rt, primordials, "PromiseThing", test_runtime.number(98));
    const resolve = make_recorder(rt, "resolve", test_runtime.number(1));
    const fake_promise = object.create_plain_object(rt);
    define.define_value(rt, fake_promise, "resolve", resolve.function_value, 7);
    define.define_value(rt, fake_promise, "count", test_runtime.number(3), 7);
    const getter = make_recorder(rt, "get thing", test_runtime.number(2));
    object.define_accessor_with_attributes(
        rt,
        fake_promise,
        define.key_of(rt, "thing"),
        getter.function_value,
        undefined_value,
        7,
    );
    const symbol_key = symbol.create_symbol(rt, test_runtime.text(rt, "Symbol.hidden"));
    const hidden = make_recorder(rt, "hidden", undefined_value);
    try object.set_property(rt, fake_promise, symbol_key, hidden.function_value);
    const global = runtime_state.intrinsic(rt, .global_object);
    try object.set_property(rt, global, define.key_of(rt, "Promise"), fake_promise);

    try node_primordials.__bind_promise_statics(rt, primordials);
    const bound = try property(rt, primordials, "PromiseResolve");
    try expect_name_length(rt, bound, "bound resolve", 1);
    _ = try function.call(rt, bound, undefined_value, &.{test_runtime.number(4)});
    try testing.expectEqual(fake_promise, try element(rt, resolve.thises, 0));
    try testing.expectEqual(test_runtime.number(4), try element(rt, resolve.arguments, 0));
    try testing.expectEqual(
        test_runtime.number(99),
        try property(rt, primordials, "PromiseCount"),
    );
    try testing.expectEqual(
        test_runtime.number(98),
        try property(rt, primordials, "PromiseThing"),
    );

    const empty_key = object.key_from_string(rt, string.string_from_latin1(rt, ""));
    try object.set_property(rt, fake_promise, empty_key, resolve.function_value);
    try expect_thrown_name(
        rt,
        node_primordials.__bind_promise_statics(rt, primordials),
        "TypeError",
    );
}

test "making Safe functions and iterating values" {
    //
    // An arrow is anonymous and not a constructor, a named function is constructible with a
    // prototype, the construct helpers prefer a returned object, and iterating a value calls
    // its Symbol.iterator with the value as `this`.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const arrow = node_primordials.__make_arrow(rt, node_primordials.__harden_regexp, 1);
    try expect_name_length(rt, arrow, "", 1);
    try testing.expect(!object.is_constructor(arrow));
    const named = node_primordials.__make_named_function(
        rt,
        node_primordials.__safe_array_iterator,
        "SafeArrayIterator",
        1,
    );
    try expect_name_length(rt, named, "SafeArrayIterator", 1);
    try testing.expect(object.is_constructor(named));
    const prototype = try property(rt, named, "prototype");
    try testing.expectEqual(named, try property(rt, prototype, "constructor"));

    const plain_call: define.NativeCall = .{
        .callee = named,
        .this = undefined_value,
        .arguments = &.{},
        .new_target = undefined_value,
    };
    try testing.expectEqual(
        undefined_value,
        try node_primordials.__begin_construct(rt, &plain_call),
    );
    try testing.expectEqual(
        test_runtime.number(4),
        node_primordials.__finish_construct(undefined_value, test_runtime.number(4)),
    );
    const made = object.create_plain_object(rt);
    try testing.expectEqual(
        made,
        node_primordials.__finish_construct(made, test_runtime.number(4)),
    );
    const other = object.create_plain_object(rt);
    try testing.expectEqual(other, node_primordials.__finish_construct(made, other));

    const custom = object.create_plain_object(rt);
    const iterator_sentinel = object.create_plain_object(rt);
    const iterator_method = make_recorder(rt, "[Symbol.iterator]", iterator_sentinel);
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    try object.set_property(rt, custom, iterator_key, iterator_method.function_value);
    try testing.expectEqual(iterator_sentinel, try node_primordials.__iterator_of(rt, custom));
    try testing.expectEqual(custom, try element(rt, iterator_method.thises, 0));
    try expect_thrown_name(
        rt,
        node_primordials.__iterator_of(rt, value_module.null_value),
        "TypeError",
    );
    const text_iterator = try node_primordials.__iterator_of(rt, test_runtime.text(rt, "ab"));
    try testing.expect(value_module.is_object(text_iterator));

    const return_undefined = node_primordials.__make_arrow(
        rt,
        node_primordials.__return_undefined,
        0,
    );
    try testing.expectEqual(
        undefined_value,
        try function.call(rt, return_undefined, undefined_value, &.{}),
    );
    const all_result = try node_primordials.__call_promise_all(
        rt,
        array.create_array(rt, 0),
    );
    const resolution = try record_resolution(rt, all_result);
    const values = try element(rt, resolution.arguments, 0);
    try testing.expectEqual(@as(u64, 0), array.length_of(values));
}

test "copying accessor and data properties directly" {
    //
    // An accessor with only a setter copies only its Set function, a data function copied
    // without uncurry is itself, and a data value copied with uncurry is itself with no
    // Apply variant.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const primordials = object.create_object(rt, value_module.null_value);
    const context: node_primordials.CopyContext = .{
        .primordials = primordials,
        .uncurry_this = try node_primordials.__make_uncurry_this(rt),
        .apply_bind = try node_primordials.__make_apply_bind(rt),
    };
    const prefix = string.string_from_latin1(rt, "FakePrototype");
    const setter = make_recorder(rt, "set only", undefined_value);
    const descriptor: object.PropertyDescriptor = .{
        .getter = undefined_value,
        .setter = setter.function_value,
        .fields = object.descriptor_field.has_get | object.descriptor_field.has_set,
    };
    try node_primordials.__copy_accessor(
        rt,
        &context,
        prefix,
        string.string_from_latin1(rt, "Only"),
        &descriptor,
        true,
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeGetOnly"),
    );
    const set_only = try property(rt, primordials, "FakePrototypeSetOnly");
    try expect_name_length(rt, set_only, "bound call", 1);

    const method = make_recorder(rt, "method", undefined_value);
    try node_primordials.__copy_data(
        rt,
        &context,
        prefix,
        string.string_from_latin1(rt, "Method"),
        method.function_value,
        false,
    );
    try testing.expectEqual(
        method.function_value,
        try property(rt, primordials, "FakePrototypeMethod"),
    );
    try node_primordials.__copy_data(
        rt,
        &context,
        prefix,
        string.string_from_latin1(rt, "Answer"),
        test_runtime.number(42),
        true,
    );
    try testing.expectEqual(
        test_runtime.number(42),
        try property(rt, primordials, "FakePrototypeAnswer"),
    );
    try testing.expectEqual(
        @as(?usize, null),
        try key_position(rt, primordials, "FakePrototypeAnswerApply"),
    );
}

//
// Tests import-attributes.zig: reading the second argument of import() as V8 reads it, node's
// validateAttributes and the loader cache that decides when it runs.
//

const std = @import("std");
const array = @import("array.zig");
const define = @import("builtins/define.zig");
const import_attributes = @import("import-attributes.zig");
const module_records = @import("module-records.zig");
const native_modules_test = @import("builtins/node-modules.test.zig");
const object = @import("object.zig");
const program_info = @import("program-info.zig");
const promise = @import("promise.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// A ProgramInfo followed by four module records, as the linker lays them out.
//
const FourModules = extern struct {
    program: ProgramInfo,
    modules: [4]ModuleInfo,
};

//
// Returns a module record for `path` with `flags` that imports the modules `requested`, which
// must outlive the test.
//
fn module_info(path: []const u8, flags: u64, requested: []const u64) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = flags,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = @intFromPtr(requested.ptr),
        .requested_module_count = requested.len,
        .environment_cell_address = 0,
        .exports_address = 0,
        .export_count = 0,
    };
}

//
// Returns a program header for `count` modules with no globals.
//
fn program_header(count: u64) ProgramInfo {
    return .{
        .module_count = count,
        .globals_address = 0,
        .globals_count = 0,
        .relocations_address = 0,
        .relocation_count = 0,
        .linked_image_base = 0,
    };
}

//
// Returns an object with the data property `name` holding `value`.
//
fn object_with(rt: *Runtime, name: []const u8, value: Value) Value {
    const made = object.create_plain_object(rt);
    define.define_value(rt, made, name, value, attribute.default_data);
    return made;
}

//
// Returns the options object `{ with: attributes }`.
//
fn options_with(rt: *Runtime, attributes: Value) Value {
    return object_with(rt, "with", attributes);
}

//
// Returns the message of the error `outcome` threw, failing the test when it returned.
//
fn thrown_message(rt: *Runtime, outcome: test_runtime.Outcome) test_runtime.Outcome {
    switch (outcome) {
        .value => return .{ .value = undefined_value },
        .thrown => |thrown| return test_runtime.outcome_of(rt, object.get_property(rt, thrown, define.key_of(rt, "message"))),
    }
}

//
// Returns property `name` of the error `outcome` threw.
//
fn thrown_property(rt: *Runtime, outcome: test_runtime.Outcome, name: []const u8) !test_runtime.Outcome {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| return test_runtime.outcome_of(rt, object.get_property(rt, thrown, define.key_of(rt, name))),
    }
}

//
// Checks the second argument of import() is read as V8 reads it: undefined and a missing `with`
// give no attributes, a value that is not an object and a `with` that is not one throw V8's
// TypeErrors, a value that is not a string throws, and the own enumerable string keys are kept
// in order with their values, leaving out symbols and properties that are not enumerable.
//
test "read_import_attributes reads options.with as V8 does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    const none = try import_attributes.read_import_attributes(rt, undefined_value);
    try testing.expectEqual(@as(u64, 0), array.length_of(none));
    const no_with = try import_attributes.read_import_attributes(rt, object.create_plain_object(rt));
    try testing.expectEqual(@as(u64, 0), array.length_of(no_with));
    const with_undefined = try import_attributes.read_import_attributes(rt, options_with(rt, undefined_value));
    try testing.expectEqual(@as(u64, 0), array.length_of(with_undefined));

    const number = test_runtime.outcome_of(rt, import_attributes.read_import_attributes(rt, test_runtime.number(1)));
    try test_runtime.expect_thrown(rt, number, "TypeError");
    try test_runtime.expect_text(rt, thrown_message(rt, number), import_attributes.non_object_argument_message);
    const null_options = test_runtime.outcome_of(rt, import_attributes.read_import_attributes(rt, value_module.null_value));
    try test_runtime.expect_text(rt, thrown_message(rt, null_options), import_attributes.non_object_argument_message);
    const string_with = test_runtime.outcome_of(rt, import_attributes.read_import_attributes(rt, options_with(rt, test_runtime.text(rt, "json"))));
    try test_runtime.expect_thrown(rt, string_with, "TypeError");
    try test_runtime.expect_text(rt, thrown_message(rt, string_with), import_attributes.non_object_attributes_message);
    const number_value = object_with(rt, "type", test_runtime.number(1));
    const non_string = test_runtime.outcome_of(rt, import_attributes.read_import_attributes(rt, options_with(rt, number_value)));
    try test_runtime.expect_thrown(rt, non_string, "TypeError");
    try test_runtime.expect_text(rt, thrown_message(rt, non_string), import_attributes.non_string_value_message);

    const attributes_object = object_with(rt, "type", test_runtime.text(rt, "json"));
    define.define_value(rt, attributes_object, "hidden", test_runtime.number(1), attribute.writable | attribute.configurable);
    define.define_value(rt, attributes_object, "other", test_runtime.text(rt, "x"), attribute.default_data);
    const symbol_key = runtime_state.well_known_symbol(rt, .iterator);
    object.add_property(rt, attributes_object, symbol_key, test_runtime.number(2), undefined_value, attribute.default_data);
    const read = try import_attributes.read_import_attributes(rt, options_with(rt, attributes_object));
    const items = array.dense_elements_of(read);
    try testing.expectEqual(@as(usize, 4), items.len);
    try testing.expect(string.equals_latin1(rt, items[0], "type"));
    try testing.expect(string.equals_latin1(rt, items[1], "json"));
    try testing.expect(string.equals_latin1(rt, items[2], "other"));
    try testing.expect(string.equals_latin1(rt, items[3], "x"));
    try testing.expect(string.equals_latin1(rt, import_attributes.attribute_value(rt, read, "type"), "json"));
    try testing.expectEqual(value_module.empty_value, import_attributes.attribute_value(rt, read, "mode"));
}

//
// Checks each module's format gives node's valid type, from its extension or its node: scheme,
// and that errors name a file by its URL and a built-in module by its name.
//
test "valid_type_of and url_of follow node's formats and URLs" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program: FourModules = .{
        .program = program_header(4),
        .modules = .{
            module_info("/work/a b.js", 0, &.{}),
            module_info("/work/data.json", 0, &.{}),
            module_info("/work/types.mts", 0, &.{}),
            module_info("node:fs", 0, &.{}),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    try testing.expectEqual(import_attributes.ValidType.implicit, import_attributes.valid_type_of(rt, 0));
    try testing.expectEqual(import_attributes.ValidType.json, import_attributes.valid_type_of(rt, 1));
    try testing.expectEqual(import_attributes.ValidType.none, import_attributes.valid_type_of(rt, 2));
    try testing.expectEqual(import_attributes.ValidType.implicit, import_attributes.valid_type_of(rt, 3));
    try testing.expect(string.equals_latin1(rt, import_attributes.url_of(rt, 0), "file:///work/a%20b.js"));
    try testing.expect(string.equals_latin1(rt, import_attributes.url_of(rt, 3), "node:fs"));
}

//
// Checks jobs are made as node's syncLink makes them: an ES module entry and what it imports,
// none for a CommonJS entry, a source phase job alone and linked later, none for a module that
// cannot load nor on the way to it while those before it keep theirs, and a job under a
// module's own type only.
//
test "mark_job makes the jobs node's loader cache holds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const entry_requests = [_]u64{ 1, 2 };
    const cycle_requests = [_]u64{0};
    const broken_requests = [_]u64{ 1, 3 };
    var program: FourModules = .{
        .program = program_header(4),
        .modules = .{
            module_info("/work/main.js", 0, &entry_requests),
            module_info("/work/data.json", 0, &cycle_requests),
            module_info("/work/lone.js", 0, &.{}),
            module_info("/work/broken.js", program_info.module_flag_failed_syntax, &.{}),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    program.modules[0].flags = program_info.module_flag_commonjs;
    import_attributes.mark_entry(rt, 0);
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 0).job);
    try import_attributes.mark_required(rt, 0);
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 0).job);
    try import_attributes.mark_required(rt, 1);
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 1).job);

    try testing.expect(import_attributes.mark_job(rt, 2, .source));
    try testing.expectEqual(import_attributes.Job.source, module_records.record_of(rt, 2).job);
    try testing.expect(import_attributes.mark_job(rt, 2, .source));

    program.modules[0].flags = 0;
    import_attributes.mark_entry(rt, 0);
    for (0..3) |index| {
        try testing.expectEqual(import_attributes.Job.loaded, module_records.record_of(rt, index).job);
    }
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 3).job);
    try testing.expect(!import_attributes.mark_job(rt, 3, .evaluation));

    const json_type = object_with(rt, "type", test_runtime.text(rt, "json"));
    const json_attributes = try import_attributes.read_import_attributes(rt, options_with(rt, json_type));
    const no_attributes = array.create_array(rt, 0);
    try testing.expect(import_attributes.has_job(rt, 1, json_attributes));
    try testing.expect(!import_attributes.has_job(rt, 1, no_attributes));
    try testing.expect(import_attributes.has_job(rt, 2, no_attributes));
    try testing.expect(!import_attributes.has_job(rt, 2, json_attributes));
    try testing.expect(!import_attributes.has_job(rt, 3, no_attributes));

    // A module that imports one that cannot load gets no job, and neither does the module on the
    // way to it, while the module that loaded before it keeps its job.
    module_records.record_of(rt, 0).job = .none;
    module_records.record_of(rt, 1).job = .none;
    program.modules[2] = module_info("/work/lone.js", 0, &broken_requests);
    module_records.record_of(rt, 2).job = .source;
    try testing.expect(!import_attributes.mark_job(rt, 0, .evaluation));
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 0).job);
    try testing.expectEqual(import_attributes.Job.loaded, module_records.record_of(rt, 1).job);
    // The source phase job stays in the cache, linked, though its linking failed.
    try testing.expectEqual(import_attributes.Job.loaded, module_records.record_of(rt, 2).job);

    // A module that failed to load keeps the jobs of the modules it lists, which had loaded.
    const loaded_requests = [_]u64{1};
    module_records.record_of(rt, 1).job = .none;
    program.modules[3] = module_info("/work/broken.js", program_info.module_flag_failed_attributes, &loaded_requests);
    try testing.expect(!import_attributes.mark_job(rt, 3, .evaluation));
    try testing.expectEqual(import_attributes.Job.none, module_records.record_of(rt, 3).job);
    try testing.expectEqual(import_attributes.Job.loaded, module_records.record_of(rt, 1).job);

    // A required ES module makes its jobs.
    module_records.record_of(rt, 1).job = .none;
    program.modules[1] = module_info("/work/other.mjs", 0, &.{});
    try import_attributes.mark_required(rt, 1);
    try testing.expectEqual(import_attributes.Job.loaded, module_records.record_of(rt, 1).job);
}

//
// Checks node's validateAttributes and the cache in front of it against node:internal/errors'
// own classes: an attribute other than type, a JSON module without type, an unsupported type, a
// type the module's format does not take, a TypeScript module, and a module whose job is in the
// cache, which load_module does not check again. The messages are node's.
//
test "validate_attributes throws node's import attribute errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: native_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    var errors_index: u64 = 0;
    while (!std.mem.eql(u8, program_info.path_of(module_records.info_of(rt, errors_index)), "node:internal/errors")) {
        errors_index += 1;
    }
    // The test evaluated the module directly, as a program's own code would through its record.
    module_records.record_of(rt, errors_index).status = .evaluated;
    const json_index: u64 = if (errors_index == 0) 1 else 0;
    const json_path = "/work/data.json";
    modules.program.modules[json_index].path_address = @intFromPtr(json_path.ptr);
    modules.program.modules[json_index].path_length = json_path.len;
    const script_index: u64 = if (errors_index == 2) 3 else 2;
    const script_path = "/work/main.js";
    modules.program.modules[script_index].path_address = @intFromPtr(script_path.ptr);
    modules.program.modules[script_index].path_length = script_path.len;
    modules.program.modules[script_index].requested_module_count = 0;
    const typed_index: u64 = if (errors_index == 4) 5 else 4;
    const typed_path = "/work/types.ts";
    modules.program.modules[typed_index].path_address = @intFromPtr(typed_path.ptr);
    modules.program.modules[typed_index].path_length = typed_path.len;

    const none = array.create_array(rt, 0);
    const missing = test_runtime.outcome_of(rt, blk: {
        import_attributes.validate_attributes(rt, json_index, none) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_thrown(rt, missing, "TypeError");
    try test_runtime.expect_text(rt, thrown_message(rt, missing), "Module \"file:///work/data.json\" needs an import attribute of \"type: json\"");
    try test_runtime.expect_text(rt, try thrown_property(rt, missing, "code"), "ERR_IMPORT_ATTRIBUTE_MISSING");

    const extra_object = object_with(rt, "mode", test_runtime.text(rt, "fast"));
    const extra = try import_attributes.read_import_attributes(rt, options_with(rt, extra_object));
    const unsupported = test_runtime.outcome_of(rt, blk: {
        import_attributes.validate_attributes(rt, script_index, extra) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_text(rt, thrown_message(rt, unsupported), "Import attribute \"mode\" with value \"fast\" is not supported in file:///work/main.js");
    try test_runtime.expect_text(rt, try thrown_property(rt, unsupported, "code"), "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED");

    const css_object = object_with(rt, "type", test_runtime.text(rt, "css"));
    const css = try import_attributes.read_import_attributes(rt, options_with(rt, css_object));
    const unsupported_type = test_runtime.outcome_of(rt, blk: {
        import_attributes.validate_attributes(rt, json_index, css) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_text(rt, thrown_message(rt, unsupported_type), "Import attribute \"type\" with value \"css\" is not supported in file:///work/data.json");

    const json_object = object_with(rt, "type", test_runtime.text(rt, "json"));
    const json = try import_attributes.read_import_attributes(rt, options_with(rt, json_object));
    try import_attributes.validate_attributes(rt, json_index, json);
    const incompatible = test_runtime.outcome_of(rt, blk: {
        import_attributes.validate_attributes(rt, script_index, json) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_text(rt, thrown_message(rt, incompatible), "Module \"file:///work/main.js\" is not of type \"json\"");
    try test_runtime.expect_text(rt, try thrown_property(rt, incompatible, "code"), "ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE");
    const builtin_incompatible = test_runtime.outcome_of(rt, blk: {
        import_attributes.validate_attributes(rt, errors_index, json) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_text(rt, thrown_message(rt, builtin_incompatible), "Module \"node:internal/errors\" is not of type \"json\"");
    try import_attributes.validate_attributes(rt, typed_index, css);
    try import_attributes.validate_attributes(rt, script_index, none);

    // An import of a module whose job is in the cache under its type is not checked again, so an
    // attribute other than type passes; the type json makes another job, which is checked.
    const json_with_extra = object_with(rt, "type", test_runtime.text(rt, "json"));
    define.define_value(rt, json_with_extra, "mode", test_runtime.text(rt, "fast"), attribute.default_data);
    const json_extra = try import_attributes.read_import_attributes(rt, options_with(rt, json_with_extra));
    module_records.record_of(rt, script_index).job = .loaded;
    try import_attributes.load_module(rt, script_index, extra, .evaluation);
    const checked = test_runtime.outcome_of(rt, blk: {
        import_attributes.load_module(rt, script_index, json_extra, .evaluation) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_thrown(rt, checked, "TypeError");
    try import_attributes.load_module(rt, json_index, json, .source);
    try testing.expectEqual(import_attributes.Job.source, module_records.record_of(rt, json_index).job);
    try import_attributes.load_module(rt, json_index, json, .evaluation);

    // import() rejects with what reading the options throws, before the specifier is looked up.
    const rejected = try module_records.dynamic_import(rt, module_records.missing_module, test_runtime.text(rt, "./x.js"), test_runtime.number(1));
    const state = promise.promise_of(rejected);
    try testing.expectEqual(@import("object-layout.zig").promise_state.rejected, state.state);
    state.is_handled = 1;
    promise.untrack_rejection(rt, rejected);
    try test_runtime.expect_text(rt, thrown_message(rt, .{ .thrown = state.result }), import_attributes.non_object_argument_message);
    const source_rejected = try module_records.dynamic_import_source(rt, json_index + 0, test_runtime.text(rt, "./data.json"));
    promise.promise_of(source_rejected).is_handled = 1;
    try testing.expect(promise.run_jobs(rt) == null);

    // A module that failed for a static import's attributes throws what validateAttributes does.
    const failed = test_runtime.outcome_of(rt, blk: {
        import_attributes.throw_failed_attributes(rt, "\x0f\x00\x00\x00/work/data.json\x04\x00\x00\x00type\x03\x00\x00\x00css") catch break :blk error.Thrown;
        unreachable;
    });
    try test_runtime.expect_text(rt, thrown_message(rt, failed), "Import attribute \"type\" with value \"css\" is not supported in file:///work/data.json");

    // instance_of finds a TypeScript file's module for a type, and throws for a type the program
    // was not compiled with, after node's own checks of the attributes.
    const css_type = "css";
    const css_index: u64 = if (errors_index == 6) 7 else 6;
    const css_module = &modules.program.modules[css_index];
    css_module.path_address = @intFromPtr(typed_path.ptr);
    css_module.path_length = typed_path.len;
    css_module.import_type_address = @intFromPtr(css_type.ptr);
    css_module.import_type_length = css_type.len;
    css_module.flags = 0;
    modules.program.modules[typed_index].flags = 0;
    try testing.expectEqual(css_index, try import_attributes.instance_of(rt, typed_index, css));
    try testing.expectEqual(typed_index, try import_attributes.instance_of(rt, css_index, none));
    try testing.expectEqual(json_index, try import_attributes.instance_of(rt, json_index, css));
    const not_compiled = test_runtime.outcome_of(rt, blk: {
        _ = import_attributes.instance_of(rt, typed_index, json) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_thrown(rt, not_compiled, "EvalError");
    const checked_first = test_runtime.outcome_of(rt, blk: {
        _ = import_attributes.instance_of(rt, typed_index, json_extra) catch break :blk error.Thrown;
        break :blk undefined_value;
    });
    try test_runtime.expect_thrown(rt, checked_first, "TypeError");
    modules.program.modules[typed_index].flags = program_info.module_flag_commonjs;
    try testing.expectEqual(typed_index, try import_attributes.instance_of(rt, typed_index, json));
}

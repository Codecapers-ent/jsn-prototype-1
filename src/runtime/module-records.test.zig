//
// Tests module-records.zig.
//

const std = @import("std");
const inspect = @import("inspect.zig");
const module_records = @import("module-records.zig");
const program_info = @import("program-info.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");
const object = @import("object.zig");
const define = @import("builtins/define.zig");

const testing = std.testing;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;

//
// A ProgramInfo followed by its module records, as the linker lays them out.
//
const ThreeModules = extern struct {
    program: ProgramInfo,
    modules: [3]ModuleInfo,
};

//
// Returns a module record with the path `path` and nothing else, for the warning's file URL.
//
fn module_with_path(path: []const u8) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = program_info.module_flag_async,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = 0,
        .requested_module_count = 0,
        .environment_cell_address = 0,
        .exports_address = 0,
        .export_count = 0,
    };
}

test "append_unsettled_top_level_awaits warns about each waiting module in evaluation order" {
    //
    // Three modules, made by hand: the first is still waiting at an await but started second, the
    // second finished, and the third waits for a dependency without having awaited. Only the
    // first is reported, with node's text, and a second waiting module that started first comes
    // before it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program: ThreeModules = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_with_path("/work/waits.js"),
            module_with_path("/work/a b.js"),
            module_with_path("/work/main.js"),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const waiting = module_records.record_of(rt, 0);
    waiting.status = .evaluating_async;
    waiting.async_evaluation_order = 2;
    waiting.await_location = test_runtime.text(rt, ":3\nawait x\n^");
    const finished = module_records.record_of(rt, 1);
    finished.status = .evaluated;
    finished.await_location = test_runtime.text(rt, ":1\nawait y\n^");
    module_records.record_of(rt, 2).status = .evaluating_async;

    // The warning reads the platform's system only to choose its line ends.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    module_records.append_unsettled_top_level_awaits(rt, &text);
    try testing.expectEqualStrings(
        "Warning: Detected unsettled top-level await at file:///work/waits.js:3\nawait x\n^\n\n\n\n",
        text.items,
    );
    // On Windows each line ends with a carriage return and a line feed, as node's does there.
    rt.platform.os = .windows;
    text.clearRetainingCapacity();
    inspect.append_bytes(rt, &text, "kept\n");
    module_records.append_unsettled_top_level_awaits(rt, &text);
    try testing.expectEqualStrings(
        "kept\nWarning: Detected unsettled top-level await at file:///work/waits.js:3\r\nawait x\r\n^\r\n\r\n\r\n\r\n",
        text.items,
    );
    rt.platform.os = .linux;

    finished.status = .evaluating_async;
    finished.async_evaluation_order = 1;
    text.clearRetainingCapacity();
    module_records.append_unsettled_top_level_awaits(rt, &text);
    try testing.expectEqualStrings(
        "Warning: Detected unsettled top-level await at file:///work/a%20b.js:1\nawait y\n^\n\n\n\n" ++
            "Warning: Detected unsettled top-level await at file:///work/waits.js:3\nawait x\n^\n\n\n\n",
        text.items,
    );
}

test "module_await keeps the await's location before it awaits" {
    //
    // Outside a coroutine the await itself throws, which is enough to see that the location was
    // kept first, as the module's body would keep it before suspending.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program: ThreeModules = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_with_path("/a.js"),
            module_with_path("/b.js"),
            module_with_path("/c.js"),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const location = test_runtime.text(rt, ":1\nawait 1\n^");
    try testing.expectError(
        error.Thrown,
        module_records.module_await(rt, 1, test_runtime.number(1), location),
    );
    _ = promise.take_exception(rt);
    try testing.expectEqual(location, module_records.record_of(rt, 1).await_location);
    try testing.expectEqual(value_module.undefined_value, module_records.record_of(rt, 0).await_location);
}

//
// Checks module_index_number gives a linked module index as a number, and -1 for a specifier
// that names no compiled-in module.
//
test "module_index_number gives the index or -1" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    try testing.expectEqual(test_runtime.number(3), module_records.module_index_number(host.rt, 3));
    try testing.expectEqual(test_runtime.number(-1), module_records.module_index_number(host.rt, module_records.missing_module));
}

//
// Checks import.meta has dirname and filename for a module at a POSIX path, the same with `\`
// for a module at a Windows path as node gives them there, the drive's root as the dirname of a
// module at the root, and neither for a module with no file, such as a built-in one.
//
test "import_meta_of gives dirname and filename for POSIX and Windows paths" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const FourModules = extern struct {
        program: ProgramInfo,
        modules: [4]ModuleInfo,
    };
    var program: FourModules = .{
        .program = .{
            .module_count = 4,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_with_path("/work/main.js"),
            module_with_path("C:/app/main.js"),
            module_with_path("D:/root.js"),
            module_with_path("node:path"),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const cases = [_]struct { u64, []const u8, []const u8 }{
        .{ 0, "/work", "/work/main.js" },
        .{ 1, "C:\\app", "C:\\app\\main.js" },
        .{ 2, "D:\\", "D:\\root.js" },
    };
    for (cases) |case| {
        const meta = module_records.import_meta_of(rt, case[0]);
        const dirname = test_runtime.outcome_of(rt, object.get_property(rt, meta, define.key_of(rt, "dirname")));
        try test_runtime.expect_text(rt, dirname, case[1]);
        const filename = test_runtime.outcome_of(rt, object.get_property(rt, meta, define.key_of(rt, "filename")));
        try test_runtime.expect_text(rt, filename, case[2]);
    }
    const builtin = module_records.import_meta_of(rt, 3);
    const missing = test_runtime.outcome_of(rt, object.get_property(rt, builtin, define.key_of(rt, "filename")));
    try test_runtime.expect_value(missing, value_module.undefined_value);
    try testing.expect(module_records.is_drive_path("c:/"));
    try testing.expect(!module_records.is_drive_path("c:"));
    try testing.expect(!module_records.is_drive_path("1:/a"));
}

test "evaluate_global_modules evaluates only the modules that define globals and throws their error" {
    //
    // Three modules, made by hand and already evaluated, so no body runs: the entry module, a
    // module that defines globals and finished, and one whose evaluation threw. The entry module
    // is left alone, the finished one settles, and the one that threw throws its error again.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program: ThreeModules = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_with_path("/work/main.js"),
            module_with_path("node:internal/globals/abort"),
            module_with_path("node:internal/globals/encoding"),
        },
    };
    program.modules[0].flags = 0;
    program.modules[1].flags = program_info.module_flag_globals;
    program.modules[2].flags = 0;
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const finished = module_records.record_of(rt, 1);
    finished.status = .evaluated;
    finished.cycle_root = 1;
    try module_records.evaluate_global_modules(rt);
    try testing.expect(finished.top_level_promise != value_module.undefined_value);
    try testing.expectEqual(value_module.undefined_value, module_records.record_of(rt, 0).top_level_promise);

    program.modules[2].flags = program_info.module_flag_globals;
    const failed = module_records.record_of(rt, 2);
    failed.status = .evaluated;
    failed.cycle_root = 2;
    failed.evaluation_error = test_runtime.text(rt, "broken");
    try testing.expectError(error.Thrown, module_records.evaluate_global_modules(rt));
    const thrown = promise.take_exception(rt);
    try testing.expect(value_module.is_string(thrown));
    try testing.expectEqual(value_module.undefined_value, module_records.record_of(rt, 0).top_level_promise);
}

//
// Returns a record of a module that cannot run, at `path`, with `flags` saying why and the
// message `message`.
//
fn failed_module(path: []const u8, flags: u64, message: []const u8) ModuleInfo {
    var module = module_with_path(path);
    module.flags = flags;
    module.failure_message_address = @intFromPtr(message.ptr);
    module.failure_message_length = message.len;
    return module;
}

//
// Returns the `message` property of the reason `rejected`, a rejected promise, holds.
//
fn rejection_message(rt: *runtime_state.Runtime, rejected: value_module.Value) test_runtime.Outcome {
    const state = promise.promise_of(rejected);
    std.debug.assert(state.state == @import("object-layout.zig").promise_state.rejected);
    state.is_handled = 1;
    promise.untrack_rejection(rt, rejected);
    return test_runtime.outcome_of(rt, object.get_property(rt, state.result, define.key_of(rt, "message")));
}

//
// Checks a module that cannot run has nothing to instantiate, that evaluating it rejects with a
// SyntaxError or TypeError of its message, the same promise every time, and that import.source()
// of it gives that error for a module that failed to load, and node's
// ERR_SOURCE_PHASE_NOT_DEFINED SyntaxError for a module that failed to link or any other one.
//
test "a module that cannot run rejects every evaluation and source phase import with its error" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var program: ThreeModules = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            failed_module("/work/broken.js", program_info.module_flag_failed_syntax, "broken.js:2:3: bad"),
            failed_module("/work/gone.js", program_info.module_flag_failed_resolution, "gone.js:1:8: missing"),
            failed_module("/work/a b.js", program_info.module_flag_failed_link, "a b.js:1:10: unlinked"),
        },
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    for (program_info.modules_of(rt.program.?)) |*module| {
        try testing.expect(module_records.is_failed(module));
    }
    try testing.expect(!module_records.is_failed(&module_with_path("/work/main.js")));
    try module_records.link_modules(rt);

    const first = module_records.evaluate(rt, 0);
    try testing.expectEqual(first, module_records.evaluate(rt, 0));
    try test_runtime.expect_text(rt, rejection_message(rt, first), "broken.js:2:3: bad");
    const reason = module_records.record_of(rt, 0).evaluation_error;
    const syntax_prototype = runtime_state.intrinsic(rt, .syntax_error_prototype);
    try testing.expectEqual(syntax_prototype, try object.get_prototype_of(rt, reason));
    const gone = module_records.evaluate(rt, 1);
    try test_runtime.expect_text(rt, rejection_message(rt, gone), "gone.js:1:8: missing");
    const type_prototype = runtime_state.intrinsic(rt, .type_error_prototype);
    try testing.expectEqual(type_prototype, try object.get_prototype_of(rt, module_records.record_of(rt, 1).evaluation_error));

    const specifier = test_runtime.text(rt, "./broken.js");
    const loaded = try (module_records.dynamic_import_source(rt, 0, specifier));
    try testing.expectEqual(reason, promise.promise_of(loaded).result);
    _ = rejection_message(rt, loaded);
    const unlinked = try (module_records.dynamic_import_source(rt, 2, specifier));
    try test_runtime.expect_text(
        rt,
        rejection_message(rt, unlinked),
        "Source phase import object is not defined for module 'file:///work/a%20b.js'",
    );
    const code = test_runtime.outcome_of(rt, object.get_property(rt, promise.promise_of(unlinked).result, define.key_of(rt, "code")));
    try test_runtime.expect_text(rt, code, "ERR_SOURCE_PHASE_NOT_DEFINED");
    try testing.expectEqual(value_module.empty_value, module_records.record_of(rt, 2).evaluation_error);
    const missing = try (module_records.dynamic_import_source(rt, module_records.missing_module, specifier));
    try test_runtime.expect_text(rt, rejection_message(rt, missing), "Cannot find module './broken.js'");

    program.modules[2] = module_with_path("node:fs");
    program.modules[2].flags = 0;
    const builtin = try (module_records.dynamic_import_source(rt, 2, specifier));
    try test_runtime.expect_text(
        rt,
        rejection_message(rt, builtin),
        "Source phase import object is not defined for module 'node:fs'",
    );
}

//
// Tests module-records.zig.
//

const std = @import("std");
const string = @import("string.zig");
const inspect = @import("inspect.zig");
const module_records = @import("module-records.zig");
const object_layout = @import("object-layout.zig");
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

    module_records.table_of(rt).entry = 1;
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
        const main = test_runtime.outcome_of(rt, object.get_property(rt, meta, define.key_of(rt, "main")));
        try test_runtime.expect_value(main, value_module.from_boolean(case[0] == 1));
    }
    const builtin = module_records.import_meta_of(rt, 3);
    const missing = test_runtime.outcome_of(rt, object.get_property(rt, builtin, define.key_of(rt, "filename")));
    try test_runtime.expect_value(missing, value_module.undefined_value);
    try testing.expect(module_records.is_drive_path("c:/"));
    try testing.expect(!module_records.is_drive_path("c:"));
    try testing.expect(!module_records.is_drive_path("1:/a"));
    try testing.expect(module_records.is_windows_path("//server/share/a.js"));
    try testing.expect(!module_records.is_windows_path("/a.js"));
    try testing.expect(string.equals_latin1(rt, module_records.file_name_value(rt, "C:/app/a.js"), "C:\\app\\a.js"));
    try testing.expect(string.equals_latin1(rt, module_records.file_name_value(rt, "/app/a.js"), "/app/a.js"));
    try testing.expectEqual(module_records.index_of_path(rt, "C:\\app\\main.js"), module_records.index_of_path(rt, "C:/app/main.js"));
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
// Returns the `message` property of the reason `rejected`, a promise that rejects once the jobs
// queued have run, holds.
//
fn rejection_message(rt: *runtime_state.Runtime, rejected: value_module.Value) test_runtime.Outcome {
    const state = promise.promise_of(rejected);
    state.is_handled = 1;
    std.debug.assert(promise.run_jobs(rt) == null);
    std.debug.assert(state.state == object_layout.promise_state.rejected);
    promise.untrack_rejection(rt, rejected);
    return test_runtime.outcome_of(rt, object.get_property(rt, state.result, define.key_of(rt, "message")));
}

//
// Checks a module that cannot run has nothing to instantiate, that evaluating it rejects with a
// new SyntaxError of its message every time, and that import.source() of it gives that error for a
// module whose own text is broken, and node's ERR_SOURCE_PHASE_NOT_DEFINED SyntaxError for a module
// that failed to link, one with a broken import or any other one.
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
            failed_module("/work/gone.js", program_info.module_flag_failed_syntax | program_info.module_flag_failed_import, "gone.js:1:8: bad"),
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
    const second = module_records.evaluate(rt, 0);
    try test_runtime.expect_text(rt, rejection_message(rt, first), "broken.js:2:3: bad");
    try test_runtime.expect_text(rt, rejection_message(rt, second), "broken.js:2:3: bad");
    const reason = promise.promise_of(first).result;
    try testing.expect(reason != promise.promise_of(second).result);
    const syntax_prototype = runtime_state.intrinsic(rt, .syntax_error_prototype);
    try testing.expectEqual(syntax_prototype, try object.get_prototype_of(rt, reason));
    try test_runtime.expect_text(rt, rejection_message(rt, module_records.evaluate(rt, 1)), "gone.js:1:8: bad");

    const loaded = try module_records.dynamic_import_source(rt, 0);
    try test_runtime.expect_text(rt, rejection_message(rt, loaded), "broken.js:2:3: bad");
    const imports_broken = try module_records.dynamic_import_source(rt, 1);
    try test_runtime.expect_text(
        rt,
        rejection_message(rt, imports_broken),
        "Source phase import object is not defined for module 'file:///work/gone.js'",
    );
    const unlinked = try module_records.dynamic_import_source(rt, 2);
    try test_runtime.expect_text(
        rt,
        rejection_message(rt, unlinked),
        "Source phase import object is not defined for module 'file:///work/a%20b.js'",
    );
    const code = test_runtime.outcome_of(rt, object.get_property(rt, promise.promise_of(unlinked).result, define.key_of(rt, "code")));
    try test_runtime.expect_text(rt, code, "ERR_SOURCE_PHASE_NOT_DEFINED");
    try testing.expectEqual(value_module.empty_value, module_records.record_of(rt, 2).evaluation_error);

    program.modules[2] = module_with_path("node:fs");
    program.modules[2].flags = 0;
    const builtin = try module_records.dynamic_import_source(rt, 2);
    try test_runtime.expect_text(
        rt,
        rejection_message(rt, builtin),
        "Source phase import object is not defined for module 'node:fs'",
    );
}

//
// Checks settle_import_later settles a promise in the job it is asked to, whether it fulfills or
// rejects, which keeps import() promises in node's order.
//
test "settle_import_later settles after the number of jobs given" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    for ([_]bool{ false, true }) |is_rejected| {
        const result = promise.create_intrinsic_promise(rt);
        promise.promise_of(result).is_handled = 1;
        module_records.settle_import_later(rt, result, test_runtime.number(7), is_rejected, 3);
        for (0..3) |_| {
            try testing.expect(promise.is_pending(result));
            const job = rt.jobs.items[rt.job_queue_head];
            rt.job_queue_head += 1;
            try promise.run_job(rt, job);
        }
        try testing.expect(promise.run_jobs(rt) == null);
        const settled: @TypeOf(object_layout.promise_state.rejected) = if (is_rejected)
            object_layout.promise_state.rejected
        else
            object_layout.promise_state.fulfilled;
        try testing.expectEqual(settled, promise.promise_of(result).state);
        try testing.expectEqual(test_runtime.number(7), promise.promise_of(result).result);
    }
}

//
// Checks has_async_graph looks through every module a module imports, circles included,
// note_entry_evaluation keeps only an evaluation that is still going, and index_of_path takes the
// module without an import type first.
//
test "has_async_graph, note_entry_evaluation and index_of_path read the modules" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const main_requests = [_]u64{1};
    const middle_requests = [_]u64{ 0, 2 };
    const import_type = "\x00json";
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
            module_with_path("/work/main.ts"),
            module_with_path("/work/typed.ts"),
            module_with_path("/work/typed.ts"),
        },
    };
    program.modules[0].requested_modules_address = @intFromPtr(&main_requests);
    program.modules[0].requested_module_count = main_requests.len;
    program.modules[1].requested_modules_address = @intFromPtr(&middle_requests);
    program.modules[1].requested_module_count = middle_requests.len;
    program.modules[1].instance_address = @intFromPtr(import_type.ptr);
    program.modules[1].instance_length = import_type.len;
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    for (0..3) |index| {
        module_records.record_of(rt, index).has_top_level_await = false;
    }
    try testing.expect(!module_records.has_async_graph(rt, 0));
    module_records.record_of(rt, 2).has_top_level_await = true;
    try testing.expect(module_records.has_async_graph(rt, 0));
    try testing.expect(module_records.has_async_graph(rt, 1));

    const evaluation = promise.create_intrinsic_promise(rt);
    module_records.note_entry_evaluation(rt, 0, evaluation);
    try testing.expectEqual(evaluation, module_records.record_of(rt, 0).evaluation_promise);
    promise.fulfill_promise(rt, evaluation, value_module.undefined_value);
    module_records.note_entry_evaluation(rt, 1, evaluation);
    try testing.expectEqual(value_module.undefined_value, module_records.record_of(rt, 1).evaluation_promise);

    try testing.expectEqual(@as(u64, 2), module_records.index_of_path(rt, "/work/typed.ts"));
    try testing.expectEqual(module_records.missing_module, module_records.index_of_path(rt, "/work/no-such-file.ts"));
    try testing.expectEqual(module_records.missing_module, module_records.index_of_path(rt, "node:nothing"));
    program.modules[2].path_length = 0;
    try testing.expectEqual(@as(u64, 1), module_records.index_of_path(rt, "/work/typed.ts"));
}

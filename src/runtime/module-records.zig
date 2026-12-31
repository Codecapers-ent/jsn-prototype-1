//
// The module graph at run time: one record per module of the program, linking (running every
// module's instantiate function) and the spec's Evaluate with InnerModuleEvaluation, cycles and
// asynchronous modules (top-level await), plus dynamic import(), namespaces and import.meta.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("array.zig");
const async_function = @import("async-function.zig");
const conversions = @import("conversions.zig");
const data_url = @import("data-url.zig");
const define = @import("builtins/define.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const gc = @import("gc.zig");
const import_attributes = @import("import-attributes.zig");
const inspect = @import("inspect.zig");
const module_namespace = @import("module-namespace.zig");
const module_resolution = @import("module-resolution.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const program_info = @import("program-info.zig");
const function_info_module = @import("function-info.zig");
const promise = @import("promise.zig");
const object_layout = @import("object-layout.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const empty_value = value_module.empty_value;
const undefined_value = value_module.undefined_value;

//
// The index dynamic import() passes for a specifier that names no compiled-in module.
//
pub const missing_module: u64 = std.math.maxInt(u64);

//
// A module's evaluation status.
//
pub const Status = enum(u8) {
    linked,
    evaluating,
    evaluating_async,
    evaluated,
};

//
// The run-time state of one module (a Cyclic Module Record's fields).
//
pub const ModuleRecord = struct {
    //
    // Its evaluation status.
    //
    status: Status = .linked,

    //
    // The state of its job in node's ES module loader cache, which decides whether an `import()`
    // checks its import attributes (import-attributes.zig).
    //
    job: import_attributes.Job = .none,

    //
    // [[DFSIndex]] and [[DFSAncestorIndex]] of InnerModuleEvaluation.
    //
    dfs_index: u64 = 0,
    dfs_ancestor_index: u64 = 0,

    //
    // The index of the root of its strongly connected component.
    //
    cycle_root: u64 = 0,

    //
    // Whether its body has top-level await.
    //
    has_top_level_await: bool = false,

    //
    // [[AsyncEvaluation]] and its order number.
    //
    async_evaluation: bool = false,
    async_evaluation_order: u64 = 0,

    //
    // [[PendingAsyncDependencies]].
    //
    pending_async_dependencies: u64 = 0,

    //
    // [[AsyncParentModules]]: indexes of modules waiting for this one.
    //
    async_parent_modules: std.ArrayList(u64) = .empty,

    //
    // The promise of [[TopLevelCapability]], or UNDEFINED.
    //
    top_level_promise: Value = undefined_value,

    //
    // node's ModuleJobSync.evaluationPromise: the promise of the evaluation the module's own job
    // started, when a module it reaches has top-level await, or UNDEFINED before it and once it is
    // over. An `import()` of the module waits for it.
    //
    evaluation_promise: Value = undefined_value,

    //
    // [[EvaluationError]]'s thrown value, or EMPTY.
    //
    evaluation_error: Value = empty_value,

    //
    // Its namespace object, or UNDEFINED until made.
    //
    namespace: Value = undefined_value,

    //
    // Its import.meta object, or UNDEFINED until made.
    //
    import_meta: Value = undefined_value,

    //
    // The string jsn_module_await gave for the top-level await its body last waited at (the line
    // and caret node's unsettled top-level await warning prints), or UNDEFINED before its first.
    //
    await_location: Value = undefined_value,
};

//
// The module records with the counter of asynchronous evaluation order.
//
pub const ModuleTable = struct {
    //
    // One record per module, in program order.
    //
    records: []ModuleRecord,

    //
    // The next [[AsyncEvaluationOrder]].
    //
    next_async_order: u64 = 1,

    //
    // Why node's loader refuses the static import that import_attributes.mark_job stopped at: the
    // message of its condition, until make_job throws the error it gives.
    //
    refused_import: ?[]const u8 = null,

    //
    // The state module-resolution.zig resolves specifiers with, or undefined before the first.
    //
    resolver_state: Value = undefined_value,
};

//
// module-resolution.zig's functions, for failure_reason, in a section whose references keep nothing
// in the runtime package, so the slot is null in a program with no import() and no module that
// failed for an import that names nothing (jsn_keep_module_resolution, which the linker keeps for
// one). A var, so the compiler cannot read the value it starts with in its place.
//
pub var resolution: ?*const module_resolution.Functions linksection(resolution_section) = &module_resolution.kept_functions;

//
// The section of `resolution`.
//
const resolution_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.resolution" else switch (builtin.object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// Returns the module table of the runtime.
//
pub fn table_of(rt: *Runtime) *ModuleTable {
    assert(rt.module_records != 0);
    return @ptrFromInt(rt.module_records);
}

//
// Returns the record of module `index`.
//
pub fn record_of(rt: *Runtime, index: u64) *ModuleRecord {
    const table = table_of(rt);
    assert(index < table.records.len);
    return &table.records[index];
}

//
// Makes the module records for the program.
//
pub fn init_module_records(rt: *Runtime) void {
    const program = rt.program.?;
    const gpa = runtime_state.system_allocator(rt);
    const table = gpa.create(ModuleTable) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    table.* = .{ .records = gpa.alloc(ModuleRecord, program.module_count) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    } };
    for (table.records, program_info.modules_of(program)) |*record, *module| {
        record.* = .{ .has_top_level_await = module.flags & program_info.module_flag_async != 0 };
    }
    rt.module_records = @intFromPtr(table);
}

//
// Frees the module records.
//
pub fn deinit_module_records(rt: *Runtime) void {
    if (rt.module_records == 0) {
        return;
    }
    const gpa = runtime_state.system_allocator(rt);
    const table = table_of(rt);
    for (table.records) |*record| {
        record.async_parent_modules.deinit(gpa);
    }
    gpa.free(table.records);
    gpa.destroy(table);
    rt.module_records = 0;
}

//
// Marks the values module records hold, as GC roots.
//
pub fn mark_module_records(rt: *Runtime, mark_stack: *gc.MarkStack) void {
    if (rt.module_records == 0) {
        return;
    }
    gc.mark_word(rt, mark_stack, table_of(rt).resolver_state);
    for (table_of(rt).records) |*record| {
        gc.mark_word(rt, mark_stack, record.top_level_promise);
        gc.mark_word(rt, mark_stack, record.evaluation_promise);
        gc.mark_word(rt, mark_stack, record.evaluation_error);
        gc.mark_word(rt, mark_stack, record.namespace);
        gc.mark_word(rt, mark_stack, record.import_meta);
        gc.mark_word(rt, mark_stack, record.await_location);
    }
}

//
// Returns the ModuleInfo of module `index`.
//
pub fn info_of(rt: *Runtime, index: u64) *const program_info.ModuleInfo {
    const modules = program_info.modules_of(rt.program.?);
    assert(index < modules.len);
    return &modules[index];
}

//
// Calls a module's compiled function (instantiate or body) by its FunctionInfo: a plain call
// for a synchronous one, a started async function (returning its promise) for an async body.
//
pub fn call_module_function(rt: *Runtime, info_address: u64) Thrown!Value {
    const info = program_info.function_info_at(info_address);
    // A module body is a plain or an async function, so no generator's built-ins come in here,
    // and the program never sees it, so an async one needs no %AsyncFunction.prototype%.
    const callee = if (function.closure_group_of(function_info_module.kind_of(info)) == .async_function)
        function.coroutine_calls().create_async_module_closure(rt, info)
    else
        function.create_closure(rt, info, 0, undefined_value, .plain);
    return function.call_function(rt, callee, undefined_value, &.{});
}

//
// Links the program: runs every module's instantiate function in order, which creates the
// module environments and their hoisted functions. A module that cannot run has no code, so
// it has nothing to instantiate.
//
pub fn link_modules(rt: *Runtime) Thrown!void {
    const program = rt.program.?;
    for (program_info.modules_of(program)) |*module| {
        if (is_failed(module)) {
            continue;
        }
        _ = try call_module_function(rt, module.instantiate_info);
    }
}

//
// Returns whether `module` is one only `import()` or `require` reaches that cannot run: the
// compiler could not load or link it, so it has no code, only the message of its error.
//
pub fn is_failed(module: *const program_info.ModuleInfo) bool {
    return module.flags & program_info.module_flags_failed != 0;
}

//
// Returns whether the module's own text does not parse, so its loader gets no module from it, where
// another failed module loads and one of its imports does not.
//
pub fn is_broken(module: *const program_info.ModuleInfo) bool {
    const flags = program_info.module_flag_failed_syntax | program_info.module_flag_failed_import;
    return module.flags & flags == program_info.module_flag_failed_syntax;
}

//
// Makes the error node's loader rejects with when loading or linking module `index` fails: its own
// error for an import that names nothing and for import attributes it refuses, otherwise a
// SyntaxError of the failure message. node's loader keeps no job of a failed module, or links it
// again, so each import() or require of one makes the error again.
//
pub fn failure_reason(rt: *Runtime, index: u64) Value {
    const module = info_of(rt, index);
    assert(is_failed(module));
    const message = program_info.failure_message_of(module);
    if (module.flags & program_info.module_flag_failed_attributes != 0) {
        import_attributes.throw_failed_attributes(rt, message) catch return promise.take_exception(rt);
    }
    if (module.flags & program_info.module_flag_failed_resolution != 0) {
        // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
        // with in its place.
        const slot: *const volatile ?*const module_resolution.Functions = &resolution;
        slot.*.?.throw_failed_resolution(rt, message) catch return promise.take_exception(rt);
    }
    return errors.create_error(rt, .syntax_error, message);
}

//
// Evaluates every module that defines globals, in load order, so the globals are on the global
// object before the entry module runs. Such a module has no top-level await, so its evaluation
// settles at once; throws what one of them threw.
//
pub fn evaluate_global_modules(rt: *Runtime) Thrown!void {
    const modules = program_info.modules_of(rt.program.?);
    for (modules, 0..) |*module, index| {
        if (module.flags & program_info.module_flag_globals == 0) {
            continue;
        }
        assert(module.flags & program_info.module_flag_async == 0);
        const evaluated = promise.promise_of(evaluate(rt, index));
        if (evaluated.state == object_layout.promise_state.rejected) {
            return runtime_state.throw_value(rt, evaluated.result);
        }
    }
}

//
// Evaluate(): evaluates a module and what it imports, returning the promise of its top-level
// capability, which settles when it and every asynchronous dependency has run.
//
pub fn evaluate(rt: *Runtime, start: u64) Value {
    var index = start;
    if (is_failed(info_of(rt, index))) {
        const rejected = promise.create_intrinsic_promise(rt);
        promise.reject_promise(rt, rejected, failure_reason(rt, index));
        return rejected;
    }
    var record = record_of(rt, index);
    // A module whose evaluation threw keeps its own record: the stack members of a failed
    // evaluation have no [[CycleRoot]], and every later evaluation rejects with its
    // [[EvaluationError]].
    const threw = record.evaluation_error != empty_value;
    if ((record.status == .evaluating_async or record.status == .evaluated) and !threw) {
        index = record.cycle_root;
        record = record_of(rt, index);
    }
    if (record.top_level_promise != undefined_value) {
        return record.top_level_promise;
    }
    const gpa = runtime_state.system_allocator(rt);
    var stack: std.ArrayList(u64) = .empty;
    defer stack.deinit(gpa);
    const capability = promise.create_intrinsic_promise(rt);
    record.top_level_promise = capability;
    if (inner_module_evaluation(rt, index, &stack, 0)) |_| {
        if (!record_of(rt, index).async_evaluation) {
            promise.fulfill_promise(rt, capability, undefined_value);
        }
    } else |_| {
        const thrown = promise.take_exception(rt);
        for (stack.items) |member| {
            const failed = record_of(rt, member);
            failed.status = .evaluated;
            failed.evaluation_error = thrown;
        }
        promise.reject_promise(rt, capability, thrown);
    }
    return capability;
}

//
// InnerModuleEvaluation: depth-first evaluation that finds strongly connected components, runs
// synchronous bodies in post order and starts asynchronous ones once their dependencies finish.
//
pub fn inner_module_evaluation(rt: *Runtime, index: u64, stack: *std.ArrayList(u64), dfs_index: u64) Thrown!u64 {
    const gpa = runtime_state.system_allocator(rt);
    const record = record_of(rt, index);
    if (record.status == .evaluating_async or record.status == .evaluated) {
        if (record.evaluation_error != empty_value) {
            return runtime_state.throw_value(rt, record.evaluation_error);
        }
        return dfs_index;
    }
    if (record.status == .evaluating) {
        return dfs_index;
    }
    record.status = .evaluating;
    record.dfs_index = dfs_index;
    record.dfs_ancestor_index = dfs_index;
    record.pending_async_dependencies = 0;
    var next_index = dfs_index + 1;
    stack.append(gpa, index) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    for (program_info.requested_modules_of(info_of(rt, index))) |required_index| {
        next_index = try inner_module_evaluation(rt, required_index, stack, next_index);
        var required = record_of(rt, required_index);
        if (required.status == .evaluating) {
            record.dfs_ancestor_index = @min(record.dfs_ancestor_index, required.dfs_ancestor_index);
        } else {
            required = record_of(rt, required.cycle_root);
            if (required.evaluation_error != empty_value) {
                return runtime_state.throw_value(rt, required.evaluation_error);
            }
        }
        if (required.async_evaluation) {
            record.pending_async_dependencies += 1;
            required.async_parent_modules.append(gpa, index) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
    if (record.pending_async_dependencies > 0 or record.has_top_level_await) {
        const table = table_of(rt);
        record.async_evaluation = true;
        record.async_evaluation_order = table.next_async_order;
        table.next_async_order += 1;
        if (record.pending_async_dependencies == 0) {
            // Only a graph with top-level await gets here, and its code keeps the coroutine
            // functions (function.coroutines).
            try function.coroutine_calls().execute_async_module(rt, index);
        }
    } else {
        _ = try call_module_function(rt, info_of(rt, index).body_info);
    }
    assert(record.dfs_ancestor_index <= record.dfs_index);
    if (record.dfs_ancestor_index == record.dfs_index) {
        while (stack.pop()) |member_index| {
            const member = record_of(rt, member_index);
            member.status = .evaluated;
            if (member.async_evaluation) {
                member.status = .evaluating_async;
            }
            member.cycle_root = index;
            if (member_index == index) {
                break;
            }
        }
    }
    return next_index;
}

//
// ExecuteAsyncModule: runs a module body that has top-level await (or waits for asynchronous
// dependencies) and continues the graph when its promise settles.
//
pub fn execute_async_module(rt: *Runtime, index: u64) Thrown!void {
    const body = try call_module_function(rt, info_of(rt, index).body_info);
    var settled = body;
    if (!promise.is_promise(body)) {
        settled = promise.create_intrinsic_promise(rt);
        promise.fulfill_promise(rt, settled, undefined_value);
    }
    const empty = runtime_state.name_value(rt, .empty);
    const on_fulfilled = function.create_native_function(rt, &__execute_async_module_fulfilled, empty, 1, .{});
    const on_rejected = function.create_native_function(rt, &__execute_async_module_rejected, empty, 1, .{});
    const number = value_module.from_number(@floatFromInt(index));
    function.function_of(on_fulfilled).slots[0] = number;
    function.function_of(on_rejected).slots[0] = number;
    promise.perform_then(rt, settled, on_fulfilled, on_rejected, null, undefined_value);
}

//
// Returns the module index a module reaction function keeps in its first slot.
//
pub fn __module_index_of(callee: Value) u64 {
    const number = value_module.to_number_unchecked(function.function_of(callee).slots[0]);
    return @intFromFloat(number);
}

//
// The fulfill reaction of an asynchronous module's body.
//
pub fn __execute_async_module_fulfilled(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = argument_count;
    _ = arguments;
    _ = new_target;
    async_module_fulfilled(rt, __module_index_of(callee));
    return undefined_value;
}

//
// The reject reaction of an asynchronous module's body.
//
pub fn __execute_async_module_rejected(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    const reason = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
    async_module_rejected(rt, __module_index_of(callee), reason);
    return undefined_value;
}

//
// AsyncModuleExecutionFulfilled: marks the module evaluated, resolves its capability and runs
// the waiting ancestors whose dependencies are now all done, in asynchronous evaluation order.
//
pub fn async_module_fulfilled(rt: *Runtime, index: u64) void {
    const gpa = runtime_state.system_allocator(rt);
    const record = record_of(rt, index);
    if (record.status == .evaluated) {
        assert(record.evaluation_error != empty_value);
        return;
    }
    record.async_evaluation = false;
    record.status = .evaluated;
    if (record.top_level_promise != undefined_value) {
        promise.fulfill_promise(rt, record.top_level_promise, undefined_value);
    }
    var ready: std.ArrayList(u64) = .empty;
    defer ready.deinit(gpa);
    gather_available_ancestors(rt, index, &ready);
    // A heap sort, which is not stable, gives the order a stable sort would, because no two
    // modules share an [[AsyncEvaluationOrder]]. Its code is a small part of std.mem.sort's, a
    // block sort of about 18 KB that every program held, since the evaluation of modules is part
    // of starting any program (docs/tree-shaking.md).
    std.sort.heap(u64, ready.items, rt, __async_module_fulfilled_less);
    for (ready.items) |ready_index| {
        const ancestor = record_of(rt, ready_index);
        if (ancestor.status == .evaluated) {
            continue;
        }
        if (ancestor.has_top_level_await) {
            execute_async_module(rt, ready_index) catch {
                async_module_rejected(rt, ready_index, promise.take_exception(rt));
            };
            continue;
        }
        if (call_module_function(rt, info_of(rt, ready_index).body_info)) |_| {
            ancestor.async_evaluation = false;
            ancestor.status = .evaluated;
            if (ancestor.top_level_promise != undefined_value) {
                promise.fulfill_promise(rt, ancestor.top_level_promise, undefined_value);
            }
        } else |_| {
            async_module_rejected(rt, ready_index, promise.take_exception(rt));
        }
    }
}

//
// Orders modules by their asynchronous evaluation order.
//
pub fn __async_module_fulfilled_less(rt: *Runtime, left: u64, right: u64) bool {
    return record_of(rt, left).async_evaluation_order < record_of(rt, right).async_evaluation_order;
}

//
// GatherAvailableAncestors: the waiting parents whose last pending dependency this was, and
// (for synchronous ones) their parents in turn.
//
pub fn gather_available_ancestors(rt: *Runtime, index: u64, ready: *std.ArrayList(u64)) void {
    const gpa = runtime_state.system_allocator(rt);
    const parents = record_of(rt, index).async_parent_modules.items;
    for (parents) |parent_index| {
        if (std.mem.indexOfScalar(u64, ready.items, parent_index) != null) {
            continue;
        }
        const parent = record_of(rt, parent_index);
        if (record_of(rt, parent.cycle_root).evaluation_error != empty_value) {
            continue;
        }
        assert(parent.pending_async_dependencies > 0);
        parent.pending_async_dependencies -= 1;
        if (parent.pending_async_dependencies == 0) {
            ready.append(gpa, parent_index) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
            if (!parent.has_top_level_await) {
                gather_available_ancestors(rt, parent_index, ready);
            }
        }
    }
}

//
// AsyncModuleExecutionRejected: records the error on the module and every waiting ancestor and
// rejects their capabilities, the module's own first.
//
pub fn async_module_rejected(rt: *Runtime, index: u64, reason: Value) void {
    const record = record_of(rt, index);
    if (record.status == .evaluated) {
        return;
    }
    record.evaluation_error = reason;
    record.status = .evaluated;
    // The module's own capability is rejected before its waiting ancestors', as ECMA-262 now
    // orders AsyncModuleExecutionRejected and V8 does.
    if (record.top_level_promise != undefined_value) {
        promise.reject_promise(rt, record.top_level_promise, reason);
    }
    for (record.async_parent_modules.items) |parent_index| {
        async_module_rejected(rt, parent_index, reason);
    }
}

//
// Awaits `value` at a top-level await of module `index`'s body, first keeping `location` (the
// await's line and caret) so append_unsettled_top_level_awaits can name it if the await never
// settles.
//
pub fn module_await(rt: *Runtime, index: u64, value: Value, location: Value) Thrown!Value {
    assert(value_module.is_string(location));
    record_of(rt, index).await_location = location;
    return async_function.await_value(rt, value);
}

//
// Appends to `text` node's warning for each module whose body is still waiting at a top-level
// await, in the order the modules started evaluating. run_program writes it to standard error
// when the event loop has run out of work while the entry module's evaluation is still pending,
// and then exits with code 13 as node does.
//
pub fn append_unsettled_top_level_awaits(rt: *Runtime, text: *inspect.Text) void {
    const gpa = runtime_state.system_allocator(rt);
    var waiting: std.ArrayList(u64) = .empty;
    defer waiting.deinit(gpa);

    for (table_of(rt).records, 0..) |*record, index| {
        if (record.status == .evaluating_async and record.await_location != undefined_value) {
            waiting.append(gpa, index) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
    // A heap sort, as in async_module_fulfilled: no two orders are the same.
    std.sort.heap(u64, waiting.items, rt, __async_module_fulfilled_less);
    var line_end: []const u8 = "\n";
    if (rt.platform.os == .windows) {
        // node writes this warning through the C library's standard error, which on Windows is
        // in text mode and so ends each line with a carriage return and a line feed.
        line_end = "\r\n";
    }
    for (waiting.items) |index| {
        var warning: inspect.Text = .empty;
        defer warning.deinit(gpa);
        inspect.append_bytes(rt, &warning, "Warning: Detected unsettled top-level await at ");
        append_file_url(rt, &warning, program_info.path_of(info_of(rt, index)));
        inspect.append_string_units(rt, &warning, record_of(rt, index).await_location);
        // node ends the warning with a blank line and two more line feeds.
        inspect.append_bytes(rt, &warning, "\n\n\n\n");
        var lines = std.mem.splitScalar(u8, warning.items[0 .. warning.items.len - 1], '\n');
        while (lines.next()) |line| {
            inspect.append_bytes(rt, text, line);
            inspect.append_bytes(rt, text, line_end);
        }
    }
}

//
// Returns module `index`'s namespace object, making it on first use.
//
pub fn namespace_of(rt: *Runtime, index: u64) Value {
    const record = record_of(rt, index);
    if (record.namespace == undefined_value) {
        record.namespace = module_namespace.create_namespace(rt, index);
    }
    return record.namespace;
}

//
// Returns the module index `index`, which the linker filled in for an `import.require("...")`, as
// a number for the CommonJS loader, or -1 when no module was compiled in for the specifier.
//
pub fn module_index_number(rt: *Runtime, index: u64) Value {
    _ = rt;
    if (index == missing_module) {
        return value_module.from_number(-1);
    }
    return value_module.from_number(@floatFromInt(index));
}

//
// import(): a promise for the namespace of a compiled-in module, after evaluating it. The promise
// rejects with what reading the import attributes of `options` throws, then with what node's loader
// throws for the attributes.
//
pub fn dynamic_import(rt: *Runtime, index: u64, options: Value) Thrown!Value {
    const attributes = import_attributes.read_import_attributes(rt, options) catch {
        return rejected_promise(rt);
    };
    return dynamic_import_with(rt, index, attributes);
}

//
// Returns a promise rejected with the pending exception, which it takes.
//
pub fn rejected_promise(rt: *Runtime) Value {
    const reason = promise.take_exception(rt);
    const result = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, result, reason);
    return result;
}

//
// How many jobs node's import() takes to settle its promise once the async functions it goes
// through have their result: `import` of the module loader (lib/internal/modules/esm/loader.js)
// returns the promise of the function onImport.tracePromise runs, and
// importModuleDynamicallyCallback (utils.js) returns the promise of `import`, and each of these
// takes jobs to pass on. An import() that fails while its modules load settles this many jobs after
// the call, and any other this many after the module's evaluation, which the `await` of its job
// put one job after the call.
//
pub const import_settle_jobs: u32 = 4;

//
// Queues the settling of `result`, the promise of an import(), after `jobs` more jobs: it
// fulfills with `value`, or rejects with it when `is_rejected`.
//
pub fn settle_import_later(rt: *Runtime, result: Value, value: Value, is_rejected: bool, jobs: u32) void {
    assert(jobs > 0);
    const on_step = if (is_rejected) &__import_step_rejected else &__import_step_fulfilled;
    const step = function.create_native_function(rt, on_step, runtime_state.name_value(rt, .empty), 1, .{});
    function.function_of(step).slots[0] = value_module.from_number(@floatFromInt(jobs - 1));
    function.function_of(step).slots[1] = result;
    function.function_of(step).slots[2] = value;
    const settled = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, settled, undefined_value);
    promise.perform_then(rt, settled, step, undefined_value, null, undefined_value);
}

//
// One of the jobs settle_import_later queues, for a promise that fulfills.
//
pub fn __import_step_fulfilled(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = argument_count;
    _ = arguments;
    _ = new_target;
    return __import_step(rt, callee, false);
}

//
// One of the jobs settle_import_later queues, for a promise that rejects.
//
pub fn __import_step_rejected(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = argument_count;
    _ = arguments;
    _ = new_target;
    return __import_step(rt, callee, true);
}

//
// Settles the promise in the second slot of `callee` with the value in its third, or queues the
// next job while its first slot, how many are left, is not zero.
//
pub fn __import_step(rt: *Runtime, callee: Value, is_rejected: bool) Value {
    const slots = function.function_of(callee).slots;
    const left: u32 = @intFromFloat(value_module.to_number_unchecked(slots[0]));
    if (left > 0) {
        settle_import_later(rt, slots[1], slots[2], is_rejected, left);
    } else if (is_rejected) {
        promise.reject_promise(rt, slots[1], slots[2]);
    } else {
        promise.fulfill_promise(rt, slots[1], slots[2]);
    }
    return undefined_value;
}

//
// Returns the promise of an import() that failed while its modules loaded, which rejects with
// `reason` as many jobs after the call as node's does.
//
pub fn failed_import(rt: *Runtime, reason: Value) Value {
    const result = promise.create_intrinsic_promise(rt);
    settle_import_later(rt, result, reason, true, import_settle_jobs);
    return result;
}

//
// import() of module `index` with the import attributes `attributes` already read, as
// import_attributes.read_import_attributes gives them: node's `import` of the module loader
// (lib/internal/modules/esm/loader.js). A module that cannot be loaded rejects without a job, and
// any other runs its job, __dynamic_import_start, one job after the call.
//
pub fn dynamic_import_with(rt: *Runtime, imported: u64, attributes: Value) Thrown!Value {
    const index = import_attributes.instance_of(rt, imported, attributes) catch {
        return failed_import(rt, promise.take_exception(rt));
    };
    import_attributes.load_module(rt, index, attributes, .evaluation) catch {
        return failed_import(rt, promise.take_exception(rt));
    };
    if (info_of(rt, index).flags & program_info.module_flags_failed_load != 0) {
        return failed_import(rt, failure_reason(rt, index));
    }
    const result = promise.create_intrinsic_promise(rt);
    // The module is evaluated in a job after the code that called import(), as node's loader
    // evaluates it once its module job resolves, so a module a static import also reaches is
    // evaluated in the static graph's order first.
    const empty = runtime_state.name_value(rt, .empty);
    const on_start = function.create_native_function(rt, &__dynamic_import_start, empty, 1, .{});
    function.function_of(on_start).slots[0] = value_module.from_number(@floatFromInt(index));
    function.function_of(on_start).slots[1] = result;
    const started = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, started, undefined_value);
    promise.perform_then(rt, started, on_start, undefined_value, null, undefined_value);
    return result;
}

//
// Returns whether module `index` or a module it imports statically, directly or through others,
// has top-level await: V8's IsGraphAsync, node's hasAsyncGraph.
//
pub fn has_async_graph(rt: *Runtime, index: u64) bool {
    const gpa = runtime_state.system_allocator(rt);
    const is_visited = gpa.alloc(bool, table_of(rt).records.len) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    defer gpa.free(is_visited);
    @memset(is_visited, false);
    var stack: std.ArrayList(u64) = .empty;
    defer stack.deinit(gpa);
    stack.append(gpa, index) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    is_visited[index] = true;
    while (stack.pop()) |visited| {
        if (record_of(rt, visited).has_top_level_await) {
            return true;
        }
        for (program_info.requested_modules_of(info_of(rt, visited))) |required| {
            if (!is_visited[required]) {
                is_visited[required] = true;
                stack.append(gpa, required) catch {
                    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                };
            }
        }
    }
    return false;
}

//
// Notes that the entry module's own job started its evaluation, whose promise is `evaluation`, as
// ModuleJobSync's run does for an entry module whose graph has top-level await.
//
pub fn note_entry_evaluation(rt: *Runtime, entry: u64, evaluation: Value) void {
    if (promise.is_pending(evaluation)) {
        record_of(rt, entry).evaluation_promise = evaluation;
    }
}

//
// The job dynamic_import_with queues: runs the job of the module in the callee's first slot for the
// promise in its second slot, as ModuleJobSync's run does (lib/internal/modules/esm/module_job.js).
// A module that failed before rejects with its error. One whose evaluation has begun, whoever began
// it, waits only for the evaluation its own job started, so its namespace can come while its body
// waits at a top-level await that another module's import led to. Any other is evaluated, and waited
// for when its graph has top-level await.
//
pub fn __dynamic_import_start(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = argument_count;
    _ = arguments;
    _ = new_target;
    const index = __module_index_of(callee);
    const result = function.function_of(callee).slots[1];
    if (is_failed(info_of(rt, index))) {
        settle_import_later(rt, result, failure_reason(rt, index), true, import_settle_jobs);
        return undefined_value;
    }
    const record = record_of(rt, index);
    if (record.evaluation_error == empty_value and record.status != .linked) {
        if (record.evaluation_promise != undefined_value and promise.is_pending(record.evaluation_promise)) {
            settle_import_with(rt, index, result, record.evaluation_promise);
        } else {
            settle_import_later(rt, result, namespace_of(rt, index), false, import_settle_jobs);
        }
        return undefined_value;
    }
    const waits = record.evaluation_error == empty_value and has_async_graph(rt, index);
    const evaluated = evaluate(rt, index);
    if (waits) {
        record_of(rt, index).evaluation_promise = evaluated;
        settle_import_with(rt, index, result, evaluated);
        return undefined_value;
    }
    const outcome = promise.promise_of(evaluated);
    assert(outcome.state != object_layout.promise_state.pending);
    if (outcome.state == object_layout.promise_state.rejected) {
        outcome.is_handled = 1;
        promise.untrack_rejection(rt, evaluated);
        settle_import_later(rt, result, outcome.result, true, import_settle_jobs);
    } else {
        settle_import_later(rt, result, namespace_of(rt, index), false, import_settle_jobs);
    }
    return undefined_value;
}

//
// Settles `result`, the promise of an import() of module `index`, once `evaluation`, the promise of
// the module's evaluation, settles.
//
pub fn settle_import_with(rt: *Runtime, index: u64, result: Value, evaluation: Value) void {
    const empty = runtime_state.name_value(rt, .empty);
    const on_fulfilled = function.create_native_function(rt, &__dynamic_import_fulfilled, empty, 1, .{});
    const on_rejected = function.create_native_function(rt, &__dynamic_import_rejected, empty, 1, .{});
    for ([_]Value{ on_fulfilled, on_rejected }) |reaction| {
        function.function_of(reaction).slots[0] = value_module.from_number(@floatFromInt(index));
        function.function_of(reaction).slots[1] = result;
    }
    promise.perform_then(rt, evaluation, on_fulfilled, on_rejected, null, undefined_value);
}

//
// import.source(): the source phase import of a module, a promise for its source object. No
// module jsn compiles has one, as node gives none for a JavaScript module, so the promise rejects:
// with what node's loader throws for its import attributes, of which a source phase import has none
// (so a JSON module rejects with ERR_IMPORT_ATTRIBUTE_MISSING), with the SyntaxError of a module
// whose own text is broken, or otherwise with node's ERR_SOURCE_PHASE_NOT_DEFINED
// SyntaxError. A module that could not be linked rejects with that SyntaxError too, as does one
// with an import that failed, since a source phase import neither links the module nor loads what
// it imports. The module is never evaluated.
//
pub fn dynamic_import_source(rt: *Runtime, imported: u64) Thrown!Value {
    const attributes = array.create_array(rt, 0);
    const index = import_attributes.instance_of(rt, imported, attributes) catch {
        return failed_import(rt, promise.take_exception(rt));
    };
    import_attributes.load_module(rt, index, attributes, .source) catch {
        return failed_import(rt, promise.take_exception(rt));
    };
    const module = info_of(rt, index);
    if (is_broken(module)) {
        return failed_import(rt, failure_reason(rt, index));
    }
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Source phase import object is not defined for module '") catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const path = program_info.path_of(module);
    if (std.mem.startsWith(u8, path, "node:")) {
        message.appendSlice(gpa, path) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    } else {
        append_file_url(rt, &message, path);
    }
    message.append(gpa, '\'') catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const reason = errors.create_error(rt, .syntax_error, message.items);
    const code = string.string_from_wtf8(rt, "ERR_SOURCE_PHASE_NOT_DEFINED");
    object.add_property(rt, reason, define.key_of(rt, "code"), code, undefined_value, property_table.attribute.default_data);
    // node's `import` awaits the job of the module, one job more, and then asks for the object.
    const result = promise.create_intrinsic_promise(rt);
    settle_import_later(rt, result, reason, true, import_settle_jobs + 1);
    return result;
}

//
// The fulfill reaction of the evaluation an import() waits for: the import() fulfills with the
// namespace of the module in the callee's first slot, once node's async functions have passed it
// on, and the module's job has no evaluation to wait for any more.
//
pub fn __dynamic_import_fulfilled(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = argument_count;
    _ = arguments;
    _ = new_target;
    const index = __module_index_of(callee);
    record_of(rt, index).evaluation_promise = undefined_value;
    settle_import_later(rt, function.function_of(callee).slots[1], namespace_of(rt, index), false, import_settle_jobs);
    return undefined_value;
}

//
// The reject reaction of the evaluation an import() waits for: the import() rejects with what the
// evaluation threw, once node's async functions have passed it on.
//
pub fn __dynamic_import_rejected(rt: *Runtime, callee: Value, this: Value, argument_count: u64, arguments: [*]const Value, new_target: Value) callconv(.c) Value {
    _ = this;
    _ = new_target;
    const reason = function.argument_at(function.arguments_slice(argument_count, arguments), 0);
    settle_import_later(rt, function.function_of(callee).slots[1], reason, true, import_settle_jobs);
    return undefined_value;
}

//
// Returns the index of the module compiled from the file at `path`, or missing_module: the module
// whose path it is, or, when no module has it, the one whose file the symbolic links in it lead to,
// since a module's path is that of its real file, as in node. A TypeScript file's module without a
// `type` import attribute comes before those with one.
//
pub fn index_of_path(rt: *Runtime, path: []const u8) u64 {
    const found = __index_of_exact_path(rt, path);
    if (found != missing_module or path.len == 0 or std.mem.startsWith(u8, path, "node:")) {
        return found;
    }
    var buffer: [4096]u8 = undefined;
    var length: u32 = 0;
    if (platform_module.file_realpath(&rt.platform, path, &buffer, &length) != 0) {
        return missing_module;
    }
    return __index_of_exact_path(rt, buffer[0..length]);
}

//
// Returns the index of the module whose path is `path`, as index_of_path does, or missing_module.
//
pub fn __index_of_exact_path(rt: *Runtime, name: []const u8) u64 {
    var buffer: [4096]u8 = undefined;
    var path = name;
    if (name.len <= buffer.len and (std.mem.startsWith(u8, name, "\\\\") or
        (name.len >= 3 and std.ascii.isAlphabetic(name[0]) and name[1] == ':')))
    {
        // A Windows path has `/` between its folders in the program.
        path = buffer[0..name.len];
        _ = std.mem.replace(u8, name, "\\", "/", buffer[0..name.len]);
    }
    var typed: u64 = missing_module;
    for (program_info.modules_of(rt.program.?), 0..) |*module, index| {
        if (!std.mem.eql(u8, program_info.path_of(module), path)) {
            continue;
        }
        if (program_info.import_type_of(module) == null) {
            return index;
        }
        if (typed == missing_module) {
            typed = index;
        }
    }
    return typed;
}

//
// Returns whether `path` is an absolute Windows path as the compiler writes it: a drive letter, a
// colon and a `/`, such as `C:/app/main.js`, or `//` and a server, such as `//server/share/main.js`.
//
pub fn is_windows_path(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "//") or is_drive_path(path);
}

//
// Returns whether `path` starts with a drive letter, a colon and a `/`.
//
pub fn is_drive_path(path: []const u8) bool {
    return path.len >= 3 and std.ascii.isAlphabetic(path[0]) and path[1] == ':' and path[2] == '/';
}

//
// Returns the Windows path `path` with `\` between its folders, which the caller frees with the
// system allocator.
//
pub fn __windows_file_name(rt: *Runtime, path: []const u8) []u8 {
    const filename = runtime_state.system_allocator(rt).dupe(u8, path) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    std.mem.replaceScalar(u8, filename, '/', '\\');
    return filename;
}

//
// Returns the module path `path` as the string node has for the file, with `\` between the folders
// of a Windows path.
//
pub fn file_name_value(rt: *Runtime, path: []const u8) Value {
    if (!is_windows_path(path)) {
        return string.string_from_wtf8(rt, path);
    }
    const filename = __windows_file_name(rt, path);
    defer runtime_state.system_allocator(rt).free(filename);
    return string.string_from_wtf8(rt, filename);
}

//
// Adds import.meta.dirname and import.meta.filename to `meta` for the module at the Windows path
// `path`, such as `C:/app/main.js`, with `\` between folders as node gives them on Windows:
// `C:\app` and `C:\app\main.js`. A module at the root of a drive or a share has the root, `C:\` or
// `\\server\share\`, as its dirname.
//
pub fn __add_windows_file_names(rt: *Runtime, meta: Value, path: []const u8) void {
    assert(is_windows_path(path));
    const filename = __windows_file_name(rt, path);
    defer runtime_state.system_allocator(rt).free(filename);
    const last = std.mem.lastIndexOfScalar(u8, filename, '\\').?;
    const is_root = last == 2 or (filename[0] == '\\' and std.mem.countScalar(u8, filename, '\\') == 4);
    const directory = filename[0 .. last + @intFromBool(is_root)];
    object.add_property(rt, meta, define.key_of(rt, "dirname"), string.string_from_wtf8(rt, directory), undefined_value, property_table.attribute.default_data);
    object.add_property(rt, meta, define.key_of(rt, "filename"), string.string_from_wtf8(rt, filename), undefined_value, property_table.attribute.default_data);
}

//
// Returns module `index`'s import.meta object: null prototype, `url` the file URL of its path.
//
pub fn import_meta_of(rt: *Runtime, index: u64) Value {
    const record = record_of(rt, index);
    if (record.import_meta != undefined_value) {
        return record.import_meta;
    }
    const meta = object.create_object(rt, value_module.null_value);
    const gpa = runtime_state.system_allocator(rt);
    const path = program_info.path_of(info_of(rt, index));
    // A module compiled with the absolute path of its file has import.meta.dirname and
    // import.meta.filename, as node gives every module loaded from a file.
    if (is_windows_path(path)) {
        __add_windows_file_names(rt, meta, path);
    } else if (path.len > 0 and path[0] == '/') {
        const directory = std.fs.path.dirnamePosix(path) orelse "/";
        object.add_property(rt, meta, define.key_of(rt, "dirname"), string.string_from_wtf8(rt, directory), undefined_value, property_table.attribute.default_data);
        object.add_property(rt, meta, define.key_of(rt, "filename"), string.string_from_wtf8(rt, path), undefined_value, property_table.attribute.default_data);
    }
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(gpa);
    append_file_url(rt, &url, path);
    const url_value = string.string_from_wtf8(rt, url.items);
    const resolve_key = define.key_of(rt, "resolve");
    const resolve = define.create_function(rt, import_meta_resolve, resolve_key, 1);
    define.slots_of(resolve)[0] = url_value;
    object.add_property(rt, meta, resolve_key, resolve, undefined_value, property_table.attribute.default_data);
    object.add_property(rt, meta, runtime_state.name_value(rt, .url), url_value, undefined_value, property_table.attribute.default_data);
    record.import_meta = meta;
    return meta;
}

//
// import.meta.resolve(specifier): the URL a specifier names, as node resolves it, against the
// module's URL, which the function's first slot holds. A relative or absolute path is resolved
// against it, with `.` and `..` segments removed and the characters a URL path cannot hold
// percent-escaped. A specifier with a URL scheme, such as `node:fs` or `file:///a.js`, is its
// own URL. A bare specifier names a package, and jsn has none, so it throws as node does for a
// package it cannot find.
//
pub fn import_meta_resolve(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    const base = define.slots_of(call.callee)[0];
    const specifier = try conversions.to_string(rt, define.argument(call, 0));
    const gpa = runtime_state.system_allocator(rt);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    string.append_utf8(rt, &text, gpa, specifier, false) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    const path = text.items;
    const relative = std.mem.startsWith(u8, path, "./") or std.mem.startsWith(u8, path, "../") or
        std.mem.eql(u8, path, ".") or std.mem.eql(u8, path, "..");
    if (!relative and !std.mem.startsWith(u8, path, "/")) {
        if (has_url_scheme(path)) {
            return specifier;
        }
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot find package '");
        errors.append_string(rt, &message, specifier);
        errors.append_text(rt, &message, "' imported from ");
        errors.append_string(rt, &message, base);
        return errors.throw_built(rt, .@"error", &message);
    }
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(gpa);
    string.append_utf8(rt, &url, gpa, base, false) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    const prefix = "file://";
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    if (path[0] == '/') {
        append_url_path(rt, &joined, path);
    } else {
        const directory_end = std.mem.lastIndexOfScalar(u8, url.items, '/').? + 1;
        joined.appendSlice(gpa, url.items[prefix.len..directory_end]) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        append_url_path(rt, &joined, path);
    }
    var resolved: std.ArrayList(u8) = .empty;
    defer resolved.deinit(gpa);
    resolved.appendSlice(gpa, prefix) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    remove_dot_segments(rt, &resolved, joined.items);
    return string.string_from_wtf8(rt, resolved.items);
}

//
// Whether a specifier starts with a URL scheme of two or more letters, digits, `+`, `-` or `.`,
// the first a letter, and a colon. One letter is a Windows drive, not a scheme.
//
pub fn has_url_scheme(text: []const u8) bool {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return false;
    if (colon < 2 or !std.ascii.isAlphabetic(text[0])) {
        return false;
    }
    for (text[1..colon]) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '+' and byte != '-' and byte != '.') {
            return false;
        }
    }
    return true;
}

//
// Appends a path to a URL path, percent-escaping the bytes the URL path set escapes: controls,
// space, `"`, `<`, `>`, a backtick, `{`, `}` and every byte above 0x7E. A `?` or `#` and what
// follows are kept as they are.
//
pub fn append_url_path(rt: *Runtime, url: *std.ArrayList(u8), path: []const u8) void {
    const gpa = runtime_state.system_allocator(rt);
    const escaped = " \"<>`{}";
    var in_path = true;
    for (path) |byte| {
        if (byte == '?' or byte == '#') {
            in_path = false;
        }
        var buffer: [3]u8 = undefined;
        buffer[0] = byte;
        var piece: []const u8 = buffer[0..1];
        if (in_path and (byte < 0x20 or byte > 0x7E or std.mem.indexOfScalar(u8, escaped, byte) != null)) {
            piece = std.fmt.bufPrint(&buffer, "%{X:0>2}", .{byte}) catch unreachable;
        }
        url.appendSlice(gpa, piece) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
}

//
// Appends a URL path that starts with `/`, with its `.` and `..` segments removed as the URL
// parser removes them. A query or fragment after the path is kept as it is.
//
pub fn remove_dot_segments(rt: *Runtime, output: *std.ArrayList(u8), path: []const u8) void {
    const gpa = runtime_state.system_allocator(rt);
    const path_end = std.mem.indexOfAny(u8, path, "?#") orelse path.len;
    var segments: std.ArrayList([]const u8) = .empty;
    defer segments.deinit(gpa);
    var pieces = std.mem.splitScalar(u8, path[1..path_end], '/');
    while (pieces.next()) |segment| {
        const last = pieces.peek() == null;
        if (std.mem.eql(u8, segment, ".") or std.ascii.eqlIgnoreCase(segment, "%2e")) {
            if (last) {
                segments.append(gpa, "") catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
        } else if (std.mem.eql(u8, segment, "..") or std.ascii.eqlIgnoreCase(segment, ".%2e") or
            std.ascii.eqlIgnoreCase(segment, "%2e.") or std.ascii.eqlIgnoreCase(segment, "%2e%2e"))
        {
            _ = segments.pop();
            if (last) {
                segments.append(gpa, "") catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
        } else {
            segments.append(gpa, segment) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
    }
    for (segments.items) |segment| {
        output.append(gpa, '/') catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        output.appendSlice(gpa, segment) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    if (segments.items.len == 0) {
        output.append(gpa, '/') catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    output.appendSlice(gpa, path[path_end..]) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Appends the file URL of a path: `file://`, a slash before a drive letter, forward slashes,
// and percent escapes for bytes outside the characters URLs keep as they are. A path that starts
// with `//` has its server there already. The path of a module from a data: URL is that URL.
//
pub fn append_file_url(rt: *Runtime, url: *std.ArrayList(u8), path: []const u8) void {
    const gpa = runtime_state.system_allocator(rt);
    if (data_url.is_data_url(path)) {
        url.appendSlice(gpa, path) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        return;
    }
    const kept = "-._~!$&'()*+,;=:@/";
    url.appendSlice(gpa, if (std.mem.startsWith(u8, path, "//")) "file:" else "file://") catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    if (path.len == 0 or (path[0] != '/' and path[0] != '\\')) {
        url.append(gpa, '/') catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    for (path) |byte| {
        var buffer: [3]u8 = undefined;
        buffer[0] = byte;
        var piece: []const u8 = buffer[0..1];
        if (byte == '\\') {
            piece = "/";
        } else if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, kept, byte) == null) {
            piece = std.fmt.bufPrint(&buffer, "%{X:0>2}", .{byte}) catch unreachable;
        }
        url.appendSlice(gpa, piece) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
}

test {
    _ = @import("module-records.test.zig");
}

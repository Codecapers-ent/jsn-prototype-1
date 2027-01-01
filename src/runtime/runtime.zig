//
// The root of the runtime image: exports every function compiled code calls, by its runtime ABI
// name, with the C calling convention. jsn_runtime_start is the entry the executable's startup
// code calls.
//

const std = @import("std");
const builtin = @import("builtin");
const console = @import("builtins/console.zig");
const node_process = @import("builtins/node-process.zig");
const event_loop = @import("event-loop.zig");
const function = @import("function.zig");
const inspect = @import("inspect.zig");
const libc = @import("libc.zig");
const import_attributes = @import("import-attributes.zig");
const module_records = @import("module-records.zig");
const platform_module = @import("platform.zig");
const program_info = @import("program-info.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;

//
// What a failed safety check of the runtime does: in the runtime image, which is built debug for
// every test and ReleaseSafe for the performance tests (CLAUDE.md, "Debug builds for every
// test"), it writes the check's message to standard error and stops the process with exit code
// 134, as abort() does, where Zig's own handler for a freestanding target would only trap with no
// message. A unit test binary, built for the host, keeps Zig's handler and its stack trace.
//
pub const panic = if (builtin.os.tag == .freestanding) std.debug.FullPanic(runtime_panic) else std.debug.FullPanic(std.debug.defaultPanic);

//
// The panic handler of the runtime image (see `panic`): it names the failed check through the
// platform jsn_runtime_start set up, and traps when a check fails before there is one.
//
fn runtime_panic(message: []const u8, first_trace_address: ?usize) noreturn {
    _ = first_trace_address;
    const platform = panic_platform orelse @trap();
    _ = platform_module.write_bytes(platform, .standard_error, "jsn's runtime stopped on a failed safety check: ");
    _ = platform_module.write_bytes(platform, .standard_error, message);
    _ = platform_module.write_bytes(platform, .standard_error, "\n");
    platform_module.exit_process(platform, 134);
}

//
// The platform runtime_panic writes to, the main runtime's, set once jsn_runtime_start has made it.
//
var panic_platform: ?*const platform_module.Platform = null;

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Starts the program: the executable's startup code calls it with the operating system, the
// imports table, the address the runtime image was loaded at, the ProgramInfo record and
// where the program's arguments and environment are. On Linux the fifth argument is the
// initial stack address, with the argument count first and the argument and environment
// tables after it, and the sixth is zero. On macOS the fifth and sixth are the argument
// and environment tables dyld passed. On Windows both are zero and the platform reads the
// command line and environment through its imports. Never returns.
//
pub export fn jsn_runtime_start(
    os: u64,
    imports: u64,
    image_base: u64,
    program: u64,
    arguments_or_stack: u64,
    environment: u64,
) callconv(.c) noreturn {
    assert(os <= @intFromEnum(platform_module.Os.windows));
    assert(image_base != 0);
    assert(program != 0);
    var platform: platform_module.Platform = undefined;
    var table: [*]const u64 = @ptrFromInt(@alignOf(u64));
    if (imports != 0) {
        table = @ptrFromInt(imports);
    }
    platform_module.init_platform_start(
        &platform,
        @enumFromInt(os),
        table,
        arguments_or_stack,
        environment,
    );
    platform_module.ignore_write_signals(&platform);
    const info: *const program_info.ProgramInfo = @ptrFromInt(program);
    program_info.apply_relocations(info, image_base);
    const rt = realm.create_runtime(&platform, @frameAddress());
    panic_platform = &rt.platform;
    libc.set_system_memory(&rt.system_memory);
    rt.program = info;
    module_records.init_module_records(rt);
    const status = run_program(rt);
    platform_module.exit_process(&rt.platform, status);
}

//
// Runs the program and emits the process's 'exit' event, which can change the exit status.
// Returns the exit status: run_program_status's, or the one an 'exit' listener set, or 1 when
// a listener threw.
//
pub fn run_program(rt: *Runtime) u8 {
    const status = run_program_status(rt);
    return node_process.run_exit(rt, status) catch {
        return report_uncaught(rt, promise.take_exception(rt));
    };
}

//
// Links and evaluates the module graph, then runs the event loop, emitting the process's
// 'beforeExit' event each time it empties, until a listener leaves it empty. An uncaught
// exception or an unhandled rejection goes to the process global's uncaught hook, as node's
// goes to process._fatalException, and the program carries on where a listener or a capture
// callback took it. Returns the exit status: 0, 1 after an uncaught exception or an
// unhandled rejection nothing took, which it reports, 7 when the hook itself threw, or 13
// when the entry module's evaluation never settled, after node's warning about the awaits
// still waiting.
//
pub fn run_program_status(rt: *Runtime) u8 {
    module_records.link_modules(rt) catch {
        return report_uncaught(rt, promise.take_exception(rt));
    };
    // Read before the process global takes JSN_WORKER_ENTRY out of the environment.
    const entry = entry_module(rt);
    module_records.evaluate_global_modules(rt) catch {
        return report_uncaught(rt, promise.take_exception(rt));
    };
    // The globals are ready and the entry module is next: nodeTiming's bootstrapComplete.
    rt.milestones.bootstrap_complete = platform_module.monotonic_nanoseconds(&rt.platform);
    // node's ES module loader has made the jobs of an ES module entry and what it imports, which
    // decides whether a later import() of one of them checks its import attributes.
    import_attributes.mark_entry(rt, entry);
    const evaluation = module_records.evaluate(rt, entry);
    module_records.note_entry_evaluation(rt, entry, evaluation);
    var entry_settled = false;
    // Node 26 evaluates an entry module whose graph has no top-level await synchronously, and
    // runs its tick queue before the microtasks; a graph with one is evaluated inside a promise
    // job, whose microtasks run first.
    if (promise.promise_of(evaluation).state != object_layout.promise_state.pending) {
        const evaluated = promise.promise_of(evaluation);
        if (evaluated.state == object_layout.promise_state.rejected) {
            entry_settled = true;
            promise.untrack_rejection(rt, evaluation);
            if (settle_uncaught(rt, evaluated.result, null, false)) |status| {
                return status;
            }
        }
        console.process_failed_writes(rt);
        while (true) {
            _ = node_process.run_ticks(rt) catch {
                if (settle_uncaught(rt, promise.take_exception(rt), null, false)) |status| {
                    return status;
                }
                continue;
            };
            break;
        }
    }
    while (true) {
        const outcome = event_loop.run_event_loop(rt);
        if (outcome != .completed) {
            if (settle_outcome(rt, outcome, evaluation, &entry_settled)) |status| {
                return status;
            }
            continue;
        }
        if (rt.before_exit_hook == value_module.undefined_value) {
            break;
        }
        node_process.run_before_exit(rt) catch {
            if (settle_uncaught(rt, promise.take_exception(rt), null, false)) |status| {
                return status;
            }
            continue;
        };
        const drained = event_loop.drain_microtasks(rt);
        if (drained != .completed) {
            if (settle_outcome(rt, drained, evaluation, &entry_settled)) |status| {
                return status;
            }
            continue;
        }
        if (!event_loop.is_alive(rt)) {
            break;
        }
    }
    // The loop ran out of work, as node's does before it marks loopExit; a loop an uncaught
    // exception ends leaves it unset, as node's does.
    rt.milestones.loop_exit = platform_module.monotonic_nanoseconds(&rt.platform);
    const evaluated = promise.promise_of(evaluation);
    if (evaluated.state == object_layout.promise_state.rejected and !entry_settled) {
        if (settle_uncaught(rt, evaluated.result, evaluation, true)) |status| {
            return status;
        }
        return 0;
    }
    // Nothing is left to run and the entry module still waits: node warns about each top-level
    // await that never settled and exits with code 13.
    if (evaluated.state == object_layout.promise_state.pending) {
        var text: inspect.Text = .empty;
        module_records.append_unsettled_top_level_awaits(rt, &text);
        _ = platform_module.write_bytes(&rt.platform, .standard_error, text.items);
        text.deinit(runtime_state.system_allocator(rt));
        return 13;
    }
    return 0;
}

//
// The environment variable that makes a process a Worker: the parent's node:worker_threads
// sets it to the index of the module the Worker runs, which the compiler compiled into the
// program for the Worker's filename (docs/worker-threads.md).
//
pub const worker_entry_variable = "JSN_WORKER_ENTRY";

//
// Whether this is the test version of the runtime, which -Dcheck-left-out builds, read by
// define.zig through the root module. Only the runtime package is built with the option, so only
// a root of this file reads it.
//
pub const check_left_out = @import("jsn_options").check_left_out;

//
// Every how many heap allocations the stress version of the runtime, which -Dgc-stress builds,
// runs a whole collection first, or 0 in every other build, read by heap.zig through the root
// module as check_left_out is.
//
pub const gc_stress_interval = @import("jsn_options").gc_stress_interval;

//
// Returns the index of the module the program runs: the entry module, 0, or in a Worker's
// process the module JSN_WORKER_ENTRY names, when it names one of the program's modules.
//
pub fn entry_module(rt: *Runtime) u64 {
    // Read through a volatile pointer, so the optimizer cannot put the value the slot starts
    // with in its place.
    const slot: *const volatile ?*const fn (*Runtime) u64 = &worker_entry_lookup;
    const lookup = slot.* orelse return 0;
    return lookup(rt);
}

//
// The function that reads JSN_WORKER_ENTRY, in a section whose references keep nothing in the
// runtime package, so the slot is null, and every program runs its entry module, when the
// executable holds no node:worker_threads, which keeps worker_entry_module and is the only way a
// process of the program starts with that variable (docs/tree-shaking.md). A var, so the
// compiler cannot read the value it starts with in its place.
//
pub var worker_entry_lookup: ?*const fn (*Runtime) u64 linksection(worker_entry_section) = &worker_entry_module;

//
// The section of `worker_entry_lookup`.
//
const worker_entry_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.worker_entry" else switch (builtin.object_format) {
    .macho => "__DATA,__data",
    .coff => ".data",
    else => ".data",
};

//
// entry_module for a program that holds node:worker_threads: the module JSN_WORKER_ENTRY names,
// or the entry module, 0.
//
pub fn worker_entry_module(rt: *Runtime) u64 {
    var buffer: [32]u8 = undefined;
    const text = platform_module.environment_variable(&rt.platform, worker_entry_variable, &buffer) orelse
        return 0;
    const index = std.fmt.parseInt(u64, text, 10) catch return 0;
    if (index >= module_records.table_of(rt).records.len) {
        return 0;
    }
    return index;
}

//
// Hands an outcome that did not complete to the uncaught hook: an uncaught exception as
// one, and an unhandled rejection with its promise, which leaves the list of rejections
// nothing handled once the hook took it. A rejection of the entry module's evaluation
// `entry`, after a top-level await, goes straight to the exception handling, as node's
// runEntryPointWithESMLoader hands it to triggerUncaughtException, and sets
// `entry_settled`. Returns null when the program carries on, and the exit status otherwise.
//
pub fn settle_outcome(
    rt: *Runtime,
    outcome: event_loop.Outcome,
    entry: Value,
    entry_settled: *bool,
) ?u8 {
    switch (outcome) {
        .completed => return null,
        .uncaught => |thrown| return settle_uncaught(rt, thrown, null, false),
        .unhandled_rejection => |reason| {
            assert(rt.unhandled_rejections.items.len > 0);
            const rejected = rt.unhandled_rejections.orderedRemove(0);
            if (rejected == entry) {
                entry_settled.* = true;
                return settle_uncaught(rt, reason, rejected, true);
            }
            return settle_uncaught(rt, reason, rejected, false);
        },
    }
}

//
// Calls the process global's uncaught hook with the thrown value, whether it came from a
// promise, that promise and whether it is the entry module's evaluation, which skips the
// 'unhandledRejection' event, as node calls process._fatalException. Returns null when the
// hook took it, so the program carries on, and otherwise reports it and returns 1, or
// reports what the hook threw and returns 7, as node ends when its exception handler fails.
// Before the process global has set its hook, every exception is reported.
//
pub fn settle_uncaught(rt: *Runtime, thrown: Value, rejected: ?Value, entry: bool) ?u8 {
    if (rt.uncaught_hook == value_module.undefined_value) {
        return report_uncaught(rt, thrown);
    }
    const from_promise = value_module.from_boolean(rejected != null);
    const promise_value = rejected orelse value_module.undefined_value;
    const handled = function.call(
        rt,
        rt.uncaught_hook,
        value_module.undefined_value,
        &.{ thrown, from_promise, promise_value, value_module.from_boolean(entry) },
    ) catch {
        // node ends at once when its exception handler throws, without the 'exit' event.
        rt.exit_hook = value_module.undefined_value;
        _ = report_uncaught(rt, promise.take_exception(rt));
        return 7;
    };
    if (handled == value_module.true_value) {
        return null;
    }
    return report_fatal(rt, thrown);
}

//
// Ends the program for an exception nothing took: in a Worker's process the worker's fatal
// exception hook sends it to the parent, as node's workerOnGlobalUncaughtException posts it
// instead of printing it; anywhere else it is written to standard error. Returns exit
// status 1.
//
pub fn report_fatal(rt: *Runtime, thrown: Value) u8 {
    if (rt.fatal_exception_hook == value_module.undefined_value) {
        return report_uncaught(rt, thrown);
    }
    _ = function.call(rt, rt.fatal_exception_hook, value_module.undefined_value, &.{thrown}) catch {
        _ = promise.take_exception(rt);
    };
    return 1;
}

//
// Writes `Uncaught <inspect of the value>` to standard error and returns exit status 1.
//
pub fn report_uncaught(rt: *Runtime, thrown: Value) u8 {
    var text: inspect.Text = .empty;
    inspect.append_bytes(rt, &text, "Uncaught ");
    inspect.inspect(rt, &text, thrown) catch {
        _ = promise.take_exception(rt);
        inspect.append_bytes(rt, &text, "exception");
    };
    inspect.append_bytes(rt, &text, "\n");
    _ = platform_module.write_bytes(&rt.platform, .standard_error, text.items);
    text.deinit(runtime_state.system_allocator(rt));
    return 1;
}

comptime {
    _ = @import("exports.zig");
    _ = @import("exports-elements.zig");
    _ = @import("regexp-exports.zig");
    _ = @import("bigint-exports.zig");
}

test {
    _ = @import("runtime.test.zig");
}

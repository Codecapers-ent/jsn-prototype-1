//
// The root of the runtime image: exports every function compiled code calls, by its runtime ABI
// name, with the C calling convention. jsn_runtime_start is the entry the executable's startup
// code calls.
//

const std = @import("std");
const console = @import("builtins/console.zig");
const node_process = @import("builtins/node-process.zig");
const event_loop = @import("event-loop.zig");
const inspect = @import("inspect.zig");
const module_records = @import("module-records.zig");
const platform_module = @import("platform.zig");
const program_info = @import("program-info.zig");
const object_layout = @import("object-layout.zig");
const promise = @import("promise.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;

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
    const info: *const program_info.ProgramInfo = @ptrFromInt(program);
    program_info.apply_relocations(info, image_base);
    const rt = realm.create_runtime(&platform, @frameAddress());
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
// 'beforeExit' event each time it empties, until a listener leaves it empty. Returns the exit
// status: 0, 1 after an uncaught exception or an unhandled rejection, which it reports, or 13
// when the entry module's evaluation never settled, after node's warning about the awaits still
// waiting.
//
pub fn run_program_status(rt: *Runtime) u8 {
    module_records.link_modules(rt) catch {
        return report_uncaught(rt, promise.take_exception(rt));
    };
    module_records.evaluate_global_modules(rt) catch {
        return report_uncaught(rt, promise.take_exception(rt));
    };
    // The globals are ready and the entry module is next: nodeTiming's bootstrapComplete.
    rt.milestones.bootstrap_complete = platform_module.monotonic_nanoseconds(&rt.platform);
    const evaluation = module_records.evaluate(rt, 0);
    // Node 26 evaluates an entry module whose graph has no top-level await synchronously, and
    // runs its tick queue before the microtasks; a graph with one is evaluated inside a promise
    // job, whose microtasks run first.
    if (promise.promise_of(evaluation).state != object_layout.promise_state.pending) {
        console.process_failed_writes(rt);
        _ = node_process.run_ticks(rt) catch {
            return report_uncaught(rt, promise.take_exception(rt));
        };
    }
    while (true) {
        if (report_outcome(rt, event_loop.run_event_loop(rt))) |status| {
            return status;
        }
        if (rt.before_exit_hook == value_module.undefined_value) {
            break;
        }
        node_process.run_before_exit(rt) catch {
            return report_uncaught(rt, promise.take_exception(rt));
        };
        if (report_outcome(rt, event_loop.drain_microtasks(rt))) |status| {
            return status;
        }
        if (!event_loop.is_alive(rt)) {
            break;
        }
    }
    // The loop ran out of work, as node's does before it marks loopExit; a loop an uncaught
    // exception ends leaves it unset, as node's does.
    rt.milestones.loop_exit = platform_module.monotonic_nanoseconds(&rt.platform);
    const evaluated = promise.promise_of(evaluation);
    if (evaluated.state == object_layout.promise_state.rejected) {
        return report_uncaught(rt, evaluated.result);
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
// Reports an uncaught exception or unhandled rejection and returns exit status 1, or returns
// null when the work completed.
//
pub fn report_outcome(rt: *Runtime, outcome: event_loop.Outcome) ?u8 {
    return switch (outcome) {
        .completed => null,
        .uncaught => |thrown| report_uncaught(rt, thrown),
        .unhandled_rejection => |reason| report_uncaught(rt, reason),
    };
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

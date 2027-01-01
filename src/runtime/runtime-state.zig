//
// Defines the Runtime: the one state of a running program, which jsn_runtime_start allocates and
// passes as the first argument of every runtime function and compiled function. The runtime has
// no global variables, so everything that lives as long as the program lives here: the platform,
// the heap, the pending exception, the realm's intrinsic objects, interned names, the job queue,
// timers and module records. Also defines the error set internal runtime functions use to say a
// JavaScript exception is pending.
//

const std = @import("std");
const builtin = @import("builtin");
const descriptor_reads = @import("descriptor-reads.zig");
const heap_module = @import("heap.zig");
const host_time_zone = @import("builtins/host-time-zone.zig");
const platform_module = @import("platform.zig");
const program_info = @import("program-info.zig");
const system_memory = @import("system-memory.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Value = value_module.Value;

//
// The error an internal runtime function returns when it throws: the thrown value is in
// Runtime.pending_exception. Export wrappers turn it into the exception marker.
//
pub const Thrown = error{Thrown};

//
// The realm's intrinsic objects, by index into Runtime.intrinsics. Each built-in area adds the
// intrinsics it defines here and fills them in its install function.
//
pub const Intrinsic = enum(u32) {
    global_object,
    object_prototype,
    object_constructor,
    object_prototype_to_string,
    function_prototype,
    function_constructor,
    throw_type_error,
    array_prototype,
    array_constructor,
    array_prototype_values,
    iterator_prototype,
    async_iterator_prototype,
    array_iterator_prototype,
    array_iterator_prototype_next,
    generator_function_prototype,
    generator_prototype,
    async_function_prototype,
    async_generator_function_prototype,
    async_generator_prototype,
    error_prototype,
    error_constructor,
    error_stack_getter,
    error_stack_header_getter,
    error_stack_setter,
    type_error_prototype,
    type_error_constructor,
    range_error_prototype,
    range_error_constructor,
    reference_error_prototype,
    reference_error_constructor,
    syntax_error_prototype,
    syntax_error_constructor,
    eval_error_prototype,
    eval_error_constructor,
    uri_error_prototype,
    uri_error_constructor,
    aggregate_error_prototype,
    aggregate_error_constructor,
    suppressed_error_prototype,
    suppressed_error_constructor,
    promise_prototype,
    promise_constructor,
    symbol_prototype,
    symbol_constructor,
    string_prototype,
    string_constructor,
    number_prototype,
    number_constructor,
    boolean_prototype,
    boolean_constructor,
    bigint_prototype,
    bigint_constructor,
    regexp_prototype,
    regexp_constructor,
    date_prototype,
    date_constructor,
    string_iterator_prototype,
    timeout_prototype,
    immediate_prototype,
    console_object,
    console_log,
    console_state,
    map_prototype,
    map_constructor,
    map_iterator_prototype,
    set_prototype,
    set_constructor,
    set_iterator_prototype,
    weak_map_prototype,
    weak_map_constructor,
    weak_set_prototype,
    weak_set_constructor,
    weak_ref_prototype,
    weak_ref_constructor,
    finalization_registry_prototype,
    finalization_registry_constructor,
    array_buffer_prototype,
    shared_array_buffer_prototype,
    iterator_constructor,
    iterator_helper_prototype,
    wrap_for_valid_iterator_prototype,
    data_view_prototype,
    typed_array_constructor,
    typed_array_prototype,
    int8_array_prototype,
    uint8_array_prototype,
    uint8_clamped_array_prototype,
    int16_array_prototype,
    uint16_array_prototype,
    int32_array_prototype,
    uint32_array_prototype,
    float16_array_prototype,
    float32_array_prototype,
    float64_array_prototype,
    big_int64_array_prototype,
    big_uint64_array_prototype,
    atomics_waiter_list,
    regexp_string_iterator_prototype,
    array_buffer_constructor,
    shared_array_buffer_constructor,
    regexp_prototype_exec,
    regexp_legacy_state,
    disposable_stack_prototype,
    disposable_stack_constructor,
    async_disposable_stack_prototype,
    async_disposable_stack_constructor,
    intl_collator_prototype,
    intl_date_time_format_prototype,
    intl_date_time_format_constructor,
    intl_list_format_prototype,
    intl_locale_prototype,
    intl_number_format_prototype,
    intl_number_format_constructor,
    intl_plural_rules_prototype,
    intl_relative_time_format_prototype,
    intl_duration_format_prototype,
    intl_display_names_prototype,
    intl_segmenter_prototype,
    intl_segments_prototype,
    intl_segment_iterator_prototype,
    temporal_duration_prototype,
    temporal_instant_prototype,
    temporal_plain_date_prototype,
    temporal_plain_time_prototype,
    temporal_plain_date_time_prototype,
    temporal_plain_year_month_prototype,
    temporal_plain_month_day_prototype,
    temporal_zoned_date_time_prototype,
};

//
// How many intrinsics there are.
//
pub const intrinsic_count = @typeInfo(Intrinsic).@"enum".fields.len;

//
// The well-known symbols, by index into Runtime.symbols.
//
pub const WellKnownSymbol = enum(u32) {
    async_iterator,
    has_instance,
    is_concat_spreadable,
    iterator,
    match,
    match_all,
    replace,
    search,
    species,
    split,
    to_primitive,
    to_string_tag,
    unscopables,
    dispose,
    async_dispose,
};

//
// How many well-known symbols there are.
//
pub const well_known_symbol_count = @typeInfo(WellKnownSymbol).@"enum".fields.len;

//
// Property names and strings the runtime uses often, interned once at startup, by index into
// Runtime.names. The text of each is its tag name, except where name_text gives another.
//
pub const Name = enum(u32) {
    length,
    name,
    prototype,
    constructor,
    message,
    stack,
    cause,
    errors,
    next,
    done,
    value,
    then,
    @"return",
    throw,
    get,
    set,
    toString,
    valueOf,
    writable,
    enumerable,
    configurable,
    callee,
    default,
    url,
    log,
    @"error",
    warn,
    info,
    debug,
    console,
    globalThis,
    __proto__,
    empty,
    @"undefined",
    @"null",
    @"true",
    @"false",
    NaN,
    Infinity,
    object,
    function,
    string,
    number,
    boolean,
    symbol,
    bigint,
    anonymous,
    Error,
    Object,
    resolve,
    reject,
    status,
    reason,
    fulfilled,
    rejected,
};

//
// How many names there are.
//
pub const name_count = @typeInfo(Name).@"enum".fields.len;

//
// Returns the text of a name: its tag name, or the empty string for `empty`.
//
pub fn name_text(name: Name) []const u8 {
    if (name == .empty) {
        return "";
    }
    return @tagName(name);
}

//
// A job on the job queue: a promise reaction or another job a built-in enqueues, run in order
// after the current script and before timers. The words are values or raw heap pointers; the
// collector scans every queued job.
//
pub const Job = struct {
    //
    // Which job it is: one of job_kind.
    //
    kind: u64,

    //
    // The job's operands.
    //
    first: Value,
    second: Value,
    third: Value,

    //
    // The async context the job runs in, captured where the job was queued, or
    // undefined for the empty context.
    //
    async_context: Value = value_module.undefined_value,

    //
    // The async id the job runs as, or 0 when node's executionAsyncId is 0 there.
    //
    async_id: i64 = 0,

    //
    // The async id that triggered the job's resource.
    //
    async_trigger_id: i64 = 0,

    //
    // The resource the job runs as, or undefined.
    //
    async_resource: Value = value_module.undefined_value,

    //
    // The async id whose destroy hooks run after the job, for a microtask, or 0.
    //
    async_destroy_id: i64 = 0,
};

//
// The kinds of job.
//
pub const job_kind = struct {
    //
    // A promise reaction: first is the reaction record, second the settled value.
    //
    pub const promise_reaction: u64 = 0;

    //
    // A thenable resolution: first the promise, second the thenable, third its then function.
    //
    pub const promise_resolve_thenable: u64 = 1;

    //
    // A plain callback: first the function, second `this`, third an argument.
    //
    pub const callback: u64 = 2;
};

//
// A timer of setTimeout or setInterval, in a slot of Runtime.timer_slots. A slot whose timer
// ran out or was cleared is free (callback EMPTY) and reused for the next timer.
//
pub const Timer = struct {
    //
    // The timer's id, the number its Timeout object converts to.
    //
    id: u64,

    //
    // The Timeout object setTimeout returned.
    //
    object: Value,

    //
    // The function to call, or EMPTY for a free slot.
    //
    callback: Value,

    //
    // The extra arguments to pass, as an array, or undefined.
    //
    arguments: Value,

    //
    // The loop time, in milliseconds, the timer was started at.
    //
    start_milliseconds: f64,

    //
    // How long after its start the timer is due, in milliseconds.
    //
    duration_milliseconds: f64,

    //
    // 1 for setInterval, which starts again after each call.
    //
    repeat: u64,

    //
    // 1 while the timer keeps the event loop alive (Timeout.prototype.ref and unref).
    //
    referenced: u64,

    //
    // The async context the timer callback runs in, captured where it was started.
    //
    async_context: Value = value_module.undefined_value,

    //
    // The timer's async id and the id that triggered it.
    //
    async_id: i64 = 0,
    async_trigger_id: i64 = 0,

    //
    // The index in Runtime.timer_lists of the list the timer waits in, or no_index.
    //
    list: u32,

    //
    // The previous and next timer of the list, or no_index.
    //
    previous: u32,
    next: u32,
};

//
// The index meaning "none" in timer slots and lists.
//
pub const no_index: u32 = std.math.maxInt(u32);

//
// The timers of one duration, in the order they were started, as Node keeps them: the list is
// due when its first timer is, and lists due at the same time run in the order of their ids.
//
pub const TimerList = struct {
    //
    // The duration every timer of the list has, in milliseconds.
    //
    duration_milliseconds: f64,

    //
    // When the list is due next, in loop milliseconds.
    //
    expiry_milliseconds: f64,

    //
    // The list's id, renewed each time the list is put back after running.
    //
    id: u64,

    //
    // The first and last timer slot of the list, or no_index when the list is free.
    //
    head: u32,
    tail: u32,

    //
    // The list's position in Runtime.timer_queue.
    //
    queue_position: u32,
};

//
// A callback of setImmediate.
//
pub const Immediate = struct {
    //
    // The Immediate object setImmediate returned.
    //
    object: Value,

    //
    // The function to call, or EMPTY once cleared.
    //
    callback: Value,

    //
    // The extra arguments to pass, as an array, or undefined.
    //
    arguments: Value,

    //
    // The async context the immediate callback runs in, captured where it was queued.
    //
    async_context: Value = value_module.undefined_value,

    //
    // The immediate's async id and the id that triggered it.
    //
    async_id: i64 = 0,
    async_trigger_id: i64 = 0,

    //
    // 1 while the immediate keeps the event loop alive, 0 after its unref().
    //
    referenced: u64 = 1,
};

//
// The moments of a program's life that node's performance.nodeTiming reports, as monotonic
// clock readings, each zero until the program reaches it, and the nanoseconds the event loop
// has spent waiting, which nodeTiming.idleTime and performance.eventLoopUtilization read.
//
pub const Milestones = struct {
    environment: u64 = 0,
    bootstrap_complete: u64 = 0,
    loop_start: u64 = 0,
    loop_exit: u64 = 0,
    loop_idle_nanoseconds: u64 = 0,
};

//
// The state of a running program.
//
pub const Runtime = struct {
    //
    // How the runtime reaches the operating system.
    //
    platform: platform_module.Platform,

    //
    // The allocator of the runtime's own tables.
    //
    system_memory: system_memory.SystemMemory,

    //
    // The garbage-collected heap.
    //
    heap: heap_module.Heap,

    //
    // The thrown value while an exception propagates, or undefined.
    //
    pending_exception: Value,

    //
    // 1 while the pending completion is a generator's return() rather than a throw, so catch
    // blocks pass it along and finally blocks see it; 0 otherwise.
    //
    pending_is_return: u64,

    //
    // The highest address of the native stack the collector scans, recorded at startup.
    //
    stack_base: u64,

    //
    // The coroutine running now, or 0 on the native stack. A *coroutine.Coroutine.
    //
    current_coroutine: u64,

    //
    // Stacks of finished coroutines kept for the next one, linked through their first word.
    //
    free_coroutine_stacks: u64,

    //
    // The realm's intrinsic objects.
    //
    intrinsics: [intrinsic_count]Value,

    //
    // The well-known symbols.
    //
    symbols: [well_known_symbol_count]Value,

    //
    // The interned common names.
    //
    names: [name_count]Value,

    //
    // The interned strings: an open-addressing set of string cell addresses, 0 for an empty
    // entry and 1 for a removed one. The collector removes strings no one else holds.
    //
    intern_table: []u64,

    //
    // How many entries of intern_table hold a string.
    //
    intern_count: u64,

    //
    // How many entries of intern_table are removed markers.
    //
    intern_removed_count: u64,

    //
    // The symbols of Symbol.for, as key string and symbol value pairs.
    //
    symbol_registry: std.ArrayList(Value),

    //
    // The job queue, run from job_queue_head on.
    //
    jobs: std.ArrayList(Job),

    //
    // The index of the next job to run.
    //
    job_queue_head: u64,

    //
    // The timer slots, used and free.
    //
    timer_slots: std.ArrayList(Timer),

    //
    // The timer lists, one per duration in use; a list with head no_index is free.
    //
    timer_lists: std.ArrayList(TimerList),

    //
    // The timer lists in use as a binary min-heap keyed by expiry, then id.
    //
    timer_queue: std.ArrayList(u32),

    //
    // The id of the next timer.
    //
    next_timer_id: u64,

    //
    // The id of the next timer list.
    //
    next_timer_list_id: u64,

    //
    // How many timers wait and keep the event loop alive.
    //
    referenced_timer_count: u64,

    //
    // The setImmediate callbacks queued, run from immediate_head on.
    //
    immediates: std.ArrayList(Immediate),

    //
    // The index of the next immediate to run.
    //
    immediate_head: u64,

    //
    // The event loop's clock: whole milliseconds since the loop's start, read at the points Node
    // reads it (before running timers and after waiting).
    //
    loop_milliseconds: f64,

    //
    // Whether a write to standard output has failed since node's tick queue last ran, so an
    // 'error' event waits to be emitted (see console.process_failed_writes).
    //
    standard_output_failed: bool = false,

    //
    // libuv's error code for that write, the first of those that wait.
    //
    standard_output_error: i32 = 0,

    //
    // Whether console has already had an 'error' event on standard output, which makes the next
    // one unhandled.
    //
    standard_output_error_emitted: bool = false,

    //
    // The targets WeakRefs have given out in the running job, which live until it ends.
    //
    kept_objects: std.ArrayList(Value) = .empty,

    //
    // The machine's time zone, once a program has asked for local time, or null.
    //
    host_time_zone: ?host_time_zone.HostZone = null,

    //
    // The monotonic clock reading the loop's milliseconds count from.
    //
    loop_start_nanoseconds: u64,

    //
    // The moments performance.nodeTiming reports and the time the event loop spent waiting.
    //
    milestones: Milestones = .{},

    //
    // How many spaces console.group indents the console's output by.
    //
    console_indentation: u64,

    //
    // The arrays Array.prototype.join is joining now, so a cycle joins as "". Each is also on
    // the native stack of its join call.
    //
    join_stack: std.ArrayList(Value),

    //
    // The values in system memory that native code keeps across code that may allocate, each a
    // slice registered with root_values for as long as its function runs, by the address of the
    // variable or field that holds it. The collector does not look inside system memory, so
    // without this a value kept only in such a slice, like a match that
    // RegExp.prototype[Symbol.replace] has collected, is freed by the next collection.
    //
    rooted_values: std.ArrayList(*const []Value),

    //
    // The counters of console.count, an object with a null prototype keyed by label.
    //
    console_counts: Value,

    //
    // Promises rejected with no handler, reported when the job queue empties unless a handler
    // is added before then.
    //
    unhandled_rejections: std.ArrayList(Value),

    //
    // The program the linker described, or null in unit tests.
    //
    program: ?*const program_info.ProgramInfo,

    //
    // The module records, one per module of the program. A *module_records.ModuleRecord array.
    //
    module_records: u64,

    //
    // The state of Math.random's xorshift128+ generator.
    //
    random_state: [2]u64,

    //
    // The next symbol's hash code.
    //
    symbol_hash_seed: u64,

    //
    // How deep property gets and calls of the runtime itself are nested, to throw a RangeError
    // instead of overflowing on a runaway proxy or getter chain.
    //
    native_depth: u64,

    //
    // How deep console.log's formatting is nested, to stop circular structures.
    //
    inspect_depth: u64,

    //
    // util.inspect once node:util has loaded, which inspect passes to a custom inspect method and
    // never calls as one; undefined before.
    //
    inspect_function: Value,
    //
    // node:internal/errors' kIsNodeError symbol once that module has made it, else undefined:
    // the stack of an error that has it starts "name [code]: message", as node's
    // defaultPrepareStackTrace writes it.
    //
    node_is_node_error: Value,
    //
    // The shared state of node:internal/errors once it has evaluated, else undefined: the
    // codes the other built-in modules make their coded errors from.
    //
    node_errors_state: Value,

    //
    // The process global's hooks, set by its module once it has loaded, and undefined
    // before: the function that runs its tick queue, the one that emits 'beforeExit' and the one
    // that emits 'exit' and gives the exit code, and the one that hears of a failed console write.
    //
    tick_hook: Value,
    before_exit_hook: Value,
    exit_hook: Value,
    write_failed_hook: Value,

    //
    // The process global's signal hook, set by its module once it has loaded and undefined
    // before: the event loop calls it once for each signal that arrived, with the signal
    // number as its one argument, and it emits the signal's event. It has a default so
    // the Runtime literal in realm.zig need not name it.
    //
    signal_hook: Value = value_module.undefined_value,

    //
    // The process global's uncaught hook, set by its module once it has loaded and undefined
    // before: the runtime calls it with an exception nothing caught, or the reason of a
    // rejection nothing handled, whether it came from a promise and that promise, and it
    // gives true when a listener or a capture callback took it, as node's
    // process._fatalException does. It has a default so the Runtime literal in realm.zig
    // need not name it.
    //
    uncaught_hook: Value = value_module.undefined_value,

    //
    // The function that gives deep equality the parts of a KeyObject or a CryptoKey, set where
    // node:crypto's classes are made and undefined before: a program with no such class has no key.
    //
    key_parts_hook: Value = value_module.undefined_value,

    //
    // node:buffer's Buffer, set once it is made and undefined before.
    //
    buffer_constructor: Value = value_module.undefined_value,

    //
    // The worker's fatal exception hook, which node:worker_threads sets in a Worker's process
    // and which is undefined elsewhere: when nothing took an uncaught exception, the runtime
    // calls it with the exception in place of writing it to standard error, and it sends the
    // exception to the parent, as node's workerOnGlobalUncaughtException does, before the
    // process exits with code 1.
    //
    fatal_exception_hook: Value = value_module.undefined_value,

    //
    // The worker modules the program was compiled with, an array of [specifier, module index,
    // file URL] arrays that node:internal/commonjs's registerWorkers fills from the worker
    // tables the compiler writes, and which node:worker_threads' Worker looks a filename up
    // in. Undefined until a module registers one.
    //
    worker_entries: Value = value_module.undefined_value,

    //
    // In a Worker's process, the descriptor of its channel to the parent, which the process
    // global takes from NODE_CHANNEL_FD and node:worker_threads opens; -1 elsewhere.
    //
    worker_channel_fd: i64 = -1,

    //
    // How many signal listeners the process global has, which it keeps up to date. The
    // event loop stays alive while this is above zero, as node's loop stays alive for a
    // signal handler, and caps its wait so a signal is delivered promptly. It has a
    // default so the Runtime literal in realm.zig need not name it.
    //
    signal_listeners: u32 = 0,

    //
    // Whether util.setTraceSigInt last asked for a trace when SIGINT arrives. jsn
    // keeps no call stack to print, so the flag is recorded and no trace is
    // written yet. It has a default so the Runtime literal in realm.zig need not
    // name it.
    //
    trace_sig_int: bool = false,

    //
    // The socket poll hook, set by node:net once it has loaded and undefined before:
    // the event loop calls it once a turn with the longest it may wait, in
    // milliseconds, or -1 to wait until a socket is ready. It polls the open
    // sockets and servers, runs what became ready and returns whether it ran
    // anything. It has a default so the Runtime literal in realm.zig need not
    // name it.
    //
    io_hook: Value = value_module.undefined_value,

    //
    // How many open sockets and listening servers keep the event loop alive, which
    // node:net keeps up to date as sockets and servers open, close, ref and unref.
    // It has a default so the Runtime literal in realm.zig need not name it.
    //
    io_referenced: u32 = 0,

    //
    // How many sockets and servers are open, whether they keep the event loop alive or not: the
    // loop polls them for as long as something keeps it going. It has a default so the Runtime
    // literal in realm.zig need not name it.
    //
    io_open: u32 = 0,

    //
    // The descriptors the event loop reads (descriptor-reads.zig). It has a default so the
    // Runtime literal in realm.zig need not name it.
    //
    descriptor_reads: std.ArrayList(*descriptor_reads.DescriptorRead) = .empty,

    //
    // The socket close hook, set by node:net when it loads: the event loop calls it in the
    // close phase, after the immediates, while io_closing is above zero, and it emits the
    // 'close' event of each socket destroyed since, as libuv calls a closed handle's close
    // callback in its close phase. It has a default so the Runtime literal in realm.zig need
    // not name it.
    //
    io_close_hook: Value = value_module.undefined_value,

    //
    // How many destroyed sockets wait for the close phase to emit their 'close', which keep
    // the event loop alive and keep the poll from waiting, as closing handles do in libuv.
    //
    io_closing: u32 = 0,

    //
    // The message port hook, set by node:internal/globals/messaging once it has
    // loaded and undefined before: the event loop calls it with 0 to start a pass
    // over the ports with messages waiting and 1 to deliver the next message of the
    // pass, then with 2 and 3 to do the same for the ports closing, and drains the
    // ticks and microtasks after each call that returned true, as node runs each
    // message and close callback through MakeCallback. It has a default so the
    // Runtime literal in realm.zig need not name it.
    //
    message_hook: Value = value_module.undefined_value,

    //
    // How many open message ports have messages to look at (node's uv_async_send),
    // how many open ones are referenced and keep the loop alive, and how many are
    // closing, which keep it alive until their close callbacks ran, as libuv's
    // closing handles do. node:internal/globals/messaging keeps them up to date.
    // They have defaults so the Runtime literal in realm.zig need not name them.
    //
    message_pending: u32 = 0,
    message_referenced: u32 = 0,
    message_closing: u32 = 0,

    //
    // The WeakSets standing in for the private symbols node keeps on an object:
    // untransferable_objects holds the objects marked with markAsUntransferable
    // (node's untransferable_object_private_symbol), and uncloneable_objects those
    // marked with markAsUncloneable (node's transfer_mode_private_symbol with
    // kCloneable cleared). node-shared.zig's marked_objects makes each the first time
    // it is needed; node:internal/buffer, node:internal/globals/messaging and
    // structuredClone all read the same ones, as every part of node sees the same
    // private symbol. They have defaults so the Runtime literal in realm.zig need not
    // name them.
    //
    untransferable_objects: Value = value_module.undefined_value,
    uncloneable_objects: Value = value_module.undefined_value,

    //
    // The tables builtins/call-sites.zig keeps for V8's stack trace API, made the first time an
    // error's call sites are captured: WeakMaps from an object to the array of its CallSites,
    // and from a CallSite to the array of its data, and CallSite.prototype.
    //
    error_call_sites: Value = value_module.undefined_value,
    call_site_data: Value = value_module.undefined_value,
    call_site_prototype: Value = value_module.undefined_value,

    //
    // The async context running now: a Map from AsyncLocalStorage instances to their
    // stores, or undefined for the empty context. async-context.zig captures and
    // restores it around timers, immediates, ticks, microtasks and promise reactions.
    //
    async_context: Value = value_module.undefined_value,

    //
    // The async id running now (1 for the main script), the id that triggered it, and
    // the resource it runs as, or undefined for the main script's resource object,
    // which node:async_hooks makes on first use.
    //
    async_execution_id: i64 = 1,
    async_trigger_id: i64 = 0,
    async_execution_resource: Value = value_module.undefined_value,

    //
    // The next async id a resource gets.
    //
    async_next_id: u64 = 2,

    //
    // The async hooks createHook made, as an array of hook records, or undefined
    // before node:async_hooks loads.
    //
    async_hooks: Value = value_module.undefined_value,

    //
    // How many async hooks are enabled now.
    //
    async_hooks_enabled: u64 = 0,

    //
    // Whether AsyncLocalStorage.enterWith has run, which turns on node's
    // async context tracking: from then on a microtask runs with its
    // resource's async id and gets before, after and destroy hooks, where
    // before that it runs with execution id 0 and no hooks, as node's does.
    //
    async_context_active: bool = false,

    //
    // The async ids whose destroy hooks are queued, as an array of numbers, or
    // undefined before the first one is queued. The event loop drains it after
    // the tick and microtask queues, as node calls destroy hooks.
    //
    async_destroy_queue: Value = value_module.undefined_value,

    //
    // The trigger id the next promise made gets instead of the execution id,
    // for a derived promise, which its source promise triggers, or 0 for none.
    //
    async_promise_trigger: i64 = 0,

    //
    // The promise hooks node:v8's promiseHooks sets, as V8's SetPromiseHooks keeps them: the
    // function called when a promise is made, with the promise and the promise it is
    // derived from, before and after a reaction or thenable job runs for a promise, and
    // when a promise settles, each with the promise; undefined for none.
    //
    promise_hook_init: Value = value_module.undefined_value,
    promise_hook_before: Value = value_module.undefined_value,
    promise_hook_after: Value = value_module.undefined_value,
    promise_hook_settled: Value = value_module.undefined_value,

    //
    // The promise the next promise made is derived from, which the init promise hook gets
    // as its parent: the promise `then` was called on, or the promise an await waits on;
    // undefined for none.
    //
    promise_hook_parent: Value = value_module.undefined_value,

    //
    // The function the collector calls before (true) and after (false) each collection,
    // which node:v8 sets once a GCProfiler starts, as V8's GC prologue and epilogue
    // callbacks; null for none.
    //
    gc_hook: ?*const fn (rt: *Runtime, before: bool) void = null,

    //
    // The AsyncResource class of node:async_hooks once that module loads, or
    // undefined before it. queueMicrotask makes its resource with it, as node
    // makes a Microtask AsyncResource.
    //
    async_resource_class: Value = value_module.undefined_value,

    //
    // The symbols node's internal async_hooks puts on resources and tick
    // objects, made on first use by async-context.zig, or undefined before.
    //
    async_id_symbol: Value = value_module.undefined_value,
    async_trigger_symbol: Value = value_module.undefined_value,
    async_context_frame_symbol: Value = value_module.undefined_value,
};

//
// Makes every value in the slice `values` points to a root until unroot_values is called for
// it. `values` is the address of the variable or field holding a slice of values in system
// memory that a native function keeps across code that may allocate, such as `&list.items` of
// a std.ArrayList(Value); the slice is read at each collection, so a list that grows or
// shrinks stays covered. The function calls unroot_values with `defer` before the variable
// goes out of scope.
//
pub fn root_values(rt: *Runtime, values: *const []Value) void {
    rt.rooted_values.append(system_allocator(rt), values) catch fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Stops treating the values `values` points to as roots. The slice rooted last is usually the
// one removed, but a slice is found by its address, so the order they are removed in does not
// matter.
//
pub fn unroot_values(rt: *Runtime, values: *const []Value) void {
    var index = rt.rooted_values.items.len;
    while (index > 0) {
        index -= 1;
        if (rt.rooted_values.items[index] == values) {
            _ = rt.rooted_values.orderedRemove(index);
            return;
        }
    }
    unreachable;
}

//
// Returns the std.mem.Allocator of the runtime's own tables.
//
pub fn system_allocator(rt: *Runtime) Allocator {
    assert(@intFromPtr(rt.system_memory.platform) == @intFromPtr(&rt.platform));
    return system_memory.allocator_of(&rt.system_memory);
}

//
// Writes a message and a line feed to standard error and ends the process with exit code 1. The
// runtime calls it when it runs out of memory, which leaves no way to go on.
//
pub fn fatal(rt: *Runtime, message: []const u8) noreturn {
    assert(message.len > 0);
    _ = platform_module.write_bytes(&rt.platform, .standard_error, message);
    _ = platform_module.write_bytes(&rt.platform, .standard_error, "\n");
    platform_module.exit_process(&rt.platform, 1);
}

//
// A built-in area: the code registry.zig installs with one install function, which makes some of
// the intrinsics and puts some names on the global object. An executable holds an area only when
// something it keeps reads one of the area's intrinsics or the program names one of its globals
// (docs/tree-shaking.md).
//
pub const Area = enum {
    fundamental,
    object,
    function,
    symbol,
    @"error",
    aggregate_error,
    iterator,
    array,
    disposable_stack,
    primitive,
    promise,
    timer,
    json,
    math,
    collections,
    regexp,
    date,
    proxy_reflect,
    typed_arrays,
    typed_array_methods,
    data_view,
    atomics,
    string_methods,
    number_methods,
    bigint_methods,
    global_functions,
    eval,
    intl,
    temporal,
    console,
    global_object,
};

//
// The start of the name of each area's install function in the runtime package: the area's name
// follows it. registry.zig exports the functions under these names, and intrinsic leaves an empty
// relocation to one in the code that reads the area's intrinsic.
//
pub const area_symbol_prefix = "jsn_area_";

//
// The name of the table that refers to every area's install function, which intrinsic_of's
// empty relocation names, so code that picks an intrinsic at run time keeps every area.
//
pub const all_areas_symbol = "jsn_area_all";

//
// The prefix of the symbols that name the area making a global's value, jsn_global_ and the
// global's name, which the linker keeps when a program names that global (docs/tree-shaking.md).
//
pub const global_symbol_prefix = "jsn_global_";

//
// Leaves, in the runtime package, an empty relocation to `area`'s install function in the
// function that calls it, so the linker keeps the area whenever it keeps the caller.
//
pub inline fn keep_area(comptime area: Area) void {
    if (comptime builtin.os.tag == .freestanding) {
        asm volatile (".reloc ., BFD_RELOC_NONE, " ++ area_symbol_prefix ++ @tagName(area));
    }
}

//
// Returns `text`, kept in the runtime package apart from the runtime's strings, for text that
// only labels output, such as a class name inspect prints: the linker keeps the built-in area or
// methods a string of the runtime names, and a label names nothing (docs/tree-shaking.md).
//
pub inline fn label(comptime text: []const u8) []const u8 {
    const Label = struct {
        const bytes: [text.len]u8 linksection(label_section) = text[0..text.len].*;
    };
    return &Label.bytes;
}

//
// The section of the labels.
//
const label_section = if (builtin.os.tag == .freestanding) ".rodata.jsn_label" else switch (builtin.object_format) {
    .macho => "__TEXT,__const",
    .coff => ".rdata",
    else => ".rodata",
};

//
// Returns an intrinsic named at compile time. In the runtime package (a freestanding build) it
// also leaves an empty relocation to the install function of the intrinsic's area in the function
// that calls it, so the linker keeps that area exactly when it keeps the caller.
//
pub inline fn intrinsic(rt: *const Runtime, comptime which: Intrinsic) Value {
    keep_area(area_of(which));
    return intrinsic_value(rt, which);
}

//
// Returns an intrinsic picked at run time. Its empty relocation names every area, so the linker
// keeps every area whenever it keeps the caller.
//
pub inline fn intrinsic_of(rt: *const Runtime, which: Intrinsic) Value {
    if (comptime builtin.os.tag == .freestanding) {
        asm volatile (".reloc ., BFD_RELOC_NONE, " ++ all_areas_symbol);
    }
    return intrinsic_value(rt, which);
}

//
// Returns an intrinsic picked at run time from the intrinsics of one area, `area`. Its empty
// relocation names that area alone, so the linker keeps just it.
//
pub inline fn intrinsic_in(rt: *const Runtime, comptime area: Area, which: Intrinsic) Value {
    keep_area(area);
    assert(area_of(which) == area);
    return intrinsic_value(rt, which);
}

//
// Returns an intrinsic, which its area has made.
//
pub fn intrinsic_value(rt: *const Runtime, which: Intrinsic) Value {
    const value = rt.intrinsics[@intFromEnum(which)];
    assert(value_module.is_object(value));
    return value;
}

//
// Returns an intrinsic, or undefined when its area is not in the executable, for code that only
// asks whether a value is that intrinsic and so does not need the area: a value of an area that
// is left out cannot exist.
//
pub fn intrinsic_if_present(rt: *const Runtime, which: Intrinsic) Value {
    return rt.intrinsics[@intFromEnum(which)];
}

//
// The area each intrinsic comes from, which registry.test.zig checks against the intrinsics each
// area's install function makes.
//
pub fn area_of(which: Intrinsic) Area {
    return switch (which) {
        .object_constructor => .object,
        .object_prototype_to_string => .object,
        .function_constructor => .function,
        .array_prototype => .array,
        .array_constructor => .array,
        .array_prototype_values => .array,
        .iterator_prototype => .iterator,
        .async_iterator_prototype => .iterator,
        .array_iterator_prototype => .iterator,
        .array_iterator_prototype_next => .iterator,
        .generator_function_prototype => .iterator,
        .generator_prototype => .iterator,
        .async_function_prototype => .iterator,
        .async_generator_function_prototype => .iterator,
        .async_generator_prototype => .iterator,
        .error_prototype => .@"error",
        .error_constructor => .@"error",
        .error_stack_getter => .@"error",
        .error_stack_header_getter => .@"error",
        .error_stack_setter => .@"error",
        .type_error_prototype => .@"error",
        .type_error_constructor => .@"error",
        .range_error_prototype => .@"error",
        .range_error_constructor => .@"error",
        .reference_error_prototype => .@"error",
        .reference_error_constructor => .@"error",
        .syntax_error_prototype => .@"error",
        .syntax_error_constructor => .@"error",
        .eval_error_prototype => .@"error",
        .eval_error_constructor => .@"error",
        .uri_error_prototype => .@"error",
        .uri_error_constructor => .@"error",
        .aggregate_error_prototype => .aggregate_error,
        .aggregate_error_constructor => .aggregate_error,
        .suppressed_error_prototype => .@"error",
        .suppressed_error_constructor => .@"error",
        .promise_prototype => .promise,
        .promise_constructor => .promise,
        .symbol_prototype => .symbol,
        .symbol_constructor => .symbol,
        .string_prototype => .primitive,
        .string_constructor => .primitive,
        .number_prototype => .primitive,
        .number_constructor => .primitive,
        .boolean_prototype => .primitive,
        .boolean_constructor => .primitive,
        .bigint_prototype => .primitive,
        .bigint_constructor => .primitive,
        .regexp_prototype => .regexp,
        .regexp_constructor => .regexp,
        .date_prototype => .date,
        .date_constructor => .date,
        .string_iterator_prototype => .iterator,
        .timeout_prototype => .timer,
        .immediate_prototype => .timer,
        .console_object => .console,
        .console_log => .console,
        .console_state => .console,
        .map_prototype => .collections,
        .map_constructor => .collections,
        .map_iterator_prototype => .collections,
        .set_prototype => .collections,
        .set_constructor => .collections,
        .set_iterator_prototype => .collections,
        .weak_map_prototype => .collections,
        .weak_map_constructor => .collections,
        .weak_set_prototype => .collections,
        .weak_set_constructor => .collections,
        .weak_ref_prototype => .collections,
        .weak_ref_constructor => .collections,
        .finalization_registry_prototype => .collections,
        .finalization_registry_constructor => .collections,
        .array_buffer_prototype => .typed_arrays,
        .shared_array_buffer_prototype => .typed_arrays,
        .iterator_constructor => .iterator,
        .iterator_helper_prototype => .iterator,
        .wrap_for_valid_iterator_prototype => .iterator,
        .data_view_prototype => .data_view,
        .typed_array_constructor => .typed_arrays,
        .typed_array_prototype => .typed_arrays,
        .int8_array_prototype => .typed_arrays,
        .uint8_array_prototype => .typed_arrays,
        .uint8_clamped_array_prototype => .typed_arrays,
        .int16_array_prototype => .typed_arrays,
        .uint16_array_prototype => .typed_arrays,
        .int32_array_prototype => .typed_arrays,
        .uint32_array_prototype => .typed_arrays,
        .float16_array_prototype => .typed_arrays,
        .float32_array_prototype => .typed_arrays,
        .float64_array_prototype => .typed_arrays,
        .big_int64_array_prototype => .typed_arrays,
        .big_uint64_array_prototype => .typed_arrays,
        .atomics_waiter_list => .atomics,
        .regexp_string_iterator_prototype => .regexp,
        .array_buffer_constructor => .typed_arrays,
        .shared_array_buffer_constructor => .typed_arrays,
        .regexp_prototype_exec => .regexp,
        .regexp_legacy_state => .regexp,
        .disposable_stack_prototype => .disposable_stack,
        .disposable_stack_constructor => .disposable_stack,
        .async_disposable_stack_prototype => .disposable_stack,
        .async_disposable_stack_constructor => .disposable_stack,
        .intl_collator_prototype => .intl,
        .intl_date_time_format_prototype => .intl,
        .intl_date_time_format_constructor => .intl,
        .intl_list_format_prototype => .intl,
        .intl_locale_prototype => .intl,
        .intl_number_format_prototype => .intl,
        .intl_number_format_constructor => .intl,
        .intl_plural_rules_prototype => .intl,
        .intl_relative_time_format_prototype => .intl,
        .intl_duration_format_prototype => .intl,
        .intl_display_names_prototype => .intl,
        .intl_segmenter_prototype => .intl,
        .intl_segments_prototype => .intl,
        .intl_segment_iterator_prototype => .intl,
        .temporal_duration_prototype => .temporal,
        .temporal_instant_prototype => .temporal,
        .temporal_plain_date_prototype => .temporal,
        .temporal_plain_time_prototype => .temporal,
        .temporal_plain_date_time_prototype => .temporal,
        .temporal_plain_year_month_prototype => .temporal,
        .temporal_plain_month_day_prototype => .temporal,
        .temporal_zoned_date_time_prototype => .temporal,
        else => .fundamental,
    };
}

//
// Returns the well-known symbol `which` for runtime code that looks a property up by it, which
// keeps the built-in methods keyed by that symbol wherever the linker keeps the calling code
// (docs/tree-shaking.md).
//
pub inline fn well_known_symbol(rt: *const Runtime, comptime which: WellKnownSymbol) Value {
    if (comptime builtin.os.tag == .freestanding) {
        asm volatile (".reloc ., BFD_RELOC_NONE, " ++ symbol_marker_prefix ++ symbol_name(which));
    }
    return well_known_symbol_value(rt, which);
}

//
// Returns a well-known symbol without keeping the methods keyed by it, for code that only defines
// a property keyed by it or hands it out, where a lookup by it names it. Code that looks a
// property up by a symbol it is given calls well_known_symbol for each.
//
pub fn well_known_symbol_value(rt: *const Runtime, which: WellKnownSymbol) Value {
    const value = rt.symbols[@intFromEnum(which)];
    assert(value_module.is_symbol(value));
    return value;
}

//
// The prefix of the exported markers of the well-known symbols, one for each, which the name of
// the symbol follows, as in jsn_symbol_iterator: the linker keeps the methods keyed by a symbol
// when it keeps its marker or the program names the symbol (docs/tree-shaking.md).
//
pub const symbol_marker_prefix = "jsn_symbol_";

//
// The name of the well-known symbol `which` after `Symbol.`, as in `asyncIterator`.
//
pub fn symbol_name(comptime which: WellKnownSymbol) []const u8 {
    comptime {
        const tag = @tagName(which);
        var text: []const u8 = "";
        var is_upper = false;
        for (tag) |character| {
            if (character == '_') {
                is_upper = true;
            } else if (is_upper) {
                text = text ++ &[_]u8{std.ascii.toUpper(character)};
                is_upper = false;
            } else {
                text = text ++ &[_]u8{character};
            }
        }
        const final = text[0..text.len].*;
        return &final;
    }
}

//
// The marker of the well-known symbol `which`, a node of its own in the runtime package.
//
fn SymbolMarker(comptime which: WellKnownSymbol) type {
    return struct {
        //
        // The symbol's number, in a section of its own, so no other marker or constant shares
        // its node.
        //
        pub const marker: u8 linksection(".rodata.jsn_symbol_marker." ++ symbol_name(which)) = @intFromEnum(which);
    };
}

//
// Exports the marker of each well-known symbol under symbol_marker_prefix and its name.
//
comptime {
    if (builtin.os.tag == .freestanding) {
        for (std.enums.values(WellKnownSymbol)) |which| {
            @export(&SymbolMarker(which).marker, .{ .name = symbol_marker_prefix ++ symbol_name(which) });
        }
    }
}

//
// Returns an interned common name.
//
pub fn name_value(rt: *const Runtime, which: Name) Value {
    const value = rt.names[@intFromEnum(which)];
    assert(value_module.is_string(value));
    return value;
}

//
// Stores a thrown value as the pending exception and returns the error that says one is
// pending.
//
pub fn throw_value(rt: *Runtime, thrown: Value) Thrown {
    assert(thrown != value_module.exception_value);
    assert(thrown != value_module.empty_value);
    rt.pending_exception = thrown;
    rt.pending_is_return = 0;
    return error.Thrown;
}

//
// Turns an internal result into the value an exported function returns: the value, or the
// exception marker when one was thrown.
//
pub fn result_of(result: Thrown!Value) Value {
    const value = result catch {
        return value_module.exception_value;
    };
    assert(value != value_module.exception_value);
    return value;
}

//
// Turns the value a compiled or native function returned into an internal result: the value,
// or error.Thrown for the exception marker.
//
pub fn checked(value: Value) Thrown!Value {
    if (value == value_module.exception_value) {
        return error.Thrown;
    }
    return value;
}

test {
    _ = @import("runtime-state.test.zig");
}

//
// node's lib/internal/abort_controller.js (v26.15.0) translated to Zig: AbortSignal and
// AbortController, abortSignal, runAbort, the composite signals of AbortSignal.any with the
// FinalizationRegistries and gcPersistentSignals that keep them, AbortSignal.timeout's weak
// timer, aborted, transferableAbortSignal, transferableAbortController and
// ClonedAbortSignal, each function in node's order with node's checks, errors and results.
// node:internal/globals/abort is this module: it puts AbortController and AbortSignal on the
// global object as node's bootstrap does.
//
// How the JavaScript maps here:
//
// - The symbols node keys a signal's fields by (kAborted, kReason, kComposite and the rest)
//   are made once in the state and set and read as properties, as node's are.
// - AbortSignal's #brand is the "brands" WeakMap and AbortController's #signal the
//   "controllerSignals" WeakMap, which only this file reaches; a read of #signal on an object
//   that is not a controller throws V8's private member TypeError.
// - SafeSet, SafeWeakRef and SafeFinalizationRegistry are the intrinsic classes, their
//   methods called directly, never looked up, as primordials are.
// - setTimeout and clearTimeout of node:timers are the global timer functions of timer.zig,
//   called directly.
//
// Departure: node's js_transferable.js lets structuredClone and postMessage transfer an
// AbortSignal through markTransferMode and the signal's [kTransfer], [kTransferList] and
// [kDeserialize] methods. jsn's structuredClone does not transfer JavaScript objects yet (an
// item of node-clone.zig in docs/faithful-port-audit.md), so markTransferMode, those three
// methods and ClonedAbortSignal.prototype[kDeserialize] are left out until node-clone.zig
// translates js_transferable.js. docs/abort.md explains the module.
//

const std = @import("std");
const collections = @import("collections.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const symbol_builtins = @import("symbol.zig");
const timer = @import("timer.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-internal-webidl.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// The symbols abort_controller.js makes, in node's order, each with its description.
//
const own_symbols = [_][]const u8{
    "kDontThrowSymbol", "kAborted",  "kReason",  "kCloneData",     "kTimeout",          "kMakeTransferable",
    "kComposite",       "kFollowing", "kWeakRef", "kSourceSignals", "kDependantSignals",
};

//
// What the module takes from node:internal/globals/event-target.
//
const event_target_names = [_][]const u8{
    "defineEventHandler", "EventTarget", "Event", "kEvents", "kTrustEvent", "kNewListener",
    "kRemoveListener", "kResistStopPropagation", "kWeakHandler",
};

//
// The coded errors of node:internal/errors' codes the module throws.
//
pub const error_codes = [_][]const u8{ "ERR_ILLEGAL_CONSTRUCTOR", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_THIS" };

//
// The other values the module reads from node:internal/errors, which in jsn also gives
// internal/validators and util.inspect.
//
pub const error_values = [_][]const u8{
    "isErrorStackTraceLimitWritable", "validateObject", "validateUint32", "kValidateObjectAllowObjects", "inspect",
};

//
// Runs the module: makes its state and classes, puts AbortController and AbortSignal on the
// global object, and fills the exports in abort_controller.js's module.exports order. The
// dependencies are node:internal/globals/dom-exception, node:internal/globals/event-target,
// node:internal/errors and node:events, in that order.
//
pub fn evaluate_abort(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    try create_classes(rt, state);
    const controller = try node_shared.state_get(rt, state, "AbortController");
    const signal = try node_shared.state_get(rt, state, "AbortSignal");
    node_shared.define_global(rt, "AbortController", controller, false);
    node_shared.define_global(rt, "AbortSignal", signal, false);
    const names = [_][]const u8{
        "AbortController", "AbortSignal", "ClonedAbortSignal", "abortSignal", "aborted",
        "transferableAbortSignal", "transferableAbortController",
    };
    for (names) |name| {
        try node_modules.set_export(rt, index, name, try node_shared.state_get(rt, state, name));
    }
}

//
// Makes the module state from the module's dependencies.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "DOMException", try node_modules.dependency_export(rt, index, 0, "DOMException"));
    for (event_target_names) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    const codes = try node_modules.dependency_export(rt, index, 2, "codes");
    for (error_codes) |name| {
        node_shared.state_set(rt, state, name, try u.get(rt, codes, name));
    }
    for (error_values) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 2, name));
    }
    const emitter = try node_modules.dependency_export(rt, index, 3, "EventEmitter");
    node_shared.state_set(rt, state, "kMaxEventTargetListeners", try u.get(rt, emitter, "kMaxEventTargetListeners"));
    try fill_state(rt, state);
    return state;
}

//
// Fills the part of the state that needs no module record: the symbols, kTrustedEventInit,
// EventTarget's own [kNewListener] and [kRemoveListener], the private-field WeakMaps, the
// three FinalizationRegistries and gcPersistentSignals. Tests that build the state by hand
// call this once the dependencies' values are in it.
//
pub fn fill_state(rt: *Runtime, state: Value) Thrown!void {
    for (own_symbols) |name| {
        node_shared.state_set(rt, state, name, symbol.create_symbol(rt, u.text(rt, name)));
    }
    try set_trusted_event_init(rt, state, try node_shared.state_get(rt, state, "kTrustEvent"));
    const target_prototype = try u.get(rt, try node_shared.state_get(rt, state, "EventTarget"), "prototype");
    node_shared.state_set(rt, state, "eventTargetNewListener", try object.get_property(rt, target_prototype, try node_shared.state_get(rt, state, "kNewListener")));
    node_shared.state_set(rt, state, "eventTargetRemoveListener", try object.get_property(rt, target_prototype, try node_shared.state_get(rt, state, "kRemoveListener")));
    node_shared.state_set(rt, state, "brands", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "controllerSignals", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "customInspectSymbol", symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom")));
    node_shared.state_set(rt, state, "clearTimeoutRegistry", try make_registry(rt, state, clear_timeout_cleanup));
    node_shared.state_set(rt, state, "dependantSignalsCleanupRegistry", try make_registry(rt, state, dependant_signals_cleanup));
    node_shared.state_set(rt, state, "gcPersistentSignals", try make_set(rt));
    node_shared.state_set(rt, state, "sourceSignalsCleanupRegistry", try make_registry(rt, state, source_signals_cleanup));
}

//
// Keeps kTrustedEventInit, ObjectFreeze({ [kTrustEvent]: true }), the options every abort
// event is made with, in the state.
//
pub fn set_trusted_event_init(rt: *Runtime, state: Value, trust_key: Value) Thrown!void {
    const init = object.create_plain_object(rt);
    _ = try object.create_data_property(rt, init, trust_key, true_value);
    _ = try object.set_integrity_level(rt, init, true);
    node_shared.state_set(rt, state, "kTrustedEventInit", init);
}

//
// Makes the module's classes and exported functions, keeping each in the state by name.
//
pub fn create_classes(rt: *Runtime, state: Value) Thrown!void {
    _ = try create_abort_signal_class(rt, state);
    node_shared.state_set(rt, state, "ClonedAbortSignal", node_shared.make_plain_function(rt, cloned_abort_signal, "ClonedAbortSignal", 0, state));
    _ = try create_abort_controller_class(rt, state);
    node_shared.state_set(rt, state, "abortSignal", node_shared.make_plain_function(rt, abort_signal_body, "abortSignal", 2, state));
    node_shared.state_set(rt, state, "transferableAbortSignal", node_shared.make_plain_function(rt, transferable_abort_signal, "transferableAbortSignal", 1, state));
    node_shared.state_set(rt, state, "transferableAbortController", node_shared.make_plain_function(rt, transferable_abort_controller, "transferableAbortController", 0, state));
    node_shared.state_set(rt, state, "aborted", node_shared.make_async_function(rt, aborted_body, "aborted", 2, state));
}

// ---------------------------------------------------------------------------------------
// Shorthands
// ---------------------------------------------------------------------------------------

//
// target[symbol], `target` converted to an object when it is a primitive.
//
pub fn sget(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    const object_target = if (value_module.is_object(target)) target else try conversions.to_object(rt, target);
    return object.get_property(rt, object_target, try node_shared.state_get(rt, state, name));
}

//
// target?.[symbol].
//
pub fn sget_optional(rt: *Runtime, state: Value, target: Value, name: []const u8) Thrown!Value {
    if (u.nullish(target)) return undefined_value;
    return sget(rt, state, target, name);
}

//
// target[symbol] = value.
//
pub fn sput(rt: *Runtime, state: Value, target: Value, name: []const u8, value: Value) Thrown!void {
    try object.set_property(rt, target, try node_shared.state_get(rt, state, name), value);
}

//
// Throws `new code(...arguments)` for one of the state's coded errors.
//
pub fn throw_code(rt: *Runtime, state: Value, code: []const u8, arguments: []const Value) Thrown {
    return node_shared.throw_node_error(rt, try node_shared.state_get(rt, state, code), arguments);
}

//
// new SafeSet().
//
pub fn make_set(rt: *Runtime) Thrown!Value {
    const class = runtime_state.intrinsic(rt, .set_constructor);
    return function.construct(rt, class, &.{}, class);
}

//
// The SafeSet method `body` called on `set`.
//
pub fn set_call(rt: *Runtime, comptime body: define.NativeBody, set: Value, arguments: []const Value) Thrown!Value {
    return node_shared.call_primordial(rt, body, set, arguments);
}

//
// set.size.
//
pub fn set_size(rt: *Runtime, set: Value) Thrown!f64 {
    return u.num(try set_call(rt, collections.set_size, set, &.{}));
}

//
// set?.size, the size of a SafeSet or undefined for an undefined set.
//
pub fn optional_set_size(rt: *Runtime, set: Value) Thrown!Value {
    if (u.nullish(set)) return undefined_value;
    return set_call(rt, collections.set_size, set, &.{});
}

//
// A live walk of a SafeSet, as `for (const value of set)` and set.forEach take one: an
// entry deleted before the walk reaches it is not visited.
//
pub const SetWalk = struct {
    //
    // The SafeSet's values iterator.
    //
    iterator: Value,

    //
    // Starts the walk.
    //
    pub fn init(rt: *Runtime, set: Value) Thrown!SetWalk {
        return .{ .iterator = try set_call(rt, collections.set_values, set, &.{}) };
    }

    //
    // The next value, or null at the end.
    //
    pub fn next(self: *SetWalk, rt: *Runtime) Thrown!?Value {
        const result = try node_shared.call_primordial(rt, collections.set_iterator_next, self.iterator, &.{});
        if (u.truthy(try u.get(rt, result, "done"))) return null;
        return try u.get(rt, result, "value");
    }
};

//
// new SafeWeakRef(target).
//
pub fn make_weak_ref(rt: *Runtime, target: Value) Thrown!Value {
    const class = runtime_state.intrinsic(rt, .weak_ref_constructor);
    return function.construct(rt, class, &.{target}, class);
}

//
// SafeWeakRef.prototype.deref called on `reference`.
//
pub fn deref(rt: *Runtime, reference: Value) Thrown!Value {
    return node_shared.call_primordial(rt, collections.weak_ref_deref, reference, &.{});
}

//
// new SafeFinalizationRegistry(cleanup), with the state in the cleanup's first slot.
//
pub fn make_registry(rt: *Runtime, state: Value, comptime cleanup: define.NativeBody) Thrown!Value {
    const callback = u.closure(rt, cleanup, "", 1, state, undefined_value);
    const class = runtime_state.intrinsic(rt, .finalization_registry_constructor);
    return function.construct(rt, class, &.{callback}, class);
}

//
// registry.register(target, held_value), on one of the state's registries.
//
pub fn register(rt: *Runtime, state: Value, registry_name: []const u8, target: Value, held_value: Value) Thrown!void {
    const registry = try node_shared.state_get(rt, state, registry_name);
    _ = try node_shared.call_primordial(rt, collections.registry_register, registry, &.{ target, held_value });
}

//
// gcPersistentSignals.add(signal) or .delete(signal).
//
pub fn persist(rt: *Runtime, state: Value, signal: Value, keep: bool) Thrown!void {
    const set = try node_shared.state_get(rt, state, "gcPersistentSignals");
    if (keep) {
        _ = try set_call(rt, collections.set_add, set, &.{signal});
    } else {
        _ = try set_call(rt, collections.set_delete, set, &.{signal});
    }
}

//
// new AbortSignal(kDontThrowSymbol, aborted, reason, transferable, composite).
//
pub fn new_signal(rt: *Runtime, state: Value, aborted: Value, reason: Value, transferable: Value, composite: Value) Thrown!Value {
    const class = try node_shared.state_get(rt, state, "AbortSignal");
    const token = try node_shared.state_get(rt, state, "kDontThrowSymbol");
    return function.construct(rt, class, &.{ token, aborted, reason, transferable, composite }, class);
}

//
// new DOMException(message, name).
//
pub fn dom_exception(rt: *Runtime, state: Value, message: []const u8, name: []const u8) Thrown!Value {
    const class = try node_shared.state_get(rt, state, "DOMException");
    return function.construct(rt, class, &.{ u.text(rt, message), u.text(rt, name) }, class);
}

// ---------------------------------------------------------------------------------------
// The FinalizationRegistry cleanups
// ---------------------------------------------------------------------------------------

//
// clearTimeoutRegistry's cleanup, (holder) => { if (holder.timeout !== undefined)
// clearTimeout(holder.timeout); }.
//
pub fn clear_timeout_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = argument(call, 0);
    if ((try u.get(rt, holder, "timeout")) != undefined_value) {
        _ = try node_shared.call_primordial(rt, timer.clear_timeout, undefined_value, &.{try u.get(rt, holder, "timeout")});
    }
    return undefined_value;
}

//
// dependantSignalsCleanupRegistry's cleanup, ({ sourceSignals, dependantSignalRef }): takes
// the collected composite's WeakRef out of the dependant signals of each source still alive.
//
pub fn dependant_signals_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held_value = argument(call, 0);
    const source_signals = try u.get(rt, held_value, "sourceSignals");
    const dependant_ref = try u.get(rt, held_value, "dependantSignalRef");
    var walk = try SetWalk.init(rt, source_signals);
    while (try walk.next(rt)) |source_ref| {
        const source = try deref(rt, source_ref);
        const dependants = try sget_optional(rt, state, source, "kDependantSignals");
        if (!u.nullish(dependants)) {
            _ = try set_call(rt, collections.set_delete, dependants, &.{dependant_ref});
        }
    }
    return undefined_value;
}

//
// sourceSignalsCleanupRegistry's cleanup, ({ sourceSignalRef, dependantSignals }): takes the
// collected source out of the source signals of each composite still alive, and a composite
// left with none out of gcPersistentSignals, as it will no longer abort.
//
pub fn source_signals_cleanup(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held_value = argument(call, 0);
    const source_ref = try u.get(rt, held_value, "sourceSignalRef");
    const dependants = try u.get(rt, held_value, "dependantSignals");
    var walk = try SetWalk.init(rt, dependants);
    while (try walk.next(rt)) |composed_ref| {
        const composed = try deref(rt, composed_ref);
        if (composed != undefined_value) {
            _ = try set_call(rt, collections.set_delete, try sget(rt, state, composed, "kSourceSignals"), &.{source_ref});
            if ((try set_size(rt, try sget(rt, state, composed, "kSourceSignals"))) == 0) {
                try persist(rt, state, composed, false);
            }
        }
    }
    return undefined_value;
}

// ---------------------------------------------------------------------------------------
// The module's functions
// ---------------------------------------------------------------------------------------

//
// getWeakRef(signal): signal[kWeakRef] ??= new SafeWeakRef(signal).
//
pub fn get_weak_ref(rt: *Runtime, state: Value, signal: Value) Thrown!Value {
    const held = try sget(rt, state, signal, "kWeakRef");
    if (!u.nullish(held)) return held;
    const made = try make_weak_ref(rt, signal);
    try sput(rt, state, signal, "kWeakRef", made);
    return made;
}

//
// customInspect(self, obj, depth, options): `self` itself below depth 0, otherwise
// `${self.constructor.name} ${inspect(obj, opts)}` with the depth one less, or null for null.
//
pub fn custom_inspect(rt: *Runtime, state: Value, self: Value, obj: Value, depth: Value, options: Value) Thrown!Value {
    if (try u.less(rt, depth, value_module.from_number(0))) {
        return self;
    }
    const given_depth = try u.get(rt, options, "depth");
    const overrides = u.plain(rt);
    if (given_depth == null_value) {
        try u.put(rt, overrides, "depth", null_value);
    } else {
        try u.put(rt, overrides, "depth", value_module.from_number(try conversions.to_number(rt, try u.get(rt, options, "depth")) - 1));
    }
    const object_constructor = runtime_state.intrinsic(rt, .object_constructor);
    const opts = try u.call(rt, object_constructor, "assign", &.{ u.plain(rt), options, overrides });
    const constructor = try object.get_property(rt, if (value_module.is_object(self)) self else try conversions.to_object(rt, self), runtime_state.name_value(rt, .constructor));
    // A template literal converts each substitution to a string before it evaluates the
    // next, so the name is a string before inspect runs.
    const name = try conversions.to_string(rt, try u.get(rt, constructor, "name"));
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const shown = try conversions.to_string(rt, try function.call(rt, inspect, undefined_value, &.{ obj, opts }));
    return u.concat(rt, &.{ name, u.text(rt, " "), shown });
}

//
// validateThisAbortSignal(obj): ERR_INVALID_THIS('AbortSignal') when obj?.[kAborted] is
// undefined.
//
pub fn validate_this_abort_signal(rt: *Runtime, state: Value, obj: Value) Thrown!void {
    if ((try sget_optional(rt, state, obj, "kAborted")) == undefined_value) {
        return throw_code(rt, state, "ERR_INVALID_THIS", &.{u.text(rt, "AbortSignal")});
    }
}

//
// refreshCompositeSignal(signal): aborts a composite signal whose source has aborted,
// dropping the sources that were collected.
//
pub fn refresh_composite_signal(rt: *Runtime, state: Value, signal: Value) Thrown!void {
    if (!u.truthy(try sget(rt, state, signal, "kComposite")) or
        u.truthy(try sget(rt, state, signal, "kAborted")) or
        !u.truthy(try optional_set_size(rt, try sget(rt, state, signal, "kSourceSignals"))))
    {
        return;
    }
    var walk = try SetWalk.init(rt, try sget(rt, state, signal, "kSourceSignals"));
    while (try walk.next(rt)) |source_ref| {
        const source = try deref(rt, source_ref);
        if (source == undefined_value) {
            _ = try set_call(rt, collections.set_delete, try sget(rt, state, signal, "kSourceSignals"), &.{source_ref});
            continue;
        }
        if (u.truthy(try sget(rt, state, source, "kAborted"))) {
            try abort_signal(rt, state, signal, try sget(rt, state, source, "kReason"));
            return;
        }
    }
}

//
// followCompositeSignal(signal): registers a composite signal with the dependant cleanup, and
// adds its WeakRef to the dependant signals of each live source, aborting it at once when a
// source has aborted.
//
pub fn follow_composite_signal(rt: *Runtime, state: Value, signal: Value) Thrown!void {
    if (u.truthy(try sget(rt, state, signal, "kFollowing")) or
        u.truthy(try sget(rt, state, signal, "kAborted")) or
        !u.truthy(try optional_set_size(rt, try sget(rt, state, signal, "kSourceSignals"))))
    {
        return;
    }
    const result_ref = try get_weak_ref(rt, state, signal);
    const source_signals = try sget(rt, state, signal, "kSourceSignals");
    const held_value = u.plain(rt);
    try u.put(rt, held_value, "sourceSignals", source_signals);
    try u.put(rt, held_value, "dependantSignalRef", result_ref);
    try register(rt, state, "dependantSignalsCleanupRegistry", signal, held_value);
    var walk = try SetWalk.init(rt, source_signals);
    while (try walk.next(rt)) |source_ref| {
        const source = try deref(rt, source_ref);
        if (source == undefined_value) {
            _ = try set_call(rt, collections.set_delete, source_signals, &.{source_ref});
            continue;
        }
        if (u.truthy(try sget(rt, state, source, "kAborted"))) {
            try abort_signal(rt, state, signal, try sget(rt, state, source, "kReason"));
            return;
        }
        var dependants = try sget(rt, state, source, "kDependantSignals");
        if (dependants == undefined_value) {
            dependants = try make_set(rt);
            try sput(rt, state, source, "kDependantSignals", dependants);
            const source_held = u.plain(rt);
            try u.put(rt, source_held, "sourceSignalRef", source_ref);
            try u.put(rt, source_held, "dependantSignals", dependants);
            try register(rt, state, "sourceSignalsCleanupRegistry", source, source_held);
        }
        _ = try set_call(rt, collections.set_add, dependants, &.{result_ref});
    }
    try sput(rt, state, signal, "kFollowing", true_value);
}

//
// setWeakAbortSignalTimeout(weakRef, delay): an unreferenced timer that aborts the signal
// with a TimeoutError if it is still alive, held in a holder the clear-timeout registry gets.
//
pub fn set_weak_abort_signal_timeout(rt: *Runtime, state: Value, weak_ref: Value, delay: Value) Thrown!Value {
    const holder = u.plain(rt);
    try u.put(rt, holder, "timeout", undefined_value);
    const frame = u.plain(rt);
    try u.put(rt, frame, "holder", holder);
    try u.put(rt, frame, "weakRef", weak_ref);
    const callback = u.closure(rt, weak_timeout_fired, "", 0, state, frame);
    try u.put(rt, holder, "timeout", try node_shared.call_primordial(rt, timer.set_timeout, undefined_value, &.{ callback, delay }));
    _ = try u.call(rt, try u.get(rt, holder, "timeout"), "unref", &.{});
    return holder;
}

//
// The timer of setWeakAbortSignalTimeout: empties the holder and aborts the signal, still
// alive, with "The operation was aborted due to timeout".
//
pub fn weak_timeout_fired(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const frame = u.context_of(call);
    try u.put(rt, try u.get(rt, frame, "holder"), "timeout", undefined_value);
    const signal = try deref(rt, try u.get(rt, frame, "weakRef"));
    if (signal != undefined_value) {
        try persist(rt, state, signal, false);
        try abort_signal(rt, state, signal, try dom_exception(rt, state, "The operation was aborted due to timeout", "TimeoutError"));
    }
    return undefined_value;
}

//
// createDefaultAbortReason(): an AbortError DOMException made with Error.stackTraceLimit at
// 0, so it captures no stack, when the limit can be set.
//
pub fn create_default_abort_reason(rt: *Runtime, state: Value) Thrown!Value {
    const writable = try function.call(rt, try node_shared.state_get(rt, state, "isErrorStackTraceLimitWritable"), undefined_value, &.{});
    if (!u.truthy(writable)) {
        return dom_exception(rt, state, "This operation was aborted", "AbortError");
    }
    const error_class = try u.global(rt, "Error");
    const limit = try u.get(rt, error_class, "stackTraceLimit");
    try u.put(rt, error_class, "stackTraceLimit", value_module.from_number(0));
    const reason = try dom_exception(rt, state, "This operation was aborted", "AbortError");
    try u.put(rt, error_class, "stackTraceLimit", limit);
    return reason;
}

//
// abortSignal(signal, reason) of the DOM spec: marks the signal aborted with `reason`, marks
// each live dependent signal not yet aborted, runs the abort steps for the signal and then
// for each dependent, and lets go of them in gcPersistentSignals.
//
pub fn abort_signal(rt: *Runtime, state: Value, signal: Value, reason: Value) Thrown!void {
    if (u.truthy(try sget(rt, state, signal, "kAborted"))) return;
    try sput(rt, state, signal, "kAborted", true_value);
    try sput(rt, state, signal, "kReason", reason);
    var to_abort = undefined_value;
    const dependants = try sget(rt, state, signal, "kDependantSignals");
    if (dependants != undefined_value and (try set_size(rt, dependants)) > 0) {
        to_abort = u.array(rt);
        _ = try object.set_prototype_of(rt, to_abort, null_value);
        var walk = try SetWalk.init(rt, dependants);
        while (try walk.next(rt)) |dependent_ref| {
            const dependent = try deref(rt, dependent_ref);
            if (u.truthy(dependent) and !u.truthy(try sget(rt, state, dependent, "kAborted"))) {
                try sput(rt, state, dependent, "kReason", reason);
                try sput(rt, state, dependent, "kAborted", true_value);
                try u.push(rt, to_abort, dependent);
            }
        }
    }
    try run_abort(rt, state, signal);
    if (to_abort != undefined_value) {
        const length = try u.length_of(rt, to_abort);
        var position: u64 = 0;
        while (position < length) : (position += 1) {
            const dependent = try u.at(rt, to_abort, position);
            try run_abort(rt, state, dependent);
            try persist(rt, state, dependent, false);
        }
    }
    try persist(rt, state, signal, false);
    if (u.truthy(try sget(rt, state, signal, "kComposite")) and u.truthy(try sget(rt, state, signal, "kSourceSignals"))) {
        var walk = try SetWalk.init(rt, try sget(rt, state, signal, "kSourceSignals"));
        while (try walk.next(rt)) |source_ref| {
            const source = try deref(rt, source_ref);
            if (u.truthy(source)) {
                try persist(rt, state, source, false);
            }
        }
    }
}

//
// The exported abortSignal(signal, reason).
//
pub fn abort_signal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    try abort_signal(rt, node_shared.state_of(call), argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, undefined_value);
}

//
// runAbort(signal): dispatches a trusted abort event, skipped when the signal has no abort
// listener, since firing it then has no observable effect.
//
pub fn run_abort(rt: *Runtime, state: Value, signal: Value) Thrown!void {
    const events = try sget(rt, state, signal, "kEvents");
    const root = if (u.nullish(events)) undefined_value else try u.call(rt, events, "get", &.{u.text(rt, "abort")});
    if (root == undefined_value or (try u.get(rt, root, "next")) == undefined_value) {
        return;
    }
    const event_class = try node_shared.state_get(rt, state, "Event");
    const event = try function.construct(rt, event_class, &.{ u.text(rt, "abort"), try node_shared.state_get(rt, state, "kTrustedEventInit") }, event_class);
    _ = try u.call(rt, signal, "dispatchEvent", &.{event});
}

// ---------------------------------------------------------------------------------------
// AbortSignal
// ---------------------------------------------------------------------------------------

//
// Makes the AbortSignal class, extending EventTarget: the members in node's class body
// order, aborted made enumerable, Symbol.toStringTag, onabort from defineEventHandler, and
// the static abort, timeout and any.
//
pub fn create_abort_signal_class(rt: *Runtime, state: Value) Thrown!Value {
    const target = try node_shared.state_get(rt, state, "EventTarget");
    const prototype = object.create_object(rt, try u.get(rt, target, "prototype"));
    const class = node_shared.create_class(rt, construct_abort_signal, "AbortSignal", 0, prototype, target, state);
    node_shared.state_set(rt, state, "AbortSignal", class);
    node_shared.define_accessor_on(rt, prototype, "aborted", aborted_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "reason", reason_getter, null, state, false);
    node_shared.define_kept_method(rt, prototype, "throwIfAborted", throw_if_aborted, 0, state, false, @src());
    try define_symbol_method(rt, state, prototype, "customInspectSymbol", signal_inspect, 2);
    try define_symbol_method(rt, state, prototype, "kNewListener", signal_new_listener, 7);
    try define_symbol_method(rt, state, prototype, "kRemoveListener", signal_remove_listener, 4);
    node_shared.define_tag(rt, prototype, "AbortSignal");
    _ = try function.call(rt, try node_shared.state_get(rt, state, "defineEventHandler"), undefined_value, &.{ prototype, u.text(rt, "abort") });
    node_shared.define_kept_method(rt, class, "abort", abort_static, 0, state, false, @src());
    node_shared.define_kept_method(rt, class, "timeout", timeout_static, 1, state, false, @src());
    node_shared.define_kept_method(rt, class, "any", any_static, 1, state, false, @src());
    return class;
}

//
// A method keyed by one of the state's symbols, not enumerable, named "[description]".
//
pub fn define_symbol_method(rt: *Runtime, state: Value, target: Value, name: []const u8, comptime body: define.NativeBody, length: u32) Thrown!void {
    const symbol_key = try node_shared.state_get(rt, state, name);
    const made = define.create_function(rt, body, define.symbol_function_name(rt, symbol_key, ""), length);
    define.slots_of(made)[0] = state;
    object.define_property_with_attributes(rt, target, symbol_key, made, attribute.writable | attribute.configurable);
}

//
// new AbortSignal(dontThrowSymbol, aborted = false, reason, transferable = false, composite =
// false): ERR_ILLEGAL_CONSTRUCTOR without the module's token, then super(), the #brand, and
// the fields a signal starts with.
//
pub fn construct_abort_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortSignal");
    const state = node_shared.state_of(call);
    if (argument(call, 0) != try node_shared.state_get(rt, state, "kDontThrowSymbol")) {
        return throw_code(rt, state, "ERR_ILLEGAL_CONSTRUCTOR", &.{});
    }
    const aborted = if (argument(call, 1) == undefined_value) false_value else argument(call, 1);
    const reason = argument(call, 2);
    const composite = if (argument(call, 4) == undefined_value) false_value else argument(call, 4);
    const made = try function.construct(rt, try node_shared.state_get(rt, state, "EventTarget"), &.{}, call.new_target);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "brands"), "set", &.{ made, true_value });
    try sput(rt, state, made, "kMaxEventTargetListeners", value_module.from_number(0));
    try sput(rt, state, made, "kAborted", aborted);
    try sput(rt, state, made, "kReason", reason);
    try sput(rt, state, made, "kComposite", composite);
    try sput(rt, state, made, "kWeakRef", undefined_value);
    try sput(rt, state, made, "kDependantSignals", undefined_value);
    if (u.truthy(composite)) {
        try sput(rt, state, made, "kTimeout", false_value);
        try sput(rt, state, made, "kFollowing", false_value);
        try sput(rt, state, made, "kSourceSignals", undefined_value);
    }
    // transferable: markTransferMode(this, false, true), left out with js_transferable.js,
    // as the file's header says.
    return made;
}

//
// converters.AbortSignal's brand check: typeof value === 'object' && value !== null &&
// #brand in value.
//
pub fn has_brand(rt: *Runtime, state: Value, value: Value) Thrown!bool {
    if (!value_module.is_object(value) or node_shared.is_function_value(rt, value)) return false;
    return u.truthy(try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "brands"), "has", &.{value}));
}

//
// converters.AbortSignal(V, options).
//
pub fn convert_abort_signal(rt: *Runtime, state: Value, value: Value, options: webidl.ConversionOptions) Thrown!Value {
    return webidl.interface(rt, value, try has_brand(rt, state, value), "AbortSignal", options);
}

//
// get aborted(): !!this[kAborted] after the check and refreshCompositeSignal.
//
pub fn aborted_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_this_abort_signal(rt, state, call.this);
    try refresh_composite_signal(rt, state, call.this);
    return u.boolean(u.truthy(try sget(rt, state, call.this, "kAborted")));
}

//
// get reason(): this[kReason] after the check and refreshCompositeSignal.
//
pub fn reason_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_this_abort_signal(rt, state, call.this);
    try refresh_composite_signal(rt, state, call.this);
    return sget(rt, state, call.this, "kReason");
}

//
// throwIfAborted(): throws this[kReason] when the signal has aborted.
//
pub fn throw_if_aborted(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try validate_this_abort_signal(rt, state, call.this);
    try refresh_composite_signal(rt, state, call.this);
    if (u.truthy(try sget(rt, state, call.this, "kAborted"))) {
        return u.throw_value(rt, try sget(rt, state, call.this, "kReason"));
    }
    return undefined_value;
}

//
// [customInspectSymbol](depth, options): customInspect(this, { aborted: this.aborted }, ...).
//
pub fn signal_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const shown = u.plain(rt);
    try u.put(rt, shown, "aborted", try u.get(rt, call.this, "aborted"));
    return custom_inspect(rt, state, call.this, shown, argument(call, 0), argument(call, 1));
}

//
// this[kTimeout] || (this[kComposite] && this[kSourceSignals]?.size), the guard of the two
// listener hooks.
//
pub fn is_timeout_or_non_empty_composite(rt: *Runtime, state: Value, this: Value) Thrown!bool {
    if (u.truthy(try sget(rt, state, this, "kTimeout"))) return true;
    if (!u.truthy(try sget(rt, state, this, "kComposite"))) return false;
    return u.truthy(try optional_set_size(rt, try sget(rt, state, this, "kSourceSignals")));
}

//
// [kNewListener](size, type, listener, once, capture, passive, weak): EventTarget's own, then
// following a composite signal at its first abort listener, and keeping a timeout or
// non-empty composite signal alive while its first strong abort listener is on.
//
pub fn signal_new_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var given: [7]Value = undefined;
    for (&given, 0..) |*slot, position| slot.* = argument(call, position);
    _ = try function.call(rt, try node_shared.state_get(rt, state, "eventTargetNewListener"), this, &given);
    const size = given[0];
    const is_abort = u.is_text(rt, given[1], "abort");
    const is_one = value_module.is_number(size) and value_module.to_number_unchecked(size) == 1;
    if (u.truthy(try sget(rt, state, this, "kComposite")) and is_abort and !u.truthy(try u.get(rt, this, "aborted")) and is_one) {
        try follow_composite_signal(rt, state, this);
    }
    if (try is_timeout_or_non_empty_composite(rt, state, this) and is_abort and !u.truthy(try u.get(rt, this, "aborted")) and !u.truthy(given[6]) and is_one) {
        try persist(rt, state, this, true);
    }
    return undefined_value;
}

//
// [kRemoveListener](size, type, listener, capture): EventTarget's own, then letting a timeout
// or non-empty composite signal go once its last abort listener is off.
//
pub fn signal_remove_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const this = call.this;
    var given: [4]Value = undefined;
    for (&given, 0..) |*slot, position| slot.* = argument(call, position);
    _ = try function.call(rt, try node_shared.state_get(rt, state, "eventTargetRemoveListener"), this, &given);
    const size = given[0];
    const is_zero = value_module.is_number(size) and value_module.to_number_unchecked(size) == 0;
    if (try is_timeout_or_non_empty_composite(rt, state, this) and u.is_text(rt, given[1], "abort") and is_zero) {
        try persist(rt, state, this, false);
    }
    return undefined_value;
}

//
// static abort(reason = createDefaultAbortReason()): an aborted signal.
//
pub fn abort_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var reason = argument(call, 0);
    if (reason == undefined_value) reason = try create_default_abort_reason(rt, state);
    return new_signal(rt, state, true_value, reason, undefined_value, undefined_value);
}

//
// static timeout(delay): a signal that aborts with a TimeoutError after `delay`
// milliseconds, on an unreferenced timer that the clear-timeout registry clears if the
// signal is collected first.
//
pub fn timeout_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const delay = argument(call, 0);
    _ = try function.call(rt, try node_shared.state_get(rt, state, "validateUint32"), undefined_value, &.{ delay, u.text(rt, "delay"), false_value });
    const signal = try new_signal(rt, state, undefined_value, undefined_value, undefined_value, undefined_value);
    try sput(rt, state, signal, "kTimeout", true_value);
    const holder = try set_weak_abort_signal_timeout(rt, state, try get_weak_ref(rt, state, signal), delay);
    try register(rt, state, "clearTimeoutRegistry", signal, holder);
    return signal;
}

//
// The element converter of converters['sequence<AbortSignal>'].
//
fn convert_element(rt: *Runtime, state: Value, value: Value, options: webidl.ConversionOptions) Thrown!Value {
    return convert_abort_signal(rt, state, value, options);
}

//
// static any(signals): a composite signal following every source of `signals`, composite
// sources flattened to their own sources, aborted at once when one already has, and marked
// a timeout signal when a source was one.
//
pub fn any_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const signals = try webidl.sequence(rt, argument(call, 0), .{ .context = "signals" }, state, convert_element);
    const result = try new_signal(rt, state, false_value, undefined_value, false_value, true_value);
    const length = try u.length_of(rt, signals);
    if (length == 0) {
        return result;
    }
    try sput(rt, state, result, "kSourceSignals", try make_set(rt));
    var has_timeout_signals = false;
    var position: u64 = 0;
    while (position < length) : (position += 1) {
        const signal = try u.at(rt, signals, position);
        if (u.truthy(try sget(rt, state, signal, "kTimeout"))) {
            has_timeout_signals = true;
            try persist(rt, state, signal, true);
        }
        try refresh_composite_signal(rt, state, signal);
        if (u.truthy(try sget(rt, state, signal, "kAborted"))) {
            try abort_signal(rt, state, result, try sget(rt, state, signal, "kReason"));
            return result;
        }
        if (!u.truthy(try sget(rt, state, signal, "kComposite"))) {
            _ = try set_call(rt, collections.set_add, try sget(rt, state, result, "kSourceSignals"), &.{try get_weak_ref(rt, state, signal)});
        } else if (!u.truthy(try sget(rt, state, signal, "kSourceSignals"))) {
            continue;
        } else {
            var walk = try SetWalk.init(rt, try sget(rt, state, signal, "kSourceSignals"));
            while (try walk.next(rt)) |source_ref| {
                const source = try deref(rt, source_ref);
                if (!u.truthy(source)) continue;
                // node asserts here that a composite's source is never itself composite.
                assert(!u.truthy(try sget(rt, state, source, "kComposite")));
                if (u.truthy(try sget(rt, state, source, "kAborted"))) {
                    try abort_signal(rt, state, result, try sget(rt, state, source, "kReason"));
                    return result;
                }
                const sources = try sget(rt, state, result, "kSourceSignals");
                if (u.truthy(try set_call(rt, collections.set_has, sources, &.{source_ref}))) continue;
                _ = try set_call(rt, collections.set_add, sources, &.{source_ref});
            }
        }
    }
    if (has_timeout_signals and (try set_size(rt, try sget(rt, state, result, "kSourceSignals"))) > 0) {
        try sput(rt, state, result, "kTimeout", true_value);
    }
    try follow_composite_signal(rt, state, result);
    return result;
}

//
// function ClonedAbortSignal(): new AbortSignal(kDontThrowSymbol, false, undefined, true).
//
pub fn cloned_abort_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const signal = try new_signal(rt, node_shared.state_of(call), false_value, undefined_value, true_value, undefined_value);
    return node_shared.finish_construct(made, signal);
}

// ---------------------------------------------------------------------------------------
// AbortController
// ---------------------------------------------------------------------------------------

//
// Makes the AbortController class: the #signal field, the signal getter, abort and the
// custom inspect method, signal and abort made enumerable, Symbol.toStringTag, and the
// static [kMakeTransferable].
//
pub fn create_abort_controller_class(rt: *Runtime, state: Value) Thrown!Value {
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_abort_controller, "AbortController", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "AbortController", class);
    node_shared.define_accessor_on(rt, prototype, "signal", signal_getter, null, state, true);
    node_shared.define_kept_method(rt, prototype, "abort", controller_abort, 0, state, true, @src());
    try define_symbol_method(rt, state, prototype, "customInspectSymbol", controller_inspect, 2);
    node_shared.define_tag(rt, prototype, "AbortController");
    try define_symbol_method(rt, state, class, "kMakeTransferable", make_transferable, 0);
    return class;
}

//
// new AbortController(): the instance with its #signal field, undefined.
//
pub fn construct_abort_controller(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AbortController");
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "AbortController");
    const made = object.create_object(rt, try node_shared.prototype_from_new_target(rt, call, try u.get(rt, class, "prototype")));
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "controllerSignals"), "set", &.{ made, undefined_value });
    return made;
}

//
// this.#signal ??= new AbortSignal(kDontThrowSymbol), with V8's TypeError for an object that
// has no #signal.
//
pub fn controller_signal(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const signals = try node_shared.state_get(rt, state, "controllerSignals");
    if (!value_module.is_object(this) or !u.truthy(try node_shared.call_weak_map(rt, signals, "has", &.{this}))) {
        return errors.throw_type_error(rt, "Cannot read private member #signal from an object whose class did not declare it");
    }
    const held = try node_shared.call_weak_map(rt, signals, "get", &.{this});
    if (!u.nullish(held)) return held;
    const made = try new_signal(rt, state, undefined_value, undefined_value, undefined_value, undefined_value);
    _ = try node_shared.call_weak_map(rt, signals, "set", &.{ this, made });
    return made;
}

//
// get signal().
//
pub fn signal_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return controller_signal(rt, node_shared.state_of(call), call.this);
}

//
// abort(reason = createDefaultAbortReason()): abortSignal(this.#signal ??= ..., reason), the
// default reason made before the field is read.
//
pub fn controller_abort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var reason = argument(call, 0);
    if (reason == undefined_value) reason = try create_default_abort_reason(rt, state);
    try abort_signal(rt, state, try controller_signal(rt, state, call.this), reason);
    return undefined_value;
}

//
// [customInspectSymbol](depth, options): customInspect(this, { signal: this.signal }, ...).
//
pub fn controller_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const shown = u.plain(rt);
    try u.put(rt, shown, "signal", try u.get(rt, call.this, "signal"));
    return custom_inspect(rt, state, call.this, shown, argument(call, 0), argument(call, 1));
}

//
// static [kMakeTransferable](): a controller whose #signal is made transferable.
//
pub fn make_transferable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "AbortController");
    const controller = try function.construct(rt, class, &.{}, class);
    const signal = try new_signal(rt, state, false_value, undefined_value, true_value, undefined_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "controllerSignals"), "set", &.{ controller, signal });
    return controller;
}

// ---------------------------------------------------------------------------------------
// The exported helpers
// ---------------------------------------------------------------------------------------

//
// transferableAbortSignal(signal): ERR_INVALID_ARG_TYPE unless signal?.[kAborted] is defined,
// then the signal. markTransferMode is left out with js_transferable.js.
//
pub fn transferable_abort_signal(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const signal = argument(call, 0);
    if ((try sget_optional(rt, state, signal, "kAborted")) == undefined_value) {
        return throw_code(rt, state, "ERR_INVALID_ARG_TYPE", &.{ u.text(rt, "signal"), u.text(rt, "AbortSignal"), signal });
    }
    return node_shared.finish_construct(made, signal);
}

//
// transferableAbortController(): AbortController[kMakeTransferable]().
//
pub fn transferable_abort_controller(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const class = try node_shared.state_get(rt, state, "AbortController");
    const result = try function.call(rt, try object.get_property(rt, class, try node_shared.state_get(rt, state, "kMakeTransferable")), class, &.{});
    return node_shared.finish_construct(made, result);
}

//
// async function aborted(signal, resource): a promise for the body's result, rejected with
// what it throws.
//
pub fn aborted_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const frame = try u.make_frame(rt);
    if (aborted_inner(rt, state, argument(call, 0), argument(call, 1))) |result| {
        try u.async_return(rt, frame, result);
    } else |_| {
        try u.async_throw(rt, frame);
    }
    return u.get(rt, frame, "promise");
}

//
// The body of aborted: converts the signal, validates the resource, and gives a resolved
// promise for an aborted signal, or the promise of PromiseWithResolvers that its abort
// listener, weak on the resource, once and resisting stopImmediatePropagation, resolves.
//
pub fn aborted_inner(rt: *Runtime, state: Value, signal: Value, resource: Value) Thrown!Value {
    _ = try convert_abort_signal(rt, state, signal, .{ .context = "signal" });
    _ = try function.call(rt, try node_shared.state_get(rt, state, "validateObject"), undefined_value, &.{ resource, u.text(rt, "resource"), try node_shared.state_get(rt, state, "kValidateObjectAllowObjects") });
    if (u.truthy(try u.get(rt, signal, "aborted"))) {
        return u.resolved(rt, undefined_value);
    }
    // const { promise, resolve } = PromiseWithResolvers();
    const made = promise.create_intrinsic_promise(rt);
    const resolve = promise.create_resolving_functions(rt, made)[0];
    const opts = object.create_object(rt, null_value);
    try sput(rt, state, opts, "kWeakHandler", resource);
    try u.put(rt, opts, "once", true_value);
    try sput(rt, state, opts, "kResistStopPropagation", true_value);
    _ = try u.call(rt, signal, "addEventListener", &.{ u.text(rt, "abort"), resolve, opts });
    return made;
}

test {
    _ = @import("node-abort.test.zig");
}

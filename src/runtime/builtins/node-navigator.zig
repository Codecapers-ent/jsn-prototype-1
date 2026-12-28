//
// Implements node:internal/globals/navigator in Zig: the Navigator class and the navigator
// global, following lib/internal/navigator.js from Node v26.15.0, and the Web Locks API that
// navigator.locks gives, the Lock and LockManager classes of lib/internal/locks.js with the
// lock queue of src/node_locks.cc. A program has one thread, so the lock manager holds the
// locks of one environment: the queue, the grants, stealing and ifAvailable follow node's
// ProcessQueue step by step, and the locks.request.* diagnostics channels get the same
// messages. node-modules.zig evaluates the module by calling evaluate_navigator here.
// docs/node-modules.md explains how native modules work and where this one departs from
// node.
//

const std = @import("std");
const builtin = @import("builtin");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const intl = @import("intl.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The names of the diagnostics channels a lock request publishes on, and the keys the
// shared state keeps each channel under.
//
const channel_names = [_][2][]const u8{
    .{ "startChannel", "locks.request.start" },
    .{ "grantChannel", "locks.request.grant" },
    .{ "missChannel", "locks.request.miss" },
    .{ "endChannel", "locks.request.end" },
};

//
// Defines the Navigator global, writable, not enumerable and configurable, and the
// navigator global, an enumerable and configurable accessor with a getter and no setter, as
// node gives them, and fills the module's exports. The dependencies are
// node:internal/errors, node:internal/globals/dom-exception and node:diagnostics_channel,
// in that order.
//
pub fn evaluate_navigator(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const lock_class = create_lock_class(rt, state);
    node_shared.state_set(rt, state, "Lock", lock_class);
    const manager_class = create_lock_manager_class(rt, state);
    node_shared.state_set(rt, state, "LockManager", manager_class);
    const manager_token = try node_shared.state_get(rt, state, "kConstructLockManager");
    const locks = try function.construct(rt, manager_class, &.{manager_token}, manager_class);
    node_shared.state_set(rt, state, "locks", locks);
    const navigator_class = create_navigator_class(rt, state);
    node_shared.state_set(rt, state, "Navigator", navigator_class);
    const navigator_token = try node_shared.state_get(rt, state, "kInitialize");
    const navigator = try function.construct(
        rt,
        navigator_class,
        &.{navigator_token},
        navigator_class,
    );
    node_shared.state_set(rt, state, "navigator", navigator);
    node_shared.define_global(rt, "Navigator", navigator_class, false);
    const global = runtime_state.intrinsic(rt, .global_object);
    node_shared.define_accessor_on(rt, global, "navigator", navigator_global, null, state, true);
    try node_modules.set_export(rt, index, "Navigator", navigator_class);
    try node_modules.set_export(rt, index, "navigator", navigator);
    try node_modules.set_export(rt, index, "Lock", lock_class);
    try node_modules.set_export(rt, index, "LockManager", manager_class);
    try node_modules.set_export(rt, index, "locks", locks);
    assert(value_module.is_object(navigator));
}

//
// Makes the shared state of the module: the tokens that only this file holds, which let it
// make a Navigator, a Lock and a LockManager, the symbols a Lock keeps its name and mode
// under, the WeakMap of each Navigator's cached values, the lock manager's lists of held
// locks and pending requests, the values the module took from its dependencies and the four
// diagnostics channels.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const tokens = [_][]const u8{ "kInitialize", "kName", "kMode", "kConstructLock", "kConstructLockManager" };
    for (tokens) |name| {
        const description = node_shared.text_value(rt, name);
        const token = try function.call(rt, symbol_constructor, undefined_value, &.{description});
        node_shared.state_set(rt, state, name, token);
    }
    node_shared.state_set(rt, state, "navigators", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "held", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "pending", node_shared.make_array(rt));
    const error_names = [_][]const u8{ "ERR_ILLEGAL_CONSTRUCTOR", "validateFunction", "validateAbortSignal" };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const dom_exception = try node_modules.dependency_export(rt, index, 1, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    const make_channel = try node_modules.dependency_export(rt, index, 2, "channel");
    for (channel_names) |pair| {
        const name = node_shared.text_value(rt, pair[1]);
        const channel = try function.call(rt, make_channel, undefined_value, &.{name});
        node_shared.state_set(rt, state, pair[0], channel);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the Navigator class: its prototype with the enumerable hardwareConcurrency, locks,
// language, languages, userAgent and platform getters, in node's order, and no
// Symbol.toStringTag, as node's class has none.
//
pub fn create_navigator_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_navigator,
        "Navigator",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "hardwareConcurrency", hardware_concurrency_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "locks", locks_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "language", language_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "languages", languages_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "userAgent", user_agent_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "platform", platform_getter, null, state, true);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes a Navigator, which only this file can do: the constructor throws node's
// ERR_ILLEGAL_CONSTRUCTOR unless its first argument is the token only this file holds, as
// the JavaScript constructor did. The object's cached values, node's private fields, live in
// the WeakMap, so a getter on any other object throws as reading a private field does.
//
pub fn construct_navigator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Navigator");
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Navigator");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const held = object.create_object(rt, null_value);
    const navigators = try node_shared.state_get(rt, state, "navigators");
    _ = try node_shared.call_weak_map(rt, navigators, "set", &.{ made, held });
    const token = try node_shared.state_get(rt, state, "kInitialize");
    if (argument(call, 0) != token) {
        const illegal = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
        return node_shared.throw_node_error(rt, illegal, &.{});
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the cached values of the Navigator `this` is, or throws the TypeError reading the
// private field `field` of another object throws.
//
pub fn navigator_state_of(rt: *Runtime, state: Value, this: Value, field: []const u8) Thrown!Value {
    assert(field.len > 0);
    if (value_module.is_object(this)) {
        const navigators = try node_shared.state_get(rt, state, "navigators");
        const held = try node_shared.call_weak_map(rt, navigators, "get", &.{this});
        if (held != undefined_value) {
            assert(value_module.is_object(held));
            return held;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot read private member ");
    errors.append_text(rt, &message, field);
    errors.append_text(rt, &message, " from an object whose class did not declare it");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Returns the value the Navigator caches under `name`, or undefined before the getter first
// gives it.
//
pub fn cached_value(rt: *Runtime, held: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(held));
    return node_shared.state_get(rt, held, name);
}

//
// The navigator global's getter: the one Navigator the module made.
//
pub fn navigator_global(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return node_shared.state_get(rt, state, "navigator");
}

//
// navigator.hardwareConcurrency: how many processors the process can use, as
// os.availableParallelism gives, read once and cached.
//
pub fn hardware_concurrency_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try navigator_state_of(rt, state, call.this, "#availableParallelism");
    const cached = try cached_value(rt, held, "availableParallelism");
    if (cached != undefined_value) {
        return cached;
    }
    const count = platform_module.available_parallelism(&rt.platform);
    const made = value_module.from_number(@floatFromInt(count));
    node_shared.state_set(rt, held, "availableParallelism", made);
    return made;
}

//
// navigator.locks: the module's one LockManager.
//
pub fn locks_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try navigator_state_of(rt, state, call.this, "#locks");
    const cached = try cached_value(rt, held, "locks");
    if (cached != undefined_value) {
        return cached;
    }
    const locks = try node_shared.state_get(rt, state, "locks");
    node_shared.state_set(rt, held, "locks", locks);
    return locks;
}

//
// navigator.language: the default locale, which is jsn's Intl default locale, as node gives
// its ICU default locale.
//
pub fn language_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try navigator_state_of(rt, state, call.this, "#languages");
    return node_shared.text_value(rt, intl.default_locale);
}

//
// navigator.languages: a frozen array of navigator.language, made once and cached.
//
pub fn languages_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try navigator_state_of(rt, state, call.this, "#languages");
    const cached = try cached_value(rt, held, "languages");
    if (cached != undefined_value) {
        return cached;
    }
    const language = try node_shared.property(rt, call.this, "language");
    const made = array_module.create_array_from(rt, &.{language});
    _ = try object.set_integrity_level(rt, made, true);
    node_shared.state_set(rt, held, "languages", made);
    return made;
}

//
// navigator.userAgent: "Node.js/" and node's major version.
//
pub fn user_agent_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try navigator_state_of(rt, state, call.this, "#userAgent");
    return node_shared.text_value(rt, "Node.js/26");
}

//
// navigator.platform: the platform name a browser gives, as node's getNavigatorPlatform
// makes it from process.platform and process.arch.
//
pub fn platform_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try navigator_state_of(rt, state, call.this, "#platform");
    return node_shared.text_value(rt, navigator_platform(rt.platform.os, builtin.cpu.arch));
}

//
// Returns the platform name a browser gives for an operating system and processor: MacIntel
// on macOS and Win32 on Windows, whatever the processor, and Linux and the processor's name
// on Linux, as node's getNavigatorPlatform does.
//
pub fn navigator_platform(os: platform_module.Os, arch: std.Target.Cpu.Arch) []const u8 {
    return switch (os) {
        .macos => "MacIntel",
        .windows => "Win32",
        .linux => switch (arch) {
            .x86_64 => "Linux x86_64",
            .x86 => "Linux i686",
            .aarch64 => "Linux arm64",
            else => "Linux",
        },
    };
}

//
// Makes the Lock class: its prototype with the enumerable name and mode getters and its
// Symbol.toStringTag, as lib/internal/locks.js defines them.
//
pub fn create_lock_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(rt, construct_lock, "Lock", 0, prototype, 0, state);
    node_shared.define_accessor_on(rt, prototype, "name", lock_name_getter, null, state, true);
    node_shared.define_accessor_on(rt, prototype, "mode", lock_mode_getter, null, state, true);
    node_shared.define_tag(rt, prototype, "Lock");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Throws the TypeError node's locks.js throws for its illegal constructor and invalid this
// checks: the module reads ERR_ILLEGAL_CONSTRUCTOR and ERR_INVALID_THIS from
// require('internal/errors') rather than from its codes, so `new` of either finds undefined
// and throws "... is not a constructor".
//
pub fn throw_not_constructor(rt: *Runtime, name: []const u8) Thrown {
    assert(name.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " is not a constructor");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Makes a Lock, which only this file can do: the constructor throws unless its first
// argument is the token only this file holds, then keeps the name and mode under the
// module's symbols, as own properties, as the JavaScript constructor did.
//
pub fn construct_lock(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "Lock");
    const state = node_shared.state_of(call);
    const token = try node_shared.state_get(rt, state, "kConstructLock");
    if (argument(call, 0) != token) {
        return throw_not_constructor(rt, "ERR_ILLEGAL_CONSTRUCTOR");
    }
    const constructor = try node_shared.state_get(rt, state, "Lock");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const made = object.create_object(rt, prototype);
    const name_key = try node_shared.state_get(rt, state, "kName");
    const mode_key = try node_shared.state_get(rt, state, "kMode");
    try object.set_property(rt, made, name_key, argument(call, 1));
    try object.set_property(rt, made, mode_key, argument(call, 2));
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the value a Lock keeps under the module's symbol `key_name`, or throws when `this`
// is not an instance of Lock, as the getters' instanceof check did.
//
pub fn lock_field(rt: *Runtime, call: *const NativeCall, key_name: []const u8) Thrown!Value {
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Lock");
    if (!try operators.instance_of(rt, call.this, constructor)) {
        return throw_not_constructor(rt, "ERR_INVALID_THIS");
    }
    const key = try node_shared.state_get(rt, state, key_name);
    return conversions.get_value_property(rt, call.this, key);
}

//
// lock.name: the name of the resource the lock is for.
//
pub fn lock_name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return lock_field(rt, call, "kName");
}

//
// lock.mode: "exclusive" or "shared".
//
pub fn lock_mode_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return lock_field(rt, call, "kMode");
}

//
// Makes a Lock from the information object the lock queue gives a callback, or returns null
// for null, as an ifAvailable request that missed gives, as node's createLock does.
//
pub fn create_lock(rt: *Runtime, state: Value, info: Value) Thrown!Value {
    if (info == null_value) {
        return null_value;
    }
    const constructor = try node_shared.state_get(rt, state, "Lock");
    const token = try node_shared.state_get(rt, state, "kConstructLock");
    const name = try node_shared.property(rt, info, "name");
    const mode = try node_shared.property(rt, info, "mode");
    return function.construct(rt, constructor, &.{ token, name, mode }, constructor);
}

//
// Makes the LockManager class: its prototype with the enumerable request and query methods
// and its Symbol.toStringTag, as lib/internal/locks.js defines them.
//
pub fn create_lock_manager_class(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        construct_lock_manager,
        "LockManager",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "request", request_method, 2, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "query", query_method, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "LockManager");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Makes a LockManager, which only this file can do, as the JavaScript constructor did.
//
pub fn construct_lock_manager(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "LockManager");
    const state = node_shared.state_of(call);
    const token = try node_shared.state_get(rt, state, "kConstructLockManager");
    if (argument(call, 0) != token) {
        return throw_not_constructor(rt, "ERR_ILLEGAL_CONSTRUCTOR");
    }
    const constructor = try node_shared.state_get(rt, state, "LockManager");
    const fallback = try node_shared.property(rt, constructor, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    return object.create_object(rt, prototype);
}

//
// Makes the TypeError with a code that node's WebIDL converters throw.
//
pub fn throw_coded_type_error(rt: *Runtime, code: []const u8, message: *errors.MessageText) Thrown {
    assert(code.len > 0);
    const made = errors.create_error(rt, .type_error, message.items);
    try node_shared.set_property(rt, made, "code", node_shared.text_value(rt, code));
    return runtime_state.throw_value(rt, made);
}

//
// Converts a value to a string as node's WebIDL toString does: a symbol throws its coded
// TypeError, naming `context`, and anything else converts as String(value) does.
//
pub fn webidl_string(rt: *Runtime, given: Value, context: []const u8) Thrown!Value {
    assert(context.len > 0);
    if (value_module.is_symbol(given)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, context);
        errors.append_text(rt, &message, " is a Symbol and cannot be converted to a string.");
        return throw_coded_type_error(rt, "ERR_INVALID_ARG_TYPE", &message);
    }
    return conversions.to_string(rt, given);
}

//
// The lock request's options, as node's LockOptions dictionary converter gives them.
//
pub const LockOptions = struct {
    mode: Value,
    if_available: bool,
    steal: bool,
    signal: Value,
};

//
// Converts the options of a lock request as node's LockOptions dictionary converter does:
// null and undefined give the defaults, any other value that is not an object throws, and
// the members are read in sorted order, ifAvailable, mode, signal and steal, each converted
// when it is not undefined.
//
pub fn convert_lock_options(rt: *Runtime, given: Value) Thrown!LockOptions {
    var options: LockOptions = .{
        .mode = node_shared.text_value(rt, "exclusive"),
        .if_available = false,
        .steal = false,
        .signal = undefined_value,
    };
    if (given == undefined_value or given == null_value) {
        return options;
    }
    if (!value_module.is_object(given)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Value cannot be converted to a dictionary");
        return throw_coded_type_error(rt, "ERR_INVALID_ARG_TYPE", &message);
    }
    const if_available = try node_shared.property(rt, given, "ifAvailable");
    if (if_available != undefined_value) {
        options.if_available = conversions.to_boolean(if_available);
    }
    const mode = try node_shared.property(rt, given, "mode");
    if (mode != undefined_value) {
        options.mode = try convert_lock_mode(rt, mode);
    }
    const signal = try node_shared.property(rt, given, "signal");
    if (signal != undefined_value) {
        if (!value_module.is_object(signal)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "signal is not an object.");
            return throw_coded_type_error(rt, "ERR_INVALID_ARG_TYPE", &message);
        }
        options.signal = signal;
    }
    const steal = try node_shared.property(rt, given, "steal");
    if (steal != undefined_value) {
        options.steal = conversions.to_boolean(steal);
    }
    return options;
}

//
// Converts the mode member as node's LockMode enum converter does: "shared" or "exclusive",
// and any other string throws.
//
pub fn convert_lock_mode(rt: *Runtime, given: Value) Thrown!Value {
    const text = try webidl_string(rt, given, "mode");
    if (string.equals_latin1(rt, text, "shared") or string.equals_latin1(rt, text, "exclusive")) {
        return text;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "mode '");
    errors.append_string(rt, &message, text);
    errors.append_text(rt, &message, "' is not a valid enum value of type LockMode.");
    return throw_coded_type_error(rt, "ERR_INVALID_ARG_VALUE", &message);
}

//
// Throws a DOMException named `name` with `message`, as node's lazyDOMException does.
//
pub fn throw_dom_exception(rt: *Runtime, state: Value, message: []const u8, name: []const u8) Thrown {
    return runtime_state.throw_value(rt, try make_dom_exception(rt, state, message, name));
}

//
// Makes a DOMException named `name` with `message`.
//
pub fn make_dom_exception(rt: *Runtime, state: Value, message: []const u8, name: []const u8) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "DOMException");
    const words = node_shared.text_value(rt, message);
    const kind = node_shared.text_value(rt, name);
    return node_shared.make_node_error(rt, constructor, &.{ words, kind });
}

//
// Returns whether the diagnostics channel the state keeps under `key` has subscribers.
//
pub fn has_subscribers(rt: *Runtime, state: Value, key: []const u8) Thrown!bool {
    const channel = try node_shared.state_get(rt, state, key);
    return conversions.to_boolean(try node_shared.property(rt, channel, "hasSubscribers"));
}

//
// Publishes `message` on the diagnostics channel the state keeps under `key`.
//
pub fn publish(rt: *Runtime, state: Value, key: []const u8, message: Value) Thrown!void {
    const channel = try node_shared.state_get(rt, state, key);
    _ = try node_shared.call_method(rt, channel, "publish", &.{message});
}

//
// Makes the { name, mode } object the start, grant and miss channels publish.
//
pub fn name_mode_message(rt: *Runtime, name: Value, mode: Value) Value {
    const message = object.create_plain_object(rt);
    node_shared.define_data(rt, message, "name", name, attribute.default_data);
    node_shared.define_data(rt, message, "mode", mode, attribute.default_data);
    return message;
}

//
// publishLockRequestStart(name, mode) of lib/internal/locks.js: publishes { name, mode } on
// locks.request.start when it has subscribers.
//
pub fn publish_lock_request_start(rt: *Runtime, state: Value, name: Value, mode: Value) Thrown!void {
    if (try has_subscribers(rt, state, "startChannel")) {
        try publish(rt, state, "startChannel", name_mode_message(rt, name, mode));
    }
}

//
// publishLockRequestGrant(name, mode): publishes { name, mode } on locks.request.grant when
// it has subscribers.
//
pub fn publish_lock_request_grant(rt: *Runtime, state: Value, name: Value, mode: Value) Thrown!void {
    if (try has_subscribers(rt, state, "grantChannel")) {
        try publish(rt, state, "grantChannel", name_mode_message(rt, name, mode));
    }
}

//
// publishLockRequestMiss(name, mode, ifAvailable): publishes { name, mode } on
// locks.request.miss for an ifAvailable request, when the channel has subscribers.
//
pub fn publish_lock_request_miss(rt: *Runtime, state: Value, name: Value, mode: Value, if_available: Value) Thrown!void {
    if (conversions.to_boolean(if_available) and try has_subscribers(rt, state, "missChannel")) {
        try publish(rt, state, "missChannel", name_mode_message(rt, name, mode));
    }
}

//
// publishLockRequestEnd(name, mode, ifAvailable, steal, error): publishes those five on
// locks.request.end when it has subscribers.
//
pub fn publish_lock_request_end(
    rt: *Runtime,
    state: Value,
    name: Value,
    mode: Value,
    if_available: Value,
    steal: Value,
    failure: Value,
) Thrown!void {
    if (!try has_subscribers(rt, state, "endChannel")) {
        return;
    }
    const message = name_mode_message(rt, name, mode);
    node_shared.define_data(rt, message, "ifAvailable", if_available, attribute.default_data);
    node_shared.define_data(rt, message, "steal", steal, attribute.default_data);
    node_shared.define_data(rt, message, "error", failure, attribute.default_data);
    try publish(rt, state, "endChannel", message);
}

//
// Calls publishLockRequestEnd with the name, mode, ifAvailable and steal of `request`.
//
pub fn publish_end(rt: *Runtime, state: Value, request: Value, failure: Value) Thrown!void {
    try publish_lock_request_end(
        rt,
        state,
        try node_shared.state_get(rt, request, "name"),
        try node_shared.state_get(rt, request, "mode"),
        try node_shared.state_get(rt, request, "ifAvailable"),
        try node_shared.state_get(rt, request, "steal"),
        failure,
    );
}

//
// Turns the lock queue's LOCK_STOLEN error into the AbortError DOMException a stolen lock's
// request rejects with, and returns any other reason as it is, as node's convertLockError
// does.
//
pub fn convert_lock_error(rt: *Runtime, state: Value, reason: Value) Thrown!Value {
    if (reason == undefined_value or reason == null_value) {
        return reason;
    }
    const message = try node_shared.property(rt, reason, "message");
    if (value_module.is_string(message) and string.equals_latin1(rt, message, "LOCK_STOLEN")) {
        return make_dom_exception(rt, state, "The operation was aborted", "AbortError");
    }
    return reason;
}

//
// LockManager.prototype.request(name, options, callback): an async method, so it returns a
// promise that rejects with any error its checks throw. The promise settles as the
// callback's lock is released, with what the callback gave.
//
pub fn request_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    start_request(rt, state, call, outer) catch {
        const reason = promise.take_exception(rt);
        if (promise.is_pending(outer)) {
            promise.reject_promise(rt, outer, reason);
        }
    };
    return outer;
}

//
// The body of request: converts and checks the arguments in node's order, then queues the
// request, with an AbortSignal's handling when the options give one.
//
pub fn start_request(rt: *Runtime, state: Value, call: *const NativeCall, outer: Value) Thrown!void {
    var options_given = argument(call, 1);
    var callback = argument(call, 2);
    if (callback == undefined_value) {
        callback = options_given;
        options_given = undefined_value;
    }
    const name = try webidl_string(rt, argument(call, 0), "Value");
    const validate_function = try node_shared.state_get(rt, state, "validateFunction");
    const callback_label = node_shared.text_value(rt, "callback");
    _ = try function.call(rt, validate_function, undefined_value, &.{ callback, callback_label });
    if (object.is_callable(options_given)) {
        options_given = undefined_value;
    }
    const options = try convert_lock_options(rt, options_given);
    const validate_signal = try node_shared.state_get(rt, state, "validateAbortSignal");
    const signal_label = node_shared.text_value(rt, "options.signal");
    _ = try function.call(rt, validate_signal, undefined_value, &.{ options.signal, signal_label });
    if (conversions.to_boolean(options.signal)) {
        _ = try node_shared.call_method(rt, options.signal, "throwIfAborted", &.{});
    }
    const units = string.units_of(rt, name);
    if (string.units_length(units) > 0 and string.unit_at(units, 0) == '-') {
        return throw_dom_exception(rt, state, "Lock name may not start with hyphen", "NotSupportedError");
    }
    if (options.if_available and options.steal) {
        return throw_dom_exception(rt, state, "ifAvailable and steal are mutually exclusive", "NotSupportedError");
    }
    if (!string.equals_latin1(rt, options.mode, "exclusive") and options.steal) {
        return throw_dom_exception(rt, state, "mode: \"shared\" and steal are mutually exclusive", "NotSupportedError");
    }
    if (conversions.to_boolean(options.signal) and (options.steal or options.if_available)) {
        return throw_dom_exception(rt, state, "signal cannot be used with steal or ifAvailable", "NotSupportedError");
    }
    const request = object.create_object(rt, null_value);
    node_shared.state_set(rt, request, "name", name);
    node_shared.state_set(rt, request, "mode", options.mode);
    node_shared.state_set(rt, request, "ifAvailable", value_module.from_boolean(options.if_available));
    node_shared.state_set(rt, request, "steal", value_module.from_boolean(options.steal));
    node_shared.state_set(rt, request, "callback", callback);
    node_shared.state_set(rt, request, "signal", options.signal);
    node_shared.state_set(rt, request, "outer", outer);
    node_shared.state_set(rt, request, "granted", value_module.false_value);
    try publish_lock_request_start(rt, state, name, options.mode);
    if (conversions.to_boolean(options.signal)) {
        const inner = promise.create_intrinsic_promise(rt);
        node_shared.state_set(rt, request, "outer", inner);
        try start_signal_request(rt, state, request);
        promise.resolve_promise(rt, outer, inner);
        return;
    }
    const wrapped = make_closure(rt, wrap_callback, 1, state, request, undefined_value);
    const released = try queue_request(rt, state, request, wrapped);
    const on_fulfilled = make_closure(rt, request_fulfilled, 1, state, request, undefined_value);
    const on_rejected = make_closure(rt, request_rejected, 1, state, request, undefined_value);
    then_with_capability(rt, released, on_fulfilled, on_rejected);
}

//
// Makes a native function holding the shared state and two values in its slots.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    length: u32,
    state: Value,
    first: Value,
    second: Value,
) Value {
    const empty = runtime_state.name_value(rt, .empty);
    const made = define.create_function(rt, body, empty, length);
    const slots = define.slots_of(made);
    slots[0] = state;
    slots[1] = first;
    slots[2] = second;
    return made;
}

//
// Adds a fulfill and a reject reaction to `target` with a derived promise, as v8's
// Promise::Then and PromisePrototypeThen do, and returns the derived promise.
//
pub fn then_with_capability(rt: *Runtime, target: Value, on_fulfilled: Value, on_rejected: Value) void {
    assert(promise.is_promise(target));
    const derived = promise.create_intrinsic_promise(rt);
    promise.perform_then(rt, target, on_fulfilled, on_rejected, .{ .promise = derived }, undefined_value);
}

//
// The callback the lock queue calls for a request without a signal: publishes the grant, or
// the miss of an ifAvailable request, then calls the program's callback with the Lock, or
// null, as node's wrapCallback does.
//
pub fn wrap_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const state = slots[0];
    const request = slots[1];
    const info = argument(call, 0);
    const name = try node_shared.state_get(rt, request, "name");
    const mode = try node_shared.state_get(rt, request, "mode");
    if (info == null_value) {
        try publish_lock_request_miss(rt, state, name, mode, try node_shared.state_get(rt, request, "ifAvailable"));
    } else {
        try publish_lock_request_grant(rt, state, name, mode);
    }
    const lock = try create_lock(rt, state, info);
    const callback = try node_shared.state_get(rt, request, "callback");
    return function.call(rt, callback, undefined_value, &.{lock});
}

//
// A request's release, after its await: publishes the end and resolves the request's
// promise with the callback's result.
//
pub fn request_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    try publish_end(rt, slots[0], request, undefined_value);
    const outer = try node_shared.state_get(rt, request, "outer");
    promise.resolve_promise(rt, outer, argument(call, 0));
    return undefined_value;
}

//
// A request's rejection, after its await: converts a stolen lock's error, publishes the end
// and rejects the request's promise.
//
pub fn request_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    const converted = try convert_lock_error(rt, slots[0], argument(call, 0));
    try publish_end(rt, slots[0], request, converted);
    const outer = try node_shared.state_get(rt, request, "outer");
    promise.reject_promise(rt, outer, converted);
    return undefined_value;
}

//
// Queues a request with an AbortSignal, whose promise the request's own promise takes on, as
// the async method returning a new Promise does: an abort before the lock is granted
// rejects that promise with the signal's reason, and a grant after an abort releases the lock
// at once without calling the callback, as node's signal branch of request does.
//
pub fn start_signal_request(rt: *Runtime, state: Value, request: Value) Thrown!void {
    const signal = try node_shared.state_get(rt, request, "signal");
    const listener = make_closure(rt, abort_listener, 0, state, request, undefined_value);
    node_shared.state_set(rt, request, "listener", listener);
    const listener_options = object.create_plain_object(rt);
    node_shared.define_data(rt, listener_options, "once", value_module.true_value, attribute.default_data);
    const abort_type = node_shared.text_value(rt, "abort");
    _ = try node_shared.call_method(rt, signal, "addEventListener", &.{ abort_type, listener, listener_options });
    const wrapped = make_closure(rt, wrap_signal_callback, 1, state, request, undefined_value);
    const released = try queue_request(rt, state, request, wrapped);
    const on_fulfilled = make_closure(rt, signal_request_fulfilled, 1, state, request, undefined_value);
    const on_rejected = make_closure(rt, signal_request_rejected, 1, state, request, undefined_value);
    const derived = promise.create_intrinsic_promise(rt);
    promise.perform_then(rt, released, on_fulfilled, on_rejected, .{ .promise = derived }, undefined_value);
    const cleanup = make_closure(rt, remove_abort_listener, 0, state, request, undefined_value);
    then_with_capability(rt, derived, cleanup, cleanup);
}

//
// Settles a signal request's promise once: a later abort, release or rejection finds it
// settled and changes nothing, as the resolve and reject functions of the JavaScript
// promise do.
//
pub fn settle_outer(rt: *Runtime, request: Value, value: Value, rejected: bool) Thrown!void {
    const done = try node_shared.state_get(rt, request, "done");
    if (done == value_module.true_value) {
        return;
    }
    node_shared.state_set(rt, request, "done", value_module.true_value);
    const outer = try node_shared.state_get(rt, request, "outer");
    if (rejected) {
        promise.reject_promise(rt, outer, value);
    } else {
        promise.resolve_promise(rt, outer, value);
    }
}

//
// The signal's abort listener: rejects the request's promise with the signal's reason, or an
// AbortError when the reason is falsy, unless the lock was already granted.
//
pub fn abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    const granted = try node_shared.state_get(rt, request, "granted");
    if (granted == value_module.true_value) {
        return undefined_value;
    }
    const signal = try node_shared.state_get(rt, request, "signal");
    var reason = try node_shared.property(rt, signal, "reason");
    if (!conversions.to_boolean(reason)) {
        reason = try make_dom_exception(rt, slots[0], "The operation was aborted", "AbortError");
    }
    try settle_outer(rt, request, reason, true);
    return undefined_value;
}

//
// The callback the lock queue calls for a request with a signal: returns a promise that,
// a microtask later, gives undefined when the signal has aborted, and otherwise marks the
// lock granted, publishes the grant and calls the program's callback with the Lock.
//
pub fn wrap_signal_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const started = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, started, undefined_value);
    const step = make_closure(rt, signal_grant_step, 0, slots[0], slots[1], argument(call, 0));
    const derived = promise.create_intrinsic_promise(rt);
    promise.perform_then(rt, started, step, undefined_value, .{ .promise = derived }, undefined_value);
    return derived;
}

//
// The microtask of a signal request's grant.
//
pub fn signal_grant_step(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const state = slots[0];
    const request = slots[1];
    const signal = try node_shared.state_get(rt, request, "signal");
    const aborted = try node_shared.property(rt, signal, "aborted");
    if (conversions.to_boolean(aborted)) {
        return undefined_value;
    }
    node_shared.state_set(rt, request, "granted", value_module.true_value);
    const name = try node_shared.state_get(rt, request, "name");
    const mode = try node_shared.state_get(rt, request, "mode");
    try publish_lock_request_grant(rt, state, name, mode);
    const lock = try create_lock(rt, state, slots[2]);
    const callback = try node_shared.state_get(rt, request, "callback");
    return function.call(rt, callback, undefined_value, &.{lock});
}

//
// A signal request's release: publishes the end and resolves the request's promise.
//
pub fn signal_request_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    try publish_end(rt, slots[0], request, undefined_value);
    try settle_outer(rt, request, argument(call, 0), false);
    return undefined_value;
}

//
// A signal request's rejection: converts a stolen lock's error, publishes the end and
// rejects the request's promise.
//
pub fn signal_request_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    const converted = try convert_lock_error(rt, slots[0], argument(call, 0));
    try publish_end(rt, slots[0], request, converted);
    try settle_outer(rt, request, converted, true);
    return undefined_value;
}

//
// Removes a signal request's abort listener once the request has settled.
//
pub fn remove_abort_listener(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    const request = slots[1];
    const signal = try node_shared.state_get(rt, request, "signal");
    const listener = try node_shared.state_get(rt, request, "listener");
    const abort_type = node_shared.text_value(rt, "abort");
    _ = try node_shared.call_method(rt, signal, "removeEventListener", &.{ abort_type, listener });
    return undefined_value;
}

//
// LockManager.prototype.query(): an async method that rejects when `this` is no
// LockManager, and otherwise resolves, as returning the queue's promise does, to the held
// locks and pending requests, each as { name, mode, clientId }.
//
pub fn query_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const outer = promise.create_intrinsic_promise(rt);
    const snapshot = query_snapshot(rt, state, call.this) catch {
        promise.reject_promise(rt, outer, promise.take_exception(rt));
        return outer;
    };
    const inner = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, inner, snapshot);
    promise.resolve_promise(rt, outer, inner);
    return outer;
}

//
// Returns the { held, pending } object of a query, or throws when `this` is no LockManager.
//
pub fn query_snapshot(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const constructor = try node_shared.state_get(rt, state, "LockManager");
    if (!try operators.instance_of(rt, this, constructor)) {
        return throw_not_constructor(rt, "ERR_INVALID_THIS");
    }
    const result = object.create_plain_object(rt);
    const lists = [_][]const u8{ "held", "pending" };
    for (lists) |list_name| {
        const list = try node_shared.state_get(rt, state, list_name);
        const infos = node_shared.make_array(rt);
        const length = try node_shared.array_length(rt, list);
        var index: u64 = 0;
        while (index < length) : (index += 1) {
            const record = try node_shared.array_at(rt, list, index);
            _ = try node_shared.array_push(rt, infos, try lock_info(rt, record));
        }
        node_shared.define_data(rt, result, list_name, infos, attribute.default_data);
    }
    return result;
}

//
// Makes the { name, mode, clientId } object of a held lock or pending request.
//
pub fn lock_info(rt: *Runtime, record: Value) Thrown!Value {
    const info = object.create_plain_object(rt);
    const names = [_][]const u8{ "name", "mode", "clientId" };
    for (names) |name| {
        const value = try node_shared.state_get(rt, record, name);
        node_shared.define_data(rt, info, name, value, attribute.default_data);
    }
    return info;
}

//
// Queues a lock request, as node's binding request does: the request goes to the front of
// the queue when it steals and to the back otherwise, the queue is processed, and the
// promise the lock's release settles is returned.
//
pub fn queue_request(rt: *Runtime, state: Value, request: Value, callback: Value) Thrown!Value {
    const record = object.create_object(rt, null_value);
    const keys = [_][]const u8{ "name", "mode", "steal", "ifAvailable" };
    for (keys) |key| {
        node_shared.state_set(rt, record, key, try node_shared.state_get(rt, request, key));
    }
    const client_id = try make_client_id(rt);
    node_shared.state_set(rt, record, "clientId", client_id);
    node_shared.state_set(rt, record, "callback", callback);
    const released = promise.create_intrinsic_promise(rt);
    node_shared.state_set(rt, record, "released", released);
    node_shared.state_set(rt, record, "settled", value_module.false_value);
    node_shared.state_set(rt, record, "stolen", value_module.false_value);
    const pending = try node_shared.state_get(rt, state, "pending");
    if (try record_flag(rt, record, "steal")) {
        try insert_first(rt, pending, record);
    } else {
        _ = try node_shared.array_push(rt, pending, record);
    }
    try process_queue(rt, state);
    return released;
}

//
// Returns the client id of this program's requests: "node-", the process id, "-" and the
// thread id, which is 0 for the one thread.
//
pub fn make_client_id(rt: *Runtime) Thrown!Value {
    var buffer: [48]u8 = undefined;
    const pid = platform_module.process_id(&rt.platform);
    const text = std.fmt.bufPrint(&buffer, "node-{d}-0", .{pid}) catch unreachable;
    return node_shared.text_value(rt, text);
}

//
// Returns whether a record's boolean `name` is true.
//
pub fn record_flag(rt: *Runtime, record: Value, name: []const u8) Thrown!bool {
    const value = try node_shared.state_get(rt, record, name);
    return value == value_module.true_value;
}

//
// Returns whether a record's mode is "exclusive".
//
pub fn is_exclusive(rt: *Runtime, record: Value) Thrown!bool {
    const mode = try node_shared.state_get(rt, record, "mode");
    return string.equals_latin1(rt, mode, "exclusive");
}

//
// Returns whether two records are for the same resource.
//
pub fn same_name(rt: *Runtime, left: Value, right: Value) Thrown!bool {
    const left_name = try node_shared.state_get(rt, left, "name");
    const right_name = try node_shared.state_get(rt, right, "name");
    return string.equals(rt, left_name, right_name);
}

//
// Puts `record` at the front of `list`.
//
pub fn insert_first(rt: *Runtime, list: Value, record: Value) Thrown!void {
    const length = try node_shared.array_push(rt, list, record);
    var index = length - 1;
    while (index > 0) : (index -= 1) {
        const before = try node_shared.array_at(rt, list, index - 1);
        try node_shared.array_set(rt, list, index, before);
    }
    try node_shared.array_set(rt, list, 0, record);
}

//
// Returns the index of `record` in `list`, or null when the list does not hold it.
//
pub fn index_of(rt: *Runtime, list: Value, record: Value) Thrown!?u64 {
    const length = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        if (try node_shared.array_at(rt, list, index) == record) {
            return index;
        }
    }
    return null;
}

//
// Returns whether a request can be granted now, as node's IsGrantable decides: a steal
// always can, and otherwise a request can when nothing holds its resource, or when it is
// shared and every lock on its resource is shared.
//
pub fn is_grantable(rt: *Runtime, state: Value, request: Value) Thrown!bool {
    if (try record_flag(rt, request, "steal")) {
        return true;
    }
    const held = try node_shared.state_get(rt, state, "held");
    const exclusive = try is_exclusive(rt, request);
    const length = try node_shared.array_length(rt, held);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const lock = try node_shared.array_at(rt, held, index);
        if (!try same_name(rt, lock, request)) {
            continue;
        }
        if (exclusive or try is_exclusive(rt, lock)) {
            return false;
        }
    }
    return true;
}

//
// The queue's choice for one pass: the index of the request to grant, or of an ifAvailable
// request that cannot be granted, which node takes first.
//
pub const Choice = struct {
    index: u64,
    grant: bool,
};

//
// Finds the request one pass of node's ProcessQueue takes: the first one in the queue that
// can be granted, waiting behind an earlier request for the same resource when either of
// the two is exclusive, or an ifAvailable request that cannot be granted, whichever comes
// first.
//
pub fn choose_request(rt: *Runtime, state: Value) Thrown!?Choice {
    const pending = try node_shared.state_get(rt, state, "pending");
    const length = try node_shared.array_length(rt, pending);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const request = try node_shared.array_at(rt, pending, index);
        var first = request;
        var earlier: u64 = 0;
        while (earlier < index) : (earlier += 1) {
            const candidate = try node_shared.array_at(rt, pending, earlier);
            if (try same_name(rt, candidate, request)) {
                first = candidate;
                break;
            }
        }
        var must_wait = false;
        if (first != request) {
            must_wait = try is_exclusive(rt, request) or try is_exclusive(rt, first);
        }
        const grantable = !must_wait and try is_grantable(rt, state, request);
        if (grantable) {
            return .{ .index = index, .grant = true };
        }
        if (try record_flag(rt, request, "ifAvailable")) {
            return .{ .index = index, .grant = false };
        }
    }
    return null;
}

//
// Settles the promise a request's release settles, once, as a promise resolver does.
//
pub fn settle_released(rt: *Runtime, record: Value, value: Value, rejected: bool) Thrown!void {
    if (try record_flag(rt, record, "settled")) {
        return;
    }
    node_shared.state_set(rt, record, "settled", value_module.true_value);
    const released = try node_shared.state_get(rt, record, "released");
    if (rejected) {
        promise.reject_promise(rt, released, value);
    } else {
        promise.resolve_promise(rt, released, value);
    }
}

//
// Processes the lock queue as node's ProcessQueue does: grants the requests it can, one at a
// time, calling each one's callback with its { name, mode, clientId }, and releases the lock
// when the callback's promise settles, or at once when the callback gives no promise. An
// ifAvailable request that cannot be granted has its callback called with null and ends
// the pass. A callback that throws rejects its request and ends the pass, and its lock
// stays held, as node's does.
//
pub fn process_queue(rt: *Runtime, state: Value) Thrown!void {
    const pending = try node_shared.state_get(rt, state, "pending");
    const held = try node_shared.state_get(rt, state, "held");
    while (true) {
        const choice = try choose_request(rt, state) orelse return;
        const record = try node_shared.array_remove_at(rt, pending, choice.index);
        const callback = try node_shared.state_get(rt, record, "callback");
        if (!choice.grant) {
            return run_missed_request(rt, state, record, callback);
        }
        if (try record_flag(rt, record, "steal")) {
            try steal_locks(rt, held, record);
        }
        _ = try node_shared.array_push(rt, held, record);
        const info = try lock_info(rt, record);
        const result = function.call(rt, callback, undefined_value, &.{info}) catch {
            try settle_released(rt, record, promise.take_exception(rt), true);
            return;
        };
        if (promise.is_promise(result)) {
            const on_fulfilled = make_closure(rt, lock_fulfilled, 1, state, record, undefined_value);
            const on_rejected = make_closure(rt, lock_rejected, 1, state, record, undefined_value);
            then_with_capability(rt, result, on_fulfilled, on_rejected);
        } else {
            try release_and_process(rt, state, record, result, false);
        }
    }
}

//
// Runs an ifAvailable request that cannot be granted: calls its callback with null and
// settles its promise with what the callback gives, once a promise it gives settles.
//
pub fn run_missed_request(rt: *Runtime, state: Value, record: Value, callback: Value) Thrown!void {
    const result = function.call(rt, callback, undefined_value, &.{null_value}) catch {
        return settle_released(rt, record, promise.take_exception(rt), true);
    };
    if (promise.is_promise(result)) {
        const on_fulfilled = make_closure(rt, missed_fulfilled, 1, state, record, undefined_value);
        const on_rejected = make_closure(rt, missed_rejected, 1, state, record, undefined_value);
        then_with_capability(rt, result, on_fulfilled, on_rejected);
        return;
    }
    try settle_released(rt, record, result, false);
}

//
// Steals every held lock on a stealing request's resource: marks each stolen, rejects its
// promise with the LOCK_STOLEN error and drops it from the held locks.
//
pub fn steal_locks(rt: *Runtime, held: Value, request: Value) Thrown!void {
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, held)) {
        const lock = try node_shared.array_at(rt, held, index);
        if (!try same_name(rt, lock, request)) {
            index += 1;
            continue;
        }
        node_shared.state_set(rt, lock, "stolen", value_module.true_value);
        const stolen = errors.create_error(rt, .@"error", "LOCK_STOLEN");
        try settle_released(rt, lock, stolen, true);
        _ = try node_shared.array_remove_at(rt, held, index);
    }
}

//
// Releases a lock and processes the queue again, settling the lock's promise with the
// callback's result unless the lock was stolen, as node's ReleaseLockAndProcessQueue does.
//
pub fn release_and_process(rt: *Runtime, state: Value, record: Value, value: Value, rejected: bool) Thrown!void {
    const held = try node_shared.state_get(rt, state, "held");
    if (try index_of(rt, held, record)) |index| {
        _ = try node_shared.array_remove_at(rt, held, index);
    }
    if (!try record_flag(rt, record, "stolen")) {
        try settle_released(rt, record, value, rejected);
    }
    try process_queue(rt, state);
}

//
// The fulfillment of a granted callback's promise: releases the lock.
//
pub fn lock_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    try release_and_process(rt, slots[0], slots[1], argument(call, 0), false);
    return undefined_value;
}

//
// The rejection of a granted callback's promise: releases the lock and rejects the request.
//
pub fn lock_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    try release_and_process(rt, slots[0], slots[1], argument(call, 0), true);
    return undefined_value;
}

//
// The fulfillment of a missed ifAvailable callback's promise: resolves the request.
//
pub fn missed_fulfilled(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    try settle_released(rt, slots[1], argument(call, 0), false);
    return undefined_value;
}

//
// The rejection of a missed ifAvailable callback's promise: rejects the request.
//
pub fn missed_rejected(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    try settle_released(rt, slots[1], argument(call, 0), true);
    return undefined_value;
}

test {
    _ = @import("node-navigator.test.zig");
}

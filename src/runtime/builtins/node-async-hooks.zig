//
// Implements node:async_hooks in Zig, following lib/async_hooks.js,
// lib/internal/async_hooks.js and lib/internal/async_local_storage/
// async_context_frame.js from Node v26.15.0: AsyncLocalStorage, AsyncResource,
// createHook, executionAsyncId, triggerAsyncId, executionAsyncResource and
// asyncWrapProviders. The context itself lives in async-context.zig, which
// timers, immediates, ticks, microtasks and promise reactions capture and
// restore; a context is a Map from AsyncLocalStorage instances to their
// stores. Where node's JavaScript calls into C++ (internalBinding
// ('async_wrap')), async-context.zig does that work natively.
// docs/async-hooks.md explains the design and the differences that remain.
//

const std = @import("std");
const async_context = @import("../async-context.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const inspect_module = @import("../inspect.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// The asyncWrapProviders table, in node's order: the provider name and its
// number, as async_wrap's Providers enum gives them.
//
const provider_names = [_][]const u8{
    "NONE",             "DIRHANDLE",        "DNSCHANNEL",       "ELDHISTOGRAM",
    "FILEHANDLE",       "FILEHANDLECLOSEREQ", "BLOBREADER",     "FSEVENTWRAP",
    "FSREQCALLBACK",    "FSREQPROMISE",     "GETADDRINFOREQWRAP", "GETNAMEINFOREQWRAP",
    "HEAPSNAPSHOT",     "HTTP2SESSION",     "HTTP2STREAM",      "HTTP2PING",
    "HTTP2SETTINGS",    "HTTPINCOMINGMESSAGE", "HTTPCLIENTREQUEST", "LOCKS",
    "DTLS_ENDPOINT",    "DTLS_SESSION",     "JSSTREAM",         "MESSAGEPORT",
    "PIPECONNECTWRAP",  "PIPESERVERWRAP",   "PIPEWRAP",         "PROCESSWRAP",
    "PROMISE",          "QUERYWRAP",        "QUIC_ENDPOINT",    "QUIC_LOGSTREAM",
    "QUIC_SESSION",     "QUIC_STREAM",      "QUIC_UDP",         "SHUTDOWNWRAP",
    "SIGNALWRAP",       "STATWATCHER",      "STREAMPIPE",       "TCPCONNECTWRAP",
    "TCPSERVERWRAP",    "TCPWRAP",          "TTYWRAP",          "UDPSENDWRAP",
    "UDPWRAP",          "SIGINTWATCHDOG",   "WORKER",           "WORKERCPUPROFILE",
    "WORKERCPUUSAGE",   "WORKERHEAPPROFILE", "WORKERHEAPSNAPSHOT", "WORKERHEAPSTATISTICS",
    "WRITEWRAP",        "ZLIB",             "CHECKPRIMEREQUEST", "PBKDF2REQUEST",
    "KEYPAIRGENREQUEST", "KEYGENREQUEST",   "KEYEXPORTREQUEST", "ARGON2REQUEST",
    "CIPHERREQUEST",    "DERIVEBITSREQUEST", "HASHREQUEST",     "RANDOMBYTESREQUEST",
    "RANDOMPRIMEREQUEST", "SCRYPTREQUEST",  "SIGNREQUEST",      "TLSWRAP",
    "VERIFYREQUEST",
};

//
// The hook callback names, in the order createHook reads and validates them.
//
const hook_callback_names = [_][]const u8{
    "init", "before", "after", "destroy", "promiseResolve",
};

//
// Fills node:async_hooks' exports in node's key order: AsyncLocalStorage,
// createHook, executionAsyncId, triggerAsyncId, executionAsyncResource,
// asyncWrapProviders and AsyncResource, with the default export holding them
// as node's module.exports does. The module's one dependency is
// node:internal/errors.
//
pub fn evaluate_async_hooks(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const storage_class = create_storage_class(rt, state);
    const resource_class = create_resource_class(rt, state);
    const hook_class = create_hook_class(rt, state);
    const scope_class = create_scope_class(rt, state);
    node_shared.state_set(rt, state, "AsyncLocalStorage", storage_class);
    node_shared.state_set(rt, state, "AsyncResource", resource_class);
    node_shared.state_set(rt, state, "AsyncHook", hook_class);
    node_shared.state_set(rt, state, "RunScope", scope_class);
    rt.async_resource_class = resource_class;
    const create_hook = node_shared.make_plain_function(
        rt,
        create_hook_body,
        "createHook",
        1,
        state,
    );
    const execution_id = node_shared.make_plain_function(
        rt,
        execution_async_id_body,
        "executionAsyncId",
        0,
        state,
    );
    const trigger_id = node_shared.make_plain_function(
        rt,
        trigger_async_id_body,
        "triggerAsyncId",
        0,
        state,
    );
    const execution_resource = node_shared.make_plain_function(
        rt,
        execution_async_resource_body,
        "executionAsyncResource",
        0,
        state,
    );
    const providers = make_providers(rt);
    const default_object = object.create_plain_object(rt);
    define_storage_getter(rt, default_object, state);
    node_shared.define_data(rt, default_object, "createHook", create_hook, attribute.default_data);
    node_shared.define_data(
        rt,
        default_object,
        "executionAsyncId",
        execution_id,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        default_object,
        "triggerAsyncId",
        trigger_id,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        default_object,
        "executionAsyncResource",
        execution_resource,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        default_object,
        "asyncWrapProviders",
        providers,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        default_object,
        "AsyncResource",
        resource_class,
        attribute.default_data,
    );
    try node_modules.set_export(rt, index, "default", default_object);
    try node_modules.set_export(rt, index, "AsyncLocalStorage", storage_class);
    try node_modules.set_export(rt, index, "createHook", create_hook);
    try node_modules.set_export(rt, index, "executionAsyncId", execution_id);
    try node_modules.set_export(rt, index, "triggerAsyncId", trigger_id);
    try node_modules.set_export(rt, index, "executionAsyncResource", execution_resource);
    try node_modules.set_export(rt, index, "asyncWrapProviders", providers);
    try node_modules.set_export(rt, index, "AsyncResource", resource_class);
}

//
// Makes the shared state: the WeakMaps of instance state, the module's
// symbols and the validators taken from node:internal/errors.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = try make_empty_module_state(rt);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE",
        "ERR_INVALID_THIS",
        "validateFunction",
        "validateObject",
        "validateString",
    };
    for (names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the shared state without its dependency's values, for the unit tests.
//
pub fn make_empty_module_state(rt: *Runtime) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "storageStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "resourceStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "hookStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "scopeStates", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "contextFrameSymbol", make_symbol(rt, "context_frame"));
    for (hook_callback_names) |name| {
        node_shared.state_set(rt, state, hook_symbol_state_name(name), make_symbol(rt, name));
    }
    node_shared.state_set(rt, state, "noPromiseHookSymbol", make_symbol(rt, "kNoPromiseHook"));
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the state name holding the symbol of hook callback `name`.
//
pub fn hook_symbol_state_name(name: []const u8) []const u8 {
    assert(name.len > 0);
    if (std.mem.eql(u8, name, "init")) {
        return "hookInitSymbol";
    }
    if (std.mem.eql(u8, name, "before")) {
        return "hookBeforeSymbol";
    }
    if (std.mem.eql(u8, name, "after")) {
        return "hookAfterSymbol";
    }
    if (std.mem.eql(u8, name, "destroy")) {
        return "hookDestroySymbol";
    }
    assert(std.mem.eql(u8, name, "promiseResolve"));
    return "hookPromiseResolveSymbol";
}

//
// Makes a symbol with the given description, as the module's top level does.
//
pub fn make_symbol(rt: *Runtime, description: []const u8) Value {
    assert(description.len > 0);
    const made = symbol.create_symbol(rt, node_shared.text_value(rt, description));
    assert(value_module.is_symbol(made));
    return made;
}

//
// Defines the AsyncLocalStorage getter on the default export, as node's lazy
// getter defines it: enumerable and configurable, with no setter.
//
pub fn define_storage_getter(rt: *Runtime, target: Value, state: Value) void {
    assert(value_module.is_object(target));
    const key = define.key_of(rt, "AsyncLocalStorage");
    const getter = define.create_function(
        rt,
        storage_getter_body,
        define.accessor_name(rt, key, "get "),
        0,
    );
    define.slots_of(getter)[0] = state;
    object.define_accessor_with_attributes(
        rt,
        target,
        key,
        getter,
        undefined_value,
        attribute.enumerable | attribute.configurable,
    );
}

//
// The AsyncLocalStorage getter of the default export.
//
pub fn storage_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return node_shared.state_get(rt, state, "AsyncLocalStorage");
}

//
// Makes the asyncWrapProviders object: a frozen null-prototype object holding
// each provider's number under its name, enumerable and neither writable nor
// configurable, as node's is.
//
pub fn make_providers(rt: *Runtime) Value {
    const providers = object.create_object(rt, value_module.null_value);
    for (provider_names, 0..) |name, position| {
        node_shared.define_data(
            rt,
            providers,
            name,
            value_module.from_number(@floatFromInt(position)),
            attribute.enumerable,
        );
    }
    _ = object.prevent_extensions(rt, providers) catch {
        rt.pending_exception = undefined_value;
    };
    assert(value_module.is_object(providers));
    return providers;
}

//
// Makes the AsyncLocalStorage class with node's prototype methods in node's
// order: name, disable, enterWith, run, exit, getStore, withScope, and the
// bind and snapshot statics.
//
pub fn create_storage_class(rt: *Runtime, state: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const class = node_shared.create_class(
        rt,
        storage_constructor,
        "AsyncLocalStorage",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "name", storage_name_getter, null, state, false);
    _ = node_shared.define_method_on(rt, prototype, "disable", storage_disable, 0, state, false);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "enterWith",
        storage_enter_with,
        1,
        state,
        false,
    );
    _ = node_shared.define_method_on(rt, prototype, "run", storage_run, 2, state, false);
    _ = node_shared.define_method_on(rt, prototype, "exit", storage_exit, 1, state, false);
    _ = node_shared.define_method_on(rt, prototype, "getStore", storage_get_store, 0, state, false);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "withScope",
        storage_with_scope,
        1,
        state,
        false,
    );
    _ = node_shared.define_static_method(rt, class, "bind", storage_bind, 1, state);
    _ = node_shared.define_static_method(rt, class, "snapshot", storage_snapshot, 0, state);
    assert(value_module.is_object(class));
    return class;
}

//
// Makes the AsyncResource class with node's prototype methods in node's order:
// runInAsyncScope, emitDestroy, asyncId, triggerAsyncId, bind, and the bind
// static.
//
pub fn create_resource_class(rt: *Runtime, state: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const class = node_shared.create_class(
        rt,
        resource_constructor,
        "AsyncResource",
        1,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "runInAsyncScope",
        resource_run_in_scope,
        2,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "emitDestroy",
        resource_emit_destroy,
        0,
        state,
        false,
    );
    _ = node_shared.define_method_on(rt, prototype, "asyncId", resource_async_id, 0, state, false);
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "triggerAsyncId",
        resource_trigger_id,
        0,
        state,
        false,
    );
    _ = node_shared.define_method_on(rt, prototype, "bind", resource_bind, 2, state, false);
    _ = node_shared.define_static_method(rt, class, "bind", resource_bind_static, 3, state);
    assert(value_module.is_object(class));
    return class;
}

//
// Makes the AsyncHook class createHook returns instances of, with enable and
// disable on its prototype. Node does not export the class.
//
pub fn create_hook_class(rt: *Runtime, state: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const class = node_shared.create_class(
        rt,
        hook_constructor,
        "AsyncHook",
        1,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(rt, prototype, "enable", hook_enable, 0, state, false);
    _ = node_shared.define_method_on(rt, prototype, "disable", hook_disable, 0, state, false);
    assert(value_module.is_object(class));
    return class;
}

//
// Makes the RunScope class withScope returns instances of, with dispose and
// Symbol.dispose on its prototype as two functions, as node's are.
//
pub fn create_scope_class(rt: *Runtime, state: Value) Value {
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const class = node_shared.create_class(
        rt,
        scope_constructor,
        "RunScope",
        2,
        prototype,
        0,
        state,
    );
    _ = node_shared.define_method_on(
        rt,
        prototype,
        "dispose",
        scope_dispose,
        0,
        state,
        false,
    );
    const dispose_symbol = define.define_symbol_method(
        rt,
        prototype,
        .dispose,
        scope_dispose,
        0,
        attribute.writable | attribute.configurable,
    );
    define.slots_of(dispose_symbol)[0] = state;
    assert(value_module.is_object(class));
    return class;
}

//
// Returns the state object of an AsyncLocalStorage instance, or null when the
// WeakMap holds none for `this`.
//
pub fn storage_state_or_null(rt: *Runtime, state: Value, this: Value) Thrown!?Value {
    return instance_state_or_null(rt, state, "storageStates", this);
}

//
// Returns the state object of an AsyncResource instance, or null.
//
pub fn resource_state_or_null(rt: *Runtime, state: Value, this: Value) Thrown!?Value {
    return instance_state_or_null(rt, state, "resourceStates", this);
}

//
// Returns the state object of an AsyncHook instance, or null.
//
pub fn hook_state_or_null(rt: *Runtime, state: Value, this: Value) Thrown!?Value {
    return instance_state_or_null(rt, state, "hookStates", this);
}

//
// Returns the state object the WeakMap named `map_name` holds for `this`, or
// null when it holds none or `this` is not an object.
//
pub fn instance_state_or_null(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
) Thrown!?Value {
    assert(map_name.len > 0);
    if (!value_module.is_object(this)) {
        return null;
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return null;
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Throws the TypeError reading private member `member` of `this` throws in
// node when the object's class did not declare it.
//
pub fn throw_private_member(rt: *Runtime, this: Value, member: []const u8) Thrown {
    assert(member.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    if (this == undefined_value or this == value_module.null_value) {
        errors.append_text(rt, &message, "Cannot read properties of ");
        if (this == undefined_value) {
            errors.append_text(rt, &message, "undefined");
        } else {
            errors.append_text(rt, &message, "null");
        }
        errors.append_text(rt, &message, " (reading '");
        errors.append_text(rt, &message, member);
        errors.append_text(rt, &message, "')");
    } else {
        errors.append_text(rt, &message, "Cannot read private member ");
        errors.append_text(rt, &message, member);
        errors.append_text(rt, &message, " from an object whose class did not declare it");
    }
    return errors.throw_built(rt, .type_error, &message);
}

//
// Reads property `name` of `target` as node's code reads it on a value it was
// given: undefined and null throw the reading-properties TypeError naming
// `name`, and other values read through their prototype chain.
//
pub fn read_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (target == undefined_value or target == value_module.null_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Cannot read properties of ");
        if (target == undefined_value) {
            errors.append_text(rt, &message, "undefined");
        } else {
            errors.append_text(rt, &message, "null");
        }
        errors.append_text(rt, &message, " (reading '");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, "')");
        return errors.throw_built(rt, .type_error, &message);
    }
    return node_shared.property(rt, target, name);
}

//
// Calls method `name` of `target`, which node's code names `owner` in the
// error when the property is not a function, as this.getStore and
// storage.enterWith are named.
//
pub fn call_named_method(
    rt: *Runtime,
    target: Value,
    owner: []const u8,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(owner.len > 0);
    assert(name.len > 0);
    const method = try read_property(rt, target, name);
    if (!object.is_callable(method)) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, owner);
        errors.append_text(rt, &message, ".");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " is not a function");
        return errors.throw_built(rt, .type_error, &message);
    }
    return function.call(rt, method, target, arguments);
}

//
// Clones the context Map running now, or makes an empty one, so an enterWith
// changes only the context it installs and work queued in the old context
// keeps the stores it captured.
//
pub fn clone_context(rt: *Runtime) Thrown!Value {
    const current = rt.async_context;
    const map = try node_shared.make_map(rt);
    if (current == undefined_value) {
        return map;
    }
    const copy = node_shared.make_plain_function(
        rt,
        copy_entry_body,
        "copyEntry",
        2,
        map_state(rt, map),
    );
    _ = try node_shared.call_map(rt, current, "forEach", &.{copy});
    return map;
}

//
// Makes a state object holding `map` for copy_entry_body.
//
pub fn map_state(rt: *Runtime, map: Value) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "map", map);
    return state;
}

//
// The forEach callback clone_context copies entries with: (value, key).
//
pub fn copy_entry_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const map = try node_shared.state_get(rt, state, "map");
    _ = try node_shared.call_map(rt, map, "set", &.{ argument(call, 1), argument(call, 0) });
    return undefined_value;
}

//
// The AsyncLocalStorage constructor: options may hold name and defaultValue;
// a non-object options throws ERR_INVALID_ARG_TYPE, as node's validateObject
// does. The name is kept as given, and the name getter gives '' for a falsy
// one, as node's does.
//
pub fn storage_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AsyncLocalStorage");
    const state = node_shared.state_of(call);
    const options = argument(call, 0);
    var name = undefined_value;
    var default_value = undefined_value;
    if (options != undefined_value) {
        const validate = try node_shared.state_get(rt, state, "validateObject");
        _ = try function.call(
            rt,
            validate,
            undefined_value,
            &.{ options, node_shared.text_value(rt, "options") },
        );
        name = try node_shared.property(rt, options, "name");
        default_value = try node_shared.property(rt, options, "defaultValue");
    }
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try node_shared.property(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "name", name);
    node_shared.state_set(rt, held, "defaultValue", default_value);
    const map = try node_shared.state_get(rt, state, "storageStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// The name getter of AsyncLocalStorage.prototype: the name given, or '' when
// it is falsy.
//
pub fn storage_name_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try storage_state_or_null(rt, state, call.this) orelse {
        return throw_private_member(rt, call.this, "#name");
    };
    const name = try node_shared.state_get(rt, held, "name");
    if (!conversions.to_boolean(name)) {
        return node_shared.text_value(rt, "");
    }
    return name;
}

//
// getStore(): the store for this storage in the context running now, or its
// default value when the context holds no entry for it. A context holding an
// entry of undefined gives undefined, not the default, which is how exit and
// run(undefined, ...) read.
//
pub fn storage_get_store(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const context = rt.async_context;
    if (context != undefined_value) {
        const present = try node_shared.call_map(rt, context, "has", &.{call.this});
        if (conversions.to_boolean(present)) {
            return node_shared.call_map(rt, context, "get", &.{call.this});
        }
    }
    const held = try storage_state_or_null(rt, state, call.this) orelse {
        return throw_private_member(rt, call.this, "#defaultValue");
    };
    return node_shared.state_get(rt, held, "defaultValue");
}

//
// run(store, callback, ...args): calls callback with args in a context
// holding store for this storage and returns what callback returns. Node's
// run reads the previous store with this.getStore, installs the store with
// this.enterWith and restores the previous store the same way, so a value
// with those two methods runs too, and a non-function callback throws the
// TypeError Function.prototype.apply throws.
//
pub fn storage_run(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const previous = try call_named_method(rt, call.this, "this", "getStore", &.{});
    _ = try call_named_method(rt, call.this, "this", "enterWith", &.{argument(call, 0)});
    const callback = argument(call, 1);
    var result: Value = undefined_value;
    var thrown: ?Thrown = null;
    if (object.is_callable(callback)) {
        if (function.call(rt, callback, undefined_value, call.arguments[2..])) |value| {
            result = value;
        } else |err| {
            thrown = err;
        }
    } else {
        thrown = throw_apply_not_function(rt, callback);
    }
    _ = try call_named_method(rt, call.this, "this", "enterWith", &.{previous});
    if (thrown) |err| {
        return err;
    }
    return result;
}

//
// exit(callback, ...args): calls callback with no store for this storage, so
// getStore gives undefined there, not the default value. Node's exit is
// this.run(undefined, callback, ...args).
//
pub fn storage_exit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    var arguments: std.ArrayList(Value) = .empty;
    defer arguments.deinit(runtime_state.system_allocator(rt));
    runtime_state.root_values(rt, &arguments.items);
    defer runtime_state.unroot_values(rt, &arguments.items);
    arguments.append(runtime_state.system_allocator(rt), undefined_value) catch {
        return error.Thrown;
    };
    for (call.arguments) |value| {
        arguments.append(runtime_state.system_allocator(rt), value) catch {
            return error.Thrown;
        };
    }
    return call_named_method(rt, call.this, "this", "run", arguments.items);
}

//
// enterWith(store): installs a context holding store for this storage from
// now on, in this execution and the work it starts. The context is a clone,
// so work queued in the context it replaces keeps its stores.
//
pub fn storage_enter_with(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const map = try clone_context(rt);
    _ = try node_shared.call_map(rt, map, "set", &.{ call.this, argument(call, 0) });
    rt.async_context = map;
    rt.async_context_active = true;
    return undefined_value;
}

//
// disable(): removes this storage's entry from the context running now, in
// place, so work queued in that context and snapshots of it give the default
// value too, as node's disable does. A context the disable does not run in
// keeps its store.
//
pub fn storage_disable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const context = rt.async_context;
    if (context != undefined_value) {
        _ = try node_shared.call_map(rt, context, "delete", &.{call.this});
    }
    return undefined_value;
}

//
// withScope(store): returns a RunScope holding store for this storage until
// its dispose restores the store running now.
//
pub fn storage_with_scope(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var scope_class = try node_shared.state_get(rt, state, "RunScope");
    if (scope_class == undefined_value) {
        scope_class = create_scope_class(rt, state);
        node_shared.state_set(rt, state, "RunScope", scope_class);
    }
    return function.construct(rt, scope_class, &.{ call.this, argument(call, 0) }, scope_class);
}

//
// The RunScope constructor: reads the storage's current store, then installs
// the scope's store with enterWith, as node's does.
//
pub fn scope_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "RunScope");
    const state = node_shared.state_of(call);
    const storage = argument(call, 0);
    const previous = try call_named_method(rt, storage, "storage", "getStore", &.{});
    _ = try call_named_method(rt, storage, "storage", "enterWith", &.{argument(call, 1)});
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try node_shared.property(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "storage", storage);
    node_shared.state_set(rt, held, "previous", previous);
    node_shared.state_set(rt, held, "disposed", value_module.false_value);
    const map = try node_shared.state_get(rt, state, "scopeStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// RunScope.prototype.dispose: restores the store withScope replaced, once.
//
pub fn scope_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try instance_state_or_null(rt, state, "scopeStates", call.this) orelse {
        return throw_private_member(rt, call.this, "#disposed");
    };
    const disposed = try node_shared.state_get(rt, held, "disposed");
    if (conversions.to_boolean(disposed)) {
        return undefined_value;
    }
    node_shared.state_set(rt, held, "disposed", value_module.true_value);
    const storage = try node_shared.state_get(rt, held, "storage");
    const previous = try node_shared.state_get(rt, held, "previous");
    _ = try call_named_method(rt, storage, "storage", "enterWith", &.{previous});
    return undefined_value;
}

//
// AsyncLocalStorage.bind(fn): returns a function that calls fn in the context
// running now, with the this and arguments it is called with. Node makes an
// AsyncResource of type fn.name, or bound-anonymous-fn for an unnamed fn, and
// binds fn to it, so the name is read before fn is validated.
//
pub fn storage_bind(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    const name = try read_property(rt, target, "name");
    try validate_function(rt, state, target, "fn");
    var type_value = name;
    if (!conversions.to_boolean(name)) {
        type_value = node_shared.text_value(rt, "bound-anonymous-fn");
    }
    const resource = try make_resource(rt, state, type_value);
    return make_bound(rt, state, resource, target, undefined_value);
}

//
// AsyncLocalStorage.snapshot(): returns a function that calls its callback in
// the context running now, as an AsyncResource of type bound-anonymous-fn.
//
pub fn storage_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const resource = try make_resource(rt, state, node_shared.text_value(rt, "bound-anonymous-fn"));
    const callback = node_shared.make_plain_function(
        rt,
        snapshot_callback_body,
        "",
        1,
        state,
    );
    return make_bound(rt, state, resource, callback, undefined_value);
}

//
// The function snapshot binds: calls its first argument with the rest and no
// this, in the resource's scope the bound function entered.
//
pub fn snapshot_callback_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_type_error(rt, "cb is not a function");
    }
    return function.call(rt, callback, undefined_value, call.arguments[1..]);
}

//
// Makes an AsyncResource of the given type through the class in the state,
// capturing the context running now.
//
pub fn make_resource(rt: *Runtime, state: Value, type_value: Value) Thrown!Value {
    const resource_class = try node_shared.state_get(rt, state, "AsyncResource");
    assert(value_module.is_object(resource_class));
    return function.construct(rt, resource_class, &.{type_value}, resource_class);
}

//
// Makes the bound function of a bind: named bound, with the target's length,
// calling the target in the resource's scope with the fixed this when one is
// given and the call's this otherwise, as node's bound function does.
//
pub fn make_bound(
    rt: *Runtime,
    state: Value,
    resource: Value,
    target: Value,
    fixed_this: Value,
) Thrown!Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "target", target);
    node_shared.state_set(rt, held, "resource", resource);
    node_shared.state_set(rt, held, "fixedThis", fixed_this);
    node_shared.state_set(rt, held, "moduleState", state);
    const length_value = try read_property(rt, target, "length");
    var length: u32 = 0;
    if (value_module.is_number(length_value)) {
        const number = value_module.to_number_unchecked(length_value);
        if (number >= 0 and number <= 4294967295) {
            length = @intFromFloat(number);
        }
    }
    var bound_name: []const u8 = "bound";
    if (fixed_this != undefined_value) {
        bound_name = "bound runInAsyncScope";
    }
    const bound = node_shared.make_plain_function(rt, bound_body, bound_name, length, held);
    if (value_module.is_number(length_value)) {
        const number = value_module.to_number_unchecked(length_value);
        if (number != @as(f64, @floatFromInt(length))) {
            object.define_property_with_attributes(
                rt,
                bound,
                define.key_of(rt, "length"),
                length_value,
                attribute.configurable,
            );
        }
    }
    assert(value_module.is_object(bound));
    return bound;
}

//
// The bound function bind returns: calls its target in its resource's scope.
//
pub fn bound_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const target = try node_shared.state_get(rt, held, "target");
    const resource = try node_shared.state_get(rt, held, "resource");
    const fixed_this = try node_shared.state_get(rt, held, "fixedThis");
    const state = try node_shared.state_get(rt, held, "moduleState");
    var this_value = call.this;
    if (fixed_this != undefined_value) {
        this_value = fixed_this;
    }
    return run_in_resource_scope(rt, state, resource, target, this_value, call.arguments);
}

//
// Throws the TypeError Function.prototype.apply throws for a non-function, as
// node's run and runInAsyncScope do when their callback is not a function.
//
pub fn throw_apply_not_function(rt: *Runtime, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Function.prototype.apply was called on ");
    append_apply_value(rt, &message, value);
    errors.append_text(rt, &message, ", which is ");
    errors.append_text(rt, &message, article_of(value));
    errors.append_text(rt, &message, " and not a function");
    return errors.throw_built(rt, .type_error, &message);
}

//
// Appends a value to an apply error message the way V8 writes it.
//
pub fn append_apply_value(rt: *Runtime, message: *errors.MessageText, value: Value) void {
    if (value == undefined_value) {
        errors.append_text(rt, message, "undefined");
        return;
    }
    if (value == value_module.null_value) {
        errors.append_text(rt, message, "null");
        return;
    }
    if (value_module.is_symbol(value)) {
        errors.append_text(rt, message, "Symbol(");
        errors.append_string(rt, message, symbol.description_of(value));
        errors.append_text(rt, message, ")");
        return;
    }
    if (value_module.is_object(value)) {
        errors.append_text(rt, message, "#<Object>");
        return;
    }
    const text = conversions.to_string(rt, value) catch {
        rt.pending_exception = undefined_value;
        errors.append_text(rt, message, "value");
        return;
    };
    errors.append_string(rt, message, text);
}

//
// Returns the article phrase of the apply error for a value's type.
//
pub fn article_of(value: Value) []const u8 {
    if (value == undefined_value) {
        return "undefined";
    }
    if (value == value_module.null_value) {
        return "null";
    }
    if (value_module.is_number(value)) {
        return "a number";
    }
    if (value_module.is_string(value)) {
        return "a string";
    }
    if (value_module.is_boolean(value)) {
        return "a boolean";
    }
    if (value_module.is_symbol(value)) {
        return "a symbol";
    }
    if (value_module.is_bigint(value)) {
        return "a bigint";
    }
    return "an object";
}

//
// Validates that `value` is a function, as node's validateFunction does for
// the argument named `name`.
//
pub fn validate_function(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    assert(name.len > 0);
    const validate = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(
        rt,
        validate,
        undefined_value,
        &.{ value, node_shared.text_value(rt, name) },
    );
}

//
// The AsyncResource constructor: type must be a string, options may hold
// triggerAsyncId and requireManualDestroy, and a number options is the
// triggerAsyncId. The resource gets the next async id, its symbols are set,
// and then the hooks' init callbacks run, as node's do.
//
pub fn resource_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AsyncResource");
    const state = node_shared.state_of(call);
    const type_value = argument(call, 0);
    const validate = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(
        rt,
        validate,
        undefined_value,
        &.{ type_value, node_shared.text_value(rt, "type") },
    );
    var trigger_value = value_module.from_number(@floatFromInt(rt.async_execution_id));
    var manual_destroy = false;
    const options = argument(call, 1);
    if (options != undefined_value) {
        if (value_module.is_number(options)) {
            trigger_value = options;
        } else {
            const first_read = try read_property(rt, options, "triggerAsyncId");
            _ = first_read;
            const given_trigger = try read_property(rt, options, "triggerAsyncId");
            const given_manual = try read_property(rt, options, "requireManualDestroy");
            manual_destroy = conversions.to_boolean(given_manual);
            if (given_trigger != undefined_value) {
                trigger_value = given_trigger;
            }
        }
    }
    const trigger_id = try validate_async_id(rt, trigger_value);
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try node_shared.property(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    const async_id: i64 = @intCast(rt.async_next_id);
    rt.async_next_id += 1;
    const context_frame_symbol = try node_shared.state_get(rt, state, "contextFrameSymbol");
    async_context.define_symbol_data(rt, instance, context_frame_symbol, rt.async_context);
    async_context.define_symbol_data(
        rt,
        instance,
        async_context.id_symbol(rt),
        value_module.from_number(@floatFromInt(async_id)),
    );
    async_context.define_symbol_data(rt, instance, async_context.trigger_symbol(rt), trigger_value);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "type", type_value);
    node_shared.state_set(rt, held, "destroyed", value_module.false_value);
    var manual_value = value_module.false_value;
    if (manual_destroy) {
        manual_value = value_module.true_value;
    }
    node_shared.state_set(rt, held, "requireManualDestroy", manual_value);
    const map = try node_shared.state_get(rt, state, "resourceStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    const type_text = try conversions.to_string(rt, type_value);
    var type_buffer: errors.MessageText = .empty;
    defer type_buffer.deinit(runtime_state.system_allocator(rt));
    errors.append_string(rt, &type_buffer, type_text);
    async_context.notify_init(rt, async_id, type_buffer.items, trigger_id, instance);
    return instance;
}

//
// Validates a triggerAsyncId value: a number, an integer, from -1 to the
// largest safe integer, as node's validateAsyncId does, and returns it.
// Anything else throws ERR_INVALID_ASYNC_ID.
//
pub fn validate_async_id(rt: *Runtime, value: Value) Thrown!i64 {
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        const largest_safe: f64 = 9007199254740991;
        if (number >= -1 and number <= largest_safe and number == @floor(number)) {
            return @intFromFloat(number);
        }
    }
    return throw_invalid_async_id(rt, value);
}

//
// Throws ERR_INVALID_ASYNC_ID for a triggerAsyncId value.
//
pub fn throw_invalid_async_id(rt: *Runtime, value: Value) Thrown {
    const constructor = runtime_state.intrinsic(rt, .range_error_constructor);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid triggerAsyncId value: ");
    if (value_module.is_string(value)) {
        errors.append_string(rt, &message, value);
    } else {
        inspect_module.inspect(rt, &message, value) catch {
            rt.pending_exception = undefined_value;
            errors.append_text(rt, &message, "value");
        };
    }
    const text = string.string_from_wtf8(rt, message.items);
    const made = function.construct(rt, constructor, &.{text}, constructor) catch {
        return error.Thrown;
    };
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ERR_INVALID_ASYNC_ID"),
        attribute.default_data,
    );
    return runtime_state.throw_value(rt, made);
}

//
// asyncId(): the resource's async id, read from its symbol as node's is, so a
// value that is not a resource gives undefined.
//
pub fn resource_async_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return async_context.symbol_data(rt, call.this, async_context.id_symbol(rt));
}

//
// triggerAsyncId(): the id that triggered the resource, from its symbol.
//
pub fn resource_trigger_id(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return async_context.symbol_data(rt, call.this, async_context.trigger_symbol(rt));
}

//
// emitDestroy(): queues the hooks' destroy callbacks for the resource and
// returns the resource. Node queues them on every call, so calling it twice
// calls the destroy callbacks twice.
//
pub fn resource_emit_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const id_value = async_context.symbol_data(rt, call.this, async_context.id_symbol(rt));
    if (value_module.is_number(id_value)) {
        const async_id: i64 = @intFromFloat(value_module.to_number_unchecked(id_value));
        if (async_id != 0) {
            async_context.queue_destroy(rt, async_id);
        }
    }
    return call.this;
}

//
// runInAsyncScope(fn, thisArg, ...args): calls fn in the resource's scope:
// its context, its async id as the execution id, and itself as the execution
// resource, with the hooks' before and after callbacks around the call. A
// non-function fn throws the apply TypeError, as node's does. Node ends the
// program when this is not a resource; jsn throws ERR_INVALID_THIS instead,
// as docs/async-hooks.md records.
//
pub fn resource_run_in_scope(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try resource_state_or_null(rt, state, call.this);
    if (held == null) {
        return node_shared.throw_invalid_this(rt, state, "AsyncResource");
    }
    var rest: []const Value = &.{};
    if (call.arguments.len > 2) {
        rest = call.arguments[2..];
    }
    return run_in_resource_scope(
        rt,
        state,
        call.this,
        argument(call, 0),
        argument(call, 1),
        rest,
    );
}

//
// Runs `target` in `resource`'s scope and returns what it returns.
//
pub fn run_in_resource_scope(
    rt: *Runtime,
    state: Value,
    resource: Value,
    target: Value,
    this_value: Value,
    arguments: []const Value,
) Thrown!Value {
    const context_frame_symbol = try node_shared.state_get(rt, state, "contextFrameSymbol");
    const context = async_context.symbol_data(rt, resource, context_frame_symbol);
    const id_value = async_context.symbol_data(rt, resource, async_context.id_symbol(rt));
    const trigger_value = async_context.symbol_data(rt, resource, async_context.trigger_symbol(rt));
    var async_id: i64 = 0;
    if (value_module.is_number(id_value)) {
        async_id = @intFromFloat(value_module.to_number_unchecked(id_value));
    }
    var trigger_id: i64 = 0;
    if (value_module.is_number(trigger_value)) {
        trigger_id = @intFromFloat(value_module.to_number_unchecked(trigger_value));
    }
    const previous = async_context.enter(rt, .{
        .context = context,
        .id = async_id,
        .trigger_id = trigger_id,
        .resource = resource,
    });
    if (async_id != 0) {
        async_context.notify_before(rt, async_id);
    }
    var result: Value = undefined_value;
    var thrown: ?Thrown = null;
    if (object.is_callable(target)) {
        if (function.call(rt, target, this_value, arguments)) |value| {
            result = value;
        } else |err| {
            thrown = err;
        }
    } else {
        thrown = throw_apply_not_function(rt, target);
    }
    if (async_id != 0) {
        async_context.notify_after(rt, async_id);
    }
    async_context.restore(rt, previous);
    if (thrown) |err| {
        return err;
    }
    return result;
}

//
// AsyncResource.prototype.bind(fn, thisArg): returns a function that calls fn
// in this resource's scope.
//
pub fn resource_bind(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    try validate_function(rt, state, target, "fn");
    return make_bound(rt, state, call.this, target, argument(call, 1));
}

//
// AsyncResource.bind(fn, type, thisArg): makes a resource of `type` and
// returns a function that calls fn in its scope. The type defaults to the
// function's name, read before fn is validated, as node's default parameter
// reads it, and a falsy type gives the name too.
//
pub fn resource_bind_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const target = argument(call, 0);
    const name = try read_property(rt, target, "name");
    try validate_function(rt, state, target, "fn");
    var type_value = argument(call, 1);
    if (!conversions.to_boolean(type_value)) {
        type_value = name;
    }
    const resource = try make_resource(rt, state, type_value);
    return make_bound(rt, state, resource, target, argument(call, 2));
}

//
// createHook(callbacks): makes an AsyncHook, as node's does.
//
pub fn create_hook_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const hook_class = try node_shared.state_get(rt, state, "AsyncHook");
    return function.construct(rt, hook_class, &.{argument(call, 0)}, hook_class);
}

//
// The AsyncHook constructor: reads and validates the callbacks, in node's
// order, and records them on the instance under node's symbols and in the
// hook record the dispatch reads. A callback that is present and not a
// function throws ERR_ASYNC_CALLBACK.
//
pub fn hook_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "AsyncHook");
    const state = node_shared.state_of(call);
    const callbacks = argument(call, 0);
    if (callbacks == undefined_value or callbacks == value_module.null_value) {
        return throw_destructure(rt, callbacks);
    }
    const record = object.create_plain_object(rt);
    var values: [hook_callback_names.len]Value = undefined;
    for (hook_callback_names, 0..) |name, position| {
        const callback = try read_property(rt, callbacks, name);
        if (callback != undefined_value and !object.is_callable(callback)) {
            return throw_async_callback(rt, name);
        }
        values[position] = callback;
        node_shared.define_data(rt, record, name, callback, attribute.default_data);
    }
    node_shared.define_data(
        rt,
        record,
        "enabled",
        value_module.false_value,
        attribute.default_data,
    );
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        try node_shared.property(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    for (hook_callback_names, 0..) |name, position| {
        const key = try node_shared.state_get(rt, state, hook_symbol_state_name(name));
        async_context.define_symbol_data(rt, instance, key, values[position]);
    }
    const no_promise_key = try node_shared.state_get(rt, state, "noPromiseHookSymbol");
    var no_promise = value_module.false_value;
    if (values[hook_callback_names.len - 1] == undefined_value) {
        no_promise = value_module.true_value;
    }
    async_context.define_symbol_data(rt, instance, no_promise_key, no_promise);
    if (rt.async_hooks == undefined_value) {
        rt.async_hooks = node_shared.make_array(rt);
    }
    _ = try node_shared.array_push(rt, rt.async_hooks, record);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "record", record);
    const map = try node_shared.state_get(rt, state, "hookStates");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    return instance;
}

//
// Throws the TypeError destructuring undefined or null throws in createHook.
//
pub fn throw_destructure(rt: *Runtime, value: Value) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Cannot destructure property 'init' of '");
    if (value == value_module.null_value) {
        errors.append_text(rt, &message, "object null' as it is null.");
    } else {
        errors.append_text(rt, &message, "undefined' as it is undefined.");
    }
    return errors.throw_built(rt, .type_error, &message);
}

//
// Throws ERR_ASYNC_CALLBACK for a hook callback that is not a function.
//
pub fn throw_async_callback(rt: *Runtime, name: []const u8) Thrown {
    assert(name.len > 0);
    const constructor = runtime_state.intrinsic(rt, .type_error_constructor);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "hook.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " must be a function");
    const text = string.string_from_wtf8(rt, message.items);
    const made = function.construct(rt, constructor, &.{text}, constructor) catch {
        return error.Thrown;
    };
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, "ERR_ASYNC_CALLBACK"),
        attribute.default_data,
    );
    return runtime_state.throw_value(rt, made);
}

//
// AsyncHook.prototype.enable: enables the hook and returns it. A value that
// is not a hook is returned as it is, as node's enable does.
//
pub fn hook_enable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try hook_state_or_null(rt, state, call.this);
    if (held) |given| {
        const record = try node_shared.state_get(rt, given, "record");
        const enabled = try node_shared.property(rt, record, "enabled");
        if (!conversions.to_boolean(enabled)) {
            try sync_hook_record(rt, state, call.this, record);
            try node_shared.set_property(rt, record, "enabled", value_module.true_value);
            rt.async_hooks_enabled += 1;
        }
    }
    return call.this;
}

//
// AsyncHook.prototype.disable: disables the hook and returns it.
//
pub fn hook_disable(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try hook_state_or_null(rt, state, call.this);
    if (held) |given| {
        const record = try node_shared.state_get(rt, given, "record");
        const enabled = try node_shared.property(rt, record, "enabled");
        if (conversions.to_boolean(enabled)) {
            try node_shared.set_property(rt, record, "enabled", value_module.false_value);
            rt.async_hooks_enabled -= 1;
        }
    }
    return call.this;
}

//
// Copies a hook instance's symbol callbacks into its dispatch record, so a
// callback replaced through the symbol before enabling is the one called.
//
pub fn sync_hook_record(rt: *Runtime, state: Value, instance: Value, record: Value) Thrown!void {
    for (hook_callback_names) |name| {
        const key = try node_shared.state_get(rt, state, hook_symbol_state_name(name));
        const callback = async_context.symbol_data(rt, instance, key);
        try node_shared.set_property(rt, record, name, callback);
    }
}

//
// executionAsyncId(): the async id running now.
//
pub fn execution_async_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return value_module.from_number(@floatFromInt(rt.async_execution_id));
}

//
// triggerAsyncId(): the id that triggered the execution running now.
//
pub fn trigger_async_id_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return value_module.from_number(@floatFromInt(rt.async_trigger_id));
}

//
// executionAsyncResource(): the resource running now. Where the execution has
// no resource object of its own, as the main script and a promise reaction
// with no hook enabled do not, it is an empty object made for that execution
// and kept for it.
//
pub fn execution_async_resource_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    if (rt.async_execution_resource == undefined_value) {
        rt.async_execution_resource = object.create_plain_object(rt);
    }
    return rt.async_execution_resource;
}

test {
    _ = @import("node-async-hooks.test.zig");
}

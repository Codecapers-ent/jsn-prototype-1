//
// Implements node:internal/commonjs in Zig: the CommonJS loader, `require`, `module` and
// the module cache, for the CommonJS modules jsn compiles ahead of time. The compiler
// compiles each CommonJS module as an ES module whose body calls this module's default
// export with its import.meta, a function that maps each specifier the module requires
// with a string literal to the index of the module it names, and the function holding
// the module's code (see src/lib/commonjs.zig). That gives the module its `module`
// object, and `require` then evaluates the module it names through the module
// records, which run the module's compiled code the first time. The loader's tables,
// cache and stack live in one state object every function here holds in its first slot,
// as the module-level variables of the JavaScript module held them, and the node:path
// default export the module depends on is read from that state, its methods read at
// call time as the JavaScript module read them. node-modules.zig evaluates the module
// by calling evaluate_commonjs here. docs/module-formats.md explains the loader and
// docs/node-modules.md explains how built-in modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const iteration = @import("../iteration.zig");
const import_attributes = @import("../import-attributes.zig");
const module_namespace = @import("../module-namespace.zig");
const module_records = @import("../module-records.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const operators = @import("../operators.zig");
const platform_module = @import("../platform.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const regexp_builtins = @import("regexp.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The built-in modules a program can require, as node:module's builtinModules lists
// them: Node 26's list of its built-in modules, whether jsn gives them yet or not,
// without those node deprecates, which jsn leaves out: _http_* (DEP0199), _tls_common
// and _tls_wrap (DEP0192), constants (DEP0008), domain (DEP0032), punycode (DEP0040)
// and sys (DEP0025). The order is node's, and the array made from the list is the one
// builtinModules export, Module.builtinModules and isBuiltin all read.
//
pub const builtin_module_names = [_][]const u8{
    "_stream_duplex", "_stream_passthrough", "_stream_readable", "_stream_transform",
    "_stream_wrap", "_stream_writable", "assert", "assert/strict", "async_hooks",
    "buffer", "child_process", "cluster", "console", "crypto", "dgram",
    "diagnostics_channel", "dns", "dns/promises", "events", "fs", "fs/promises", "http",
    "http2", "https", "inspector", "inspector/promises", "module", "net", "os", "path",
    "path/posix", "path/win32", "perf_hooks", "process", "querystring", "readline",
    "readline/promises", "repl", "stream", "stream/consumers", "stream/promises",
    "stream/web", "string_decoder", "timers", "timers/promises", "tls", "trace_events",
    "tty", "url", "util", "util/types", "v8", "vm", "wasi", "worker_threads", "zlib",
};

//
// The modules node has only under the node: scheme, which isBuiltin accepts with the
// scheme and builtinModules does not list.
//
pub const scheme_only_module_names = [_][]const u8{
    "node:sea", "node:sqlite", "node:test", "node:test/reporters",
};

//
// One for-of loop in progress: the iterator record iteration.zig made for it, which
// stepping and closing act on. A loop that returns early closes it, as for-of does,
// and a loop that throws closes it without replacing the thrown value.
//
pub const ForOf = struct {
    //
    // The iterator record of the loop, holding the iterator and its next method.
    //
    record: Value,
};

//
// The outcome of evaluating a required module inside the require stack: either the
// exports of a CommonJS module whose factory ran again, or the namespace of the module
// the module records evaluated.
//
pub const RequireOutcome = struct {
    //
    // Whether the factory of a CommonJS module ran, so factory_exports is the result.
    //
    from_factory: bool,

    //
    // The exports the factory left, when from_factory is set.
    //
    factory_exports: Value,

    //
    // The namespace of the evaluated module, when from_factory is not set.
    //
    namespace: Value,
};

//
// Fills node:internal/commonjs's exports in their order: registerRequires,
// builtinModules, Module, nodeModulePaths, the loader as the default export, isBuiltin
// and createRequire. The one dependency is node:path, whose default export the loader
// reads its path methods from at call time.
//
pub fn evaluate_commonjs(rt: *Runtime, index: u64) Thrown!void {
    const path = try node_modules.dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(path));
    const state = try make_loader_state(rt, path);
    assert(value_module.is_object(state));
    const names = [_][]const u8{
        "registerRequires", "builtinModules", "Module", "nodeModulePaths",
        "default",          "isBuiltin",      "createRequire", "registerWorkers",
    };
    const state_names = [_][]const u8{
        "registerRequires", "builtinModules", "Module", "nodeModulePaths",
        "loader",           "isBuiltin",      "createRequire", "registerWorkers",
    };
    // Unrolled, so each name is a label: exporting a function names nothing, and an import of
    // it names it (docs/tree-shaking.md).
    inline for (names, state_names) |name, state_name| {
        // Reading a state value under another name than the export's, as the loader is the
        // default export, names it.
        const read = if (comptime std.mem.eql(u8, name, state_name)) runtime_state.label(state_name) else state_name;
        const value = try state_value(rt, state, read);
        assert(value != undefined_value);
        try node_modules.set_export(rt, index, runtime_state.label(name), value);
    }
}

//
// Makes the loader's state object and everything the JavaScript module made at its top
// level, in its order: the registry, cache, require stack, table key, main module and
// ES module require tables, registerRequires, builtinModules, the scheme-only list, the
// parents WeakMap, the Module constructor with its prototype require and its _cache and
// builtinModules properties, nodeModulePaths, the factories table, the loader with its
// finish and named properties, isBuiltin and createRequire. The state holds each of
// them under its name, and every function holds the state in its first slot. Returns
// the state.
//
pub fn make_loader_state(rt: *Runtime, path: Value) Thrown!Value {
    assert(value_module.is_object(path));
    const state = node_shared.make_state(rt);
    set_state_value(rt, state, "path", path);
    set_state_value(rt, state, "registry", try make_map(rt));
    const cache = object.create_object(rt, null_value);
    set_state_value(rt, state, "cache", cache);
    set_state_value(rt, state, "requireStack", node_shared.make_array(rt));
    set_state_value(rt, state, "tableKey", try make_table_key(rt));
    set_state_value(rt, state, "mainModule", undefined_value);
    set_state_value(rt, state, "esmTables", try make_map(rt));
    const register_requires_function = node_shared.make_plain_function(
        rt,
        register_requires_body,
        "registerRequires",
        2,
        state,
    );
    set_state_value(rt, state, "registerRequires", register_requires_function);
    const register_workers_function = node_shared.make_plain_function(
        rt,
        register_workers_body,
        "registerWorkers",
        2,
        state,
    );
    set_state_value(rt, state, "registerWorkers", register_workers_function);
    const builtin_modules = make_text_array(rt, &builtin_module_names);
    set_state_value(rt, state, "builtinModules", builtin_modules);
    const scheme_only = make_text_array(rt, &scheme_only_module_names);
    set_state_value(rt, state, "schemeOnlyModules", scheme_only);
    set_state_value(rt, state, "parents", try make_weak_map(rt));
    const constructor = try create_module_constructor(
        rt,
        state,
        cache,
        builtin_modules,
    );
    set_state_value(rt, state, "Module", constructor);
    const paths_function = node_shared.make_plain_function(
        rt,
        node_module_paths_body,
        "nodeModulePaths",
        1,
        state,
    );
    set_state_value(rt, state, "nodeModulePaths", paths_function);
    set_state_value(rt, state, "factories", try make_map(rt));
    const loader_function = try create_loader_function(rt, state);
    set_state_value(rt, state, "loader", loader_function);
    const is_builtin_function = node_shared.make_plain_function(
        rt,
        is_builtin_body,
        "isBuiltin",
        1,
        state,
    );
    set_state_value(rt, state, "isBuiltin", is_builtin_function);
    // Kept only when something names createRequire, as node:module does; exporting it names
    // nothing (docs/tree-shaking.md).
    const create_require_function = node_shared.make_plain_function_of_code(
        rt,
        define.kept_code("createRequire", create_require_body, @src()),
        runtime_state.label("createRequire"),
        1,
        state,
    );
    set_state_value(rt, state, "createRequire", create_require_function);
    assert(value_module.is_object(state));
    assert(try state_value(rt, state, "Module") == constructor);
    return state;
}

//
// Makes the Module constructor, a function of length 0 because its id parameter has a
// default, with require on its prototype and _cache and builtinModules assigned on it
// in that order, as the JavaScript module assigned them. Returns the constructor.
//
pub fn create_module_constructor(
    rt: *Runtime,
    state: Value,
    cache: Value,
    builtin_modules: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(cache));
    assert(value_module.is_object(builtin_modules));
    const constructor = node_shared.make_plain_function(rt, module_body, "Module", 0, state);
    const prototype = try read_property(rt, constructor, "prototype");
    assert(value_module.is_object(prototype));
    const require_function = node_shared.make_plain_function(
        rt,
        module_require_body,
        "require",
        1,
        state,
    );
    try assign_property(rt, prototype, "require", require_function);
    try assign_property(rt, constructor, "_cache", cache);
    try assign_property(rt, constructor, "builtinModules", builtin_modules);
    assert(object.is_constructor(constructor));
    return constructor;
}

//
// Makes the loader function, of length 3, with finish and named assigned on it in that
// order, as the JavaScript module assigned them. Returns the loader.
//
pub fn create_loader_function(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const made = node_shared.make_plain_function(rt, loader_body, "loader", 3, state);
    const finish = node_shared.make_plain_function(rt, loader_finish_body, "finish", 1, state);
    try assign_property(rt, made, "finish", finish);
    const named = node_shared.make_plain_function(rt, loader_named_body, "named", 2, state);
    try assign_property(rt, made, "named", named);
    // The worker table a wrapped CommonJS module registers, as an ES module does through
    // the registerWorkers export.
    const register_workers = try state_value(rt, state, "registerWorkers");
    try assign_property(rt, made, "registerWorkers", register_workers);
    assert(object.is_constructor(made));
    assert(try read_property(rt, made, "finish") == finish);
    return made;
}

//
// Returns the value the loader state, or a held object of the same kind, holds under
// `name`.
//
pub fn state_value(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    return node_shared.state_get(rt, state, name);
}

//
// Stores `value` in the loader state, or a held object of the same kind, under `name`.
//
pub inline fn set_state_value(rt: *Runtime, state: Value, comptime name: []const u8, value: Value) void {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    // Setting a state value names nothing, so its name is a label (docs/tree-shaking.md).
    node_shared.state_set(rt, state, runtime_state.label(name), value);
}

//
// Returns the loader state a held object belongs to, from its moduleState entry.
//
pub fn loader_state_of_held(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const state = try state_value(rt, held, "moduleState");
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the node:path default export the loader state holds, whose methods the
// loader reads at call time.
//
pub fn path_of_state(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const path = try state_value(rt, state, "path");
    assert(value_module.is_object(path));
    return path;
}

//
// Reads method `name` of the node:path object, as the JavaScript module read it before
// evaluating the call's arguments, and returns the method.
//
pub fn read_path_method(rt: *Runtime, state: Value, name: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name.len > 0);
    const path = try path_of_state(rt, state);
    return read_property(rt, path, name);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does, on an object
// or a primitive, throwing for undefined and null.
//
pub fn read_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return conversions.get_value_property(rt, target, define.key_of(rt, name));
}

//
// Returns the property of `target` the key `key` names, converting the key as a
// computed property access does.
//
pub fn read_key(rt: *Runtime, target: Value, key: Value) Thrown!Value {
    assert(target != value_module.empty_value);
    assert(key != value_module.empty_value);
    const property_key = try conversions.to_property_key(rt, key);
    return conversions.get_value_property(rt, target, property_key);
}

//
// Assigns `value` to property `name` of `target`, as a strict-mode assignment does,
// throwing when the assignment fails.
//
pub fn assign_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value != value_module.exception_value);
    try assign_key(rt, target, define.key_of(rt, name), value);
}

//
// Assigns `value` to the property of `target` the key `key` names, as a strict-mode
// computed assignment does: undefined and null throw, a primitive assigns through its
// wrapper with the primitive as receiver, and a failed assignment throws.
//
pub fn assign_key(rt: *Runtime, target: Value, key: Value, value: Value) Thrown!void {
    assert(key != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (value_module.is_nullish(target)) {
        return errors.throw_property_of_nullish(rt, target, key, "set");
    }
    const property_key = try conversions.to_property_key(rt, key);
    if (value_module.is_object(target)) {
        try object.set_property(rt, target, property_key, value);
        return;
    }
    const wrapper = try conversions.to_object(rt, target);
    const succeeded = try object.set(rt, wrapper, property_key, value, target);
    if (!succeeded) {
        return errors.throw_read_only_assignment(rt, property_key, target);
    }
}

//
// Deletes the property of `target` the key `key` names, as a strict-mode delete does,
// throwing when the property cannot be deleted.
//
pub fn delete_key(rt: *Runtime, target: Value, key: Value) Thrown!void {
    assert(target != value_module.empty_value);
    assert(key != value_module.empty_value);
    const wrapper = try conversions.to_object(rt, target);
    const property_key = try conversions.to_property_key(rt, key);
    const deleted = try object.delete(rt, wrapper, property_key);
    if (!deleted) {
        return errors.throw_delete_failure(rt, property_key, target);
    }
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`, as a
// method call in JavaScript does, and returns what it returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(target != value_module.empty_value);
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls the collection the loader state holds under `collection_name`, a Map or
// WeakMap, by its method `name` with `arguments`, reading the method from the
// collection as the JavaScript module read it, and returns what it returns.
//
pub fn call_collection(
    rt: *Runtime,
    state: Value,
    collection_name: []const u8,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(collection_name.len > 0);
    assert(name.len > 0);
    const collection = try state_value(rt, state, collection_name);
    assert(value_module.is_object(collection));
    return call_method(rt, collection, name, arguments);
}

//
// Returns whether `value` is truthy, as a condition in JavaScript tests it.
//
pub fn is_truthy(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    return conversions.to_boolean(value);
}

//
// Returns the number value of `number`.
//
pub fn number_value(number: f64) Value {
    const made = value_module.from_number(number);
    assert(value_module.is_number(made));
    return made;
}

//
// Returns the typeof name of `value`: "undefined", "object", "boolean", "number",
// "string", "symbol", "bigint" or "function".
//
pub fn type_name_of(value: Value) []const u8 {
    assert(value != value_module.empty_value);
    if (value == undefined_value) {
        return "undefined";
    }
    if (value == null_value) {
        return "object";
    }
    if (value_module.is_boolean(value)) {
        return "boolean";
    }
    if (value_module.is_number(value)) {
        return "number";
    }
    if (value_module.is_string(value)) {
        return "string";
    }
    if (value_module.is_symbol(value)) {
        return "symbol";
    }
    if (value_module.is_bigint(value)) {
        return "bigint";
    }
    assert(value_module.is_object(value));
    if (object.is_callable(value)) {
        return "function";
    }
    return "object";
}

//
// Converts `value` to a string as a template substitution does, so a symbol throws and
// an object's toString runs, and returns the string.
//
pub fn template_text(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    return text;
}

//
// Joins the strings `left` and `right` and returns the joined string.
//
pub fn join_text(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    assert(value_module.is_string(left));
    assert(value_module.is_string(right));
    const joined = try string.concat(rt, left, right);
    assert(value_module.is_string(joined));
    return joined;
}

//
// Joins the string `left` with the words `right` and returns the joined string.
//
pub fn append_words(rt: *Runtime, left: Value, right: []const u8) Thrown!Value {
    assert(value_module.is_string(left));
    return join_text(rt, left, node_shared.text_value(rt, right));
}

//
// Joins the words `left` with the string `right` and returns the joined string.
//
pub fn prepend_words(rt: *Runtime, left: []const u8, right: Value) Thrown!Value {
    assert(value_module.is_string(right));
    return join_text(rt, node_shared.text_value(rt, left), right);
}

//
// Makes an array holding the strings of `names` in order, as an array literal of
// string literals made one.
//
pub fn make_text_array(rt: *Runtime, names: []const []const u8) Value {
    const made = node_shared.make_array(rt);
    for (names) |name| {
        array_module.append(rt, made, node_shared.text_value(rt, name));
    }
    assert(array_module.length_of(made) == names.len);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes an array holding `values` in order, as an array literal made one.
//
pub fn make_value_array(rt: *Runtime, values: []const Value) Value {
    const made = array_module.create_array_from(rt, values);
    assert(array_module.length_of(made) == values.len);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a Map with the global Map constructor read at evaluation time, as the
// JavaScript module made its tables at its top level.
//
pub fn make_map(rt: *Runtime) Thrown!Value {
    const constructor = try node_shared.read_global(rt, "Map");
    assert(constructor != undefined_value);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a WeakMap with the global WeakMap constructor read at evaluation time, as the
// JavaScript module made its parents table at its top level.
//
pub fn make_weak_map(rt: *Runtime) Thrown!Value {
    const constructor = try node_shared.read_global(rt, "WeakMap");
    assert(constructor != undefined_value);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the symbol a module's require table is kept under, with the global Symbol
// function read at evaluation time and the description the JavaScript module gave it.
//
pub fn make_table_key(rt: *Runtime) Thrown!Value {
    const symbol_function = try node_shared.read_global(rt, "Symbol");
    assert(symbol_function != undefined_value);
    const description = node_shared.text_value(rt, "jsn.requireTable");
    const made = try function.call(rt, symbol_function, undefined_value, &.{description});
    assert(value_module.is_symbol(made));
    return made;
}

//
// Defines `table` on `module` under the state's table key with Object.defineProperty
// read from the global Object at call time, with a descriptor holding only the value,
// so the property is not writable, not enumerable and not configurable, as the
// JavaScript module defined it.
//
pub fn define_table(rt: *Runtime, state: Value, module: Value, table: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(module));
    const object_global = try node_shared.read_global(rt, "Object");
    const define_property = try read_property(rt, object_global, "defineProperty");
    const table_key = try state_value(rt, state, "tableKey");
    const descriptor = object.create_plain_object(rt);
    try assign_property(rt, descriptor, "value", table);
    _ = try function.call(
        rt,
        define_property,
        object_global,
        &.{ module, table_key, descriptor },
    );
}

//
// Makes an error with the global constructor `global_name`, such as Error or TypeError,
// read at call time, with `message`, and returns it without throwing it.
//
pub fn make_global_error(rt: *Runtime, global_name: []const u8, message: Value) Thrown!Value {
    assert(global_name.len > 0);
    assert(message != value_module.empty_value);
    const constructor = try node_shared.read_global(rt, global_name);
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    assert(made != value_module.empty_value);
    return made;
}

//
// Makes an error with the global constructor `global_name` and `message`, assigns its
// code property `code`, and returns it without throwing it, as the JavaScript module
// made its coded errors.
//
pub fn make_coded_error(
    rt: *Runtime,
    global_name: []const u8,
    message: Value,
    code: []const u8,
) Thrown!Value {
    assert(global_name.len > 0);
    assert(code.len > 0);
    const made = try make_global_error(rt, global_name, message);
    try assign_property(rt, made, "code", node_shared.text_value(rt, code));
    return made;
}

//
// Builds the received part of an invalid argument message for `actual`, naming what
// was received the way node's message does: the value itself for undefined and null, a
// function's name, an object's constructor name when it has one, and the type with a
// shortened showing of the value otherwise.
//
pub fn received_text(rt: *Runtime, actual: Value) Thrown!Value {
    assert(actual != value_module.empty_value);
    if (value_module.is_nullish(actual)) {
        const shown = try template_text(rt, actual);
        return prepend_words(rt, " Received ", shown);
    }
    if (object.is_callable(actual)) {
        const name = try read_property(rt, actual, "name");
        const shown = try template_text(rt, name);
        return prepend_words(rt, " Received function ", shown);
    }
    if (value_module.is_object(actual)) {
        const constructor = try read_property(rt, actual, "constructor");
        if (value_module.is_nullish(constructor)) {
            return node_shared.text_value(rt, " Received object");
        }
        const name = try read_property(rt, constructor, "name");
        if (!is_truthy(name)) {
            return node_shared.text_value(rt, " Received object");
        }
        const shown = try template_text(rt, name);
        return prepend_words(rt, " Received an instance of ", shown);
    }
    const string_function = try node_shared.read_global(rt, "String");
    const converted = try function.call(rt, string_function, undefined_value, &.{actual});
    var shown = try call_method(rt, converted, "slice", &.{ number_value(0), number_value(25) });
    const string_again = try node_shared.read_global(rt, "String");
    const converted_again = try function.call(rt, string_again, undefined_value, &.{actual});
    const length = try read_property(rt, converted_again, "length");
    if (try operators.compare(rt, .greater, length, number_value(25))) {
        shown = try operators.add(rt, shown, node_shared.text_value(rt, "..."));
    }
    if (value_module.is_string(actual)) {
        const quoted = try prepend_words(rt, "'", try template_text(rt, shown));
        shown = try append_words(rt, quoted, "'");
    }
    const type_name = node_shared.text_value(rt, type_name_of(actual));
    var received = try prepend_words(rt, " Received type ", type_name);
    received = try append_words(rt, received, " (");
    received = try join_text(rt, received, try template_text(rt, shown));
    received = try append_words(rt, received, ")");
    assert(value_module.is_string(received));
    return received;
}

//
// Makes node's ERR_INVALID_ARG_TYPE TypeError for the argument `name`, which must be
// `expected`, holding what `actual` was received, and returns it without throwing it.
//
pub fn invalid_arg_type(
    rt: *Runtime,
    name: []const u8,
    expected: []const u8,
    actual: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(expected.len > 0);
    const received = try received_text(rt, actual);
    var message = node_shared.text_value(rt, "The \"");
    message = try append_words(rt, message, name);
    message = try append_words(rt, message, "\" argument must be ");
    message = try append_words(rt, message, expected);
    message = try append_words(rt, message, ".");
    message = try join_text(rt, message, received);
    const made = try make_coded_error(rt, "TypeError", message, "ERR_INVALID_ARG_TYPE");
    assert(made != undefined_value);
    return made;
}

//
// Adds `child` to the children of `parent` when the parent has children, skipping the
// add when `scan` is set and the child is already among them, as updateChildren did.
// A parent of undefined or null, or one whose children are falsy, adds nowhere.
//
pub fn update_children(rt: *Runtime, parent: Value, child: Value, scan: bool) Thrown!void {
    assert(child != value_module.empty_value);
    if (value_module.is_nullish(parent)) {
        return;
    }
    const children = try read_property(rt, parent, "children");
    if (!is_truthy(children)) {
        return;
    }
    if (scan) {
        const included = try call_method(rt, children, "includes", &.{child});
        if (is_truthy(included)) {
            return;
        }
    }
    _ = try call_method(rt, children, "push", &.{child});
}

//
// Returns `file` with every separator a "/", when the node:path object's sep is a
// backslash, as the compiler writes the paths of the modules it compiles in on every
// platform, so a path that node:path builds with a backslash on Windows still finds
// them. With any other separator the file comes back as it is.
//
pub fn slashes(rt: *Runtime, state: Value, file: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(file != value_module.empty_value);
    const path = try path_of_state(rt, state);
    const separator = try read_property(rt, path, "sep");
    if (!operators.strictly_equal(rt, separator, node_shared.text_value(rt, "\\"))) {
        return file;
    }
    const arguments = [_]Value{
        node_shared.text_value(rt, "\\"),
        node_shared.text_value(rt, "/"),
    };
    return call_method(rt, file, "replaceAll", &arguments);
}

//
// The filter callback nodeModulePaths gives the array's filter method: it keeps a
// folder unless the folder is "/node_modules" in a place other than the last, reading
// the paths length from the held object at each call as the arrow function read the
// paths variable. It is an arrow function, so it has no prototype and cannot be
// constructed.
//
pub fn node_module_paths_filter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const paths = try state_value(rt, held, "paths");
    const folder = argument(call, 0);
    const index = argument(call, 1);
    assert(paths != undefined_value);
    if (!operators.strictly_equal(rt, folder, node_shared.text_value(rt, "/node_modules"))) {
        return value_module.true_value;
    }
    const length = try read_property(rt, paths, "length");
    const last = try operators.numeric(rt, .subtract, length, number_value(1));
    if (operators.strictly_equal(rt, index, last)) {
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// Makes the filter callback for `paths`, holding the paths in its held object, as the
// arrow function in nodeModulePaths closed over the paths variable.
//
pub fn make_paths_filter(rt: *Runtime, paths: Value) Value {
    assert(value_module.is_object(paths));
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "paths", paths);
    const made = define.create_function(
        rt,
        node_module_paths_filter_body,
        node_shared.text_value(rt, ""),
        2,
    );
    define.slots_of(made)[0] = held;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Returns node's Module._nodeModulePaths for `from`: the node_modules folders a module
// in `from` looks in, from the folder itself up to the root, skipping a folder already
// named node_modules, with "/node_modules" last and only once. The folder is resolved
// and its separators made slashes first.
//
pub fn node_module_paths(rt: *Runtime, state: Value, from: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(from != value_module.empty_value);
    const resolve_method = try read_path_method(rt, state, "resolve");
    const path = try path_of_state(rt, state);
    const resolved = try function.call(rt, resolve_method, path, &.{from});
    const folder = try slashes(rt, state, resolved);
    if (operators.strictly_equal(rt, folder, node_shared.text_value(rt, "/"))) {
        return make_value_array(rt, &.{node_shared.text_value(rt, "/node_modules")});
    }
    const paths = node_shared.make_array(rt);
    const parts = try call_method(rt, folder, "split", &.{node_shared.text_value(rt, "/")});
    const length = try read_property(rt, parts, "length");
    const count = try conversions.to_length(rt, length);
    assert(count >= 0);
    var index: u64 = @intFromFloat(count);
    while (index > 0) : (index -= 1) {
        const part = try read_key(rt, parts, number_value(@floatFromInt(index - 1)));
        if (operators.strictly_equal(rt, part, node_shared.text_value(rt, "node_modules"))) {
            continue;
        }
        const sliced = try call_method(
            rt,
            parts,
            "slice",
            &.{ number_value(0), number_value(@floatFromInt(index)) },
        );
        const prefix = try call_method(rt, sliced, "join", &.{node_shared.text_value(rt, "/")});
        const entry = try operators.add(rt, prefix, node_shared.text_value(rt, "/node_modules"));
        _ = try call_method(rt, paths, "push", &.{entry});
    }
    _ = try call_method(rt, paths, "push", &.{node_shared.text_value(rt, "/node_modules")});
    const filter = make_paths_filter(rt, paths);
    const filtered = try call_method(rt, paths, "filter", &.{filter});
    assert(filtered != value_module.empty_value);
    return filtered;
}

//
// nodeModulePaths(from): the node_modules folders a module in `from` looks in.
//
pub fn node_module_paths_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try node_module_paths(rt, state, argument(call, 0));
    assert(result != undefined_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns whether `name` names a built-in module a program can require, as isBuiltin
// answered it: false for a name that is not a string, true for a module node has only
// under the node: scheme, and otherwise what the builtinModules list's includes
// returns for the name with any node: scheme taken off.
//
pub fn is_builtin_value(rt: *Runtime, state: Value, name: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(name != value_module.empty_value);
    if (!value_module.is_string(name)) {
        return value_module.false_value;
    }
    const scheme_only = try state_value(rt, state, "schemeOnlyModules");
    const scheme_included = try call_method(rt, scheme_only, "includes", &.{name});
    if (is_truthy(scheme_included)) {
        return value_module.true_value;
    }
    var bare = name;
    const prefixed = try call_method(
        rt,
        name,
        "startsWith",
        &.{node_shared.text_value(rt, "node:")},
    );
    if (is_truthy(prefixed)) {
        bare = try call_method(rt, name, "slice", &.{number_value(5)});
    }
    const builtin_modules = try state_value(rt, state, "builtinModules");
    const included = try call_method(rt, builtin_modules, "includes", &.{bare});
    assert(included != value_module.empty_value);
    return included;
}

//
// isBuiltin(name): whether `name` names a built-in module a program can require.
//
pub fn is_builtin_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try is_builtin_value(rt, state, argument(call, 0));
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Runs the Module constructor body on `target`, the object a new call made or the
// `this` of a plain call: assigns id, the path dirname gives for it, an empty exports
// object, a null filename, loaded false and an empty children array in that order,
// adds the module to the parent's children, and records the parent in the parents
// WeakMap, where node's deprecated module.parent is kept from a program and only the
// require stack of an error reads it.
//
pub fn module_constructor(
    rt: *Runtime,
    state: Value,
    target: Value,
    id: Value,
    parent: Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(target != value_module.empty_value);
    try assign_property(rt, target, "id", id);
    const dirname_method = try read_path_method(rt, state, "dirname");
    const path = try path_of_state(rt, state);
    const directory = try function.call(rt, dirname_method, path, &.{id});
    try assign_property(rt, target, "path", directory);
    try assign_property(rt, target, "exports", object.create_plain_object(rt));
    try assign_property(rt, target, "filename", null_value);
    try assign_property(rt, target, "loaded", value_module.false_value);
    try assign_property(rt, target, "children", node_shared.make_array(rt));
    try update_children(rt, parent, target, false);
    _ = try call_collection(rt, state, "parents", "set", &.{ target, parent });
}

//
// Module(id, parent): node's Module constructor, with id defaulting to the empty
// string. Called without new it assigns on its `this`, as the function declaration in
// the JavaScript module did in strict mode.
//
pub fn module_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var id = argument(call, 0);
    if (id == undefined_value) {
        id = node_shared.text_value(rt, "");
    }
    var target = call.this;
    if (made != undefined_value) {
        target = made;
    }
    try module_constructor(rt, state, target, id, argument(call, 1));
    assert(target != undefined_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// Constructs a Module with the state's Module constructor, as `new Module(id, parent)`
// did inside the loader, and returns the module.
//
pub fn construct_module(rt: *Runtime, state: Value, id: Value, parent: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(id != value_module.empty_value);
    const constructor = try state_value(rt, state, "Module");
    assert(object.is_constructor(constructor));
    const made = try function.construct(rt, constructor, &.{ id, parent }, constructor);
    assert(value_module.is_object(made));
    return made;
}

//
// Module.prototype.require(id): requires `id` from this module, throwing node's
// ERR_INVALID_ARG_TYPE for an id that is not a string and ERR_INVALID_ARG_VALUE for
// the empty string.
//
pub fn module_require_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const id = argument(call, 0);
    if (!value_module.is_string(id)) {
        const error_value = try invalid_arg_type(rt, "id", "of type string", id);
        return runtime_state.throw_value(rt, error_value);
    }
    if (string.equals_latin1(rt, id, "")) {
        const message = node_shared.text_value(
            rt,
            "The argument 'id' must be a non-empty string. Received ''",
        );
        const error_value = try make_coded_error(
            rt,
            "TypeError",
            message,
            "ERR_INVALID_ARG_VALUE",
        );
        return runtime_state.throw_value(rt, error_value);
    }
    const result = try require_from(rt, state, call.this, id);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// registerRequires(meta, table): records the require table of the ES module whose
// import.meta is `meta`, by module index, so a require made for its file finds what
// the compiler compiled in for it. Called first by an ES module that makes requires
// with createRequire.
//
pub fn register_requires(rt: *Runtime, state: Value, meta: Value, table: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(meta != value_module.empty_value);
    const index = module_index_of_meta(rt, meta);
    _ = try call_collection(rt, state, "esmTables", "set", &.{ index, table });
}

//
// registerRequires(meta, table), as the export of that name runs it.
//
pub fn register_requires_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try register_requires(rt, state, argument(call, 0), argument(call, 1));
    return node_shared.finish_construct(made, undefined_value);
}

//
// registerWorkers(meta, table): records the worker table of the module whose import.meta is
// `meta`, an array holding each specifier a `new Worker(...)` of the module names and then the
// module index the compiler compiled in for it, -1 when none. Each module found joins
// rt.worker_entries as [specifier, index, file URL of the module], which node:worker_threads'
// Worker looks its filename up in. Called first by a module that starts workers.
//
pub fn register_workers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const table = argument(call, 1);
    if (rt.worker_entries == undefined_value) {
        rt.worker_entries = node_shared.make_array(rt);
    }
    const length = try node_shared.array_length(rt, table);
    var position: u64 = 0;
    while (position + 1 < length) : (position += 2) {
        const specifier = try node_shared.array_at(rt, table, position);
        const index_value = try node_shared.array_at(rt, table, position + 1);
        if (!value_module.is_number(index_value)) {
            continue;
        }
        const index = value_module.to_number_unchecked(index_value);
        if (index < 0 or index >= @as(f64, @floatFromInt(module_count(rt)))) {
            continue;
        }
        const meta = module_records.import_meta_of(rt, @intFromFloat(index));
        const url = try node_shared.property(rt, meta, "url");
        const entry = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, entry, specifier);
        _ = try node_shared.array_push(rt, entry, index_value);
        _ = try node_shared.array_push(rt, entry, url);
        _ = try node_shared.array_push(rt, rt.worker_entries, entry);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// Returns how many modules the program has, or zero before the module records are
// made, which the loader's index checks count against.
//
pub fn module_count(rt: *Runtime) u64 {
    if (rt.module_records == 0) {
        return 0;
    }
    const count = module_records.table_of(rt).records.len;
    assert(count <= 1_000_000_000);
    return count;
}

//
// Returns the index of the module whose import.meta object is `meta` as a number, or
// -1 when no module of the program has that import.meta, as the native moduleIndexOf
// the JavaScript module called answered it.
//
pub fn module_index_of_meta(rt: *Runtime, meta: Value) Value {
    assert(meta != value_module.empty_value);
    if (rt.module_records == 0) {
        return number_value(-1);
    }
    for (module_records.table_of(rt).records, 0..) |record, index| {
        if (record.import_meta == meta) {
            return number_value(@floatFromInt(index));
        }
    }
    return number_value(-1);
}

//
// Returns the index of the module compiled from the file at `path`, a module path as
// module_path_value gives it, as a number, or -1 when no module of the program has
// that path or the path is not a string, as the native moduleIndexOfPath answered it.
//
pub fn module_index_of_path(rt: *Runtime, path: Value) Thrown!Value {
    assert(path != value_module.empty_value);
    if (!value_module.is_string(path)) {
        return number_value(-1);
    }
    if (rt.module_records == 0) {
        return number_value(-1);
    }
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    string.append_utf8(rt, &bytes, gpa, path, false) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    const index = module_records.index_of_path(rt, bytes.items);
    if (index == module_records.missing_module) {
        return number_value(-1);
    }
    // A TypeScript ES module is a module for each `type` import attribute, and `require` gives none.
    const info = module_records.info_of(rt, index);
    if (program_info.import_type_of(info) != null and info.flags & program_info.module_flag_commonjs == 0) {
        return number_value(-1);
    }
    return number_value(@floatFromInt(index));
}

//
// Returns `index` as a module index of the program, throwing the native bridge's
// TypeError when it is not a number or not the index of a module of the program.
//
pub fn checked_module_index(rt: *Runtime, index: Value) Thrown!u64 {
    assert(index != value_module.empty_value);
    if (!value_module.is_number(index)) {
        return errors.throw_type_error(rt, "The module index must be a number");
    }
    const number = value_module.to_number_unchecked(index);
    const count = module_count(rt);
    if (!(number >= 0) or number >= @as(f64, @floatFromInt(count)) or @floor(number) != number) {
        return errors.throw_type_error(rt, "The module index is out of range");
    }
    const checked: u64 = @intFromFloat(number);
    assert(checked < count);
    return checked;
}

//
// Returns the path of module `index`: an absolute path when the compiler knew the
// folder it compiled in, with `\` between folders for a Windows path, and
// `node:<name>` for a built-in module.
//
pub fn module_path_value(rt: *Runtime, index: Value) Thrown!Value {
    assert(index != value_module.empty_value);
    const checked = try checked_module_index(rt, index);
    const path = program_info.path_of(module_records.info_of(rt, checked));
    assert(path.len > 0);
    return module_records.file_name_value(rt, path);
}

//
// Evaluates module `index` and its imports now, if they have not been, and returns its
// namespace object, for require of an ES module. A
// module whose evaluation threw throws the same value. A module that is being
// evaluated, as in a cycle of requires, gives its namespace as it is. A module that
// waits on a top-level await cannot be required, so it throws node's
// ERR_REQUIRE_ASYNC_MODULE message.
//
pub fn evaluate_module_value(rt: *Runtime, index: Value) Thrown!Value {
    assert(index != value_module.empty_value);
    const checked = try checked_module_index(rt, index);
    const record = module_records.record_of(rt, checked);
    if (record.status == .evaluating) {
        return module_records.namespace_of(rt, checked);
    }
    const evaluated = module_records.evaluate(rt, checked);
    const state = promise.promise_of(evaluated);
    switch (state.state) {
        object_layout.promise_state.fulfilled => {
            return module_records.namespace_of(rt, checked);
        },
        object_layout.promise_state.rejected => {
            state.is_handled = 1;
            promise.untrack_rejection(rt, evaluated);
            return runtime_state.throw_value(rt, state.result);
        },
        else => {
            if (record.status == .evaluating) {
                return module_records.namespace_of(rt, checked);
            }
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, require_async_message);
            return errors.throw_built(rt, .@"error", &message);
        },
    }
}

//
// The message of node's ERR_REQUIRE_ASYNC_MODULE, which requiring a module that waits
// on a top-level await throws.
//
pub const require_async_message = "require() cannot be used on an ESM graph with top-level " ++
    "await. Use import() instead. To see where the top-level await comes from, use " ++
    "--experimental-print-required-tla.";

//
// Returns what require gives for module `index`, an evaluated ES module: its
// namespace, with "__esModule" added when it has a default export.
//
pub fn require_facade_value(rt: *Runtime, index: Value) Thrown!Value {
    assert(index != value_module.empty_value);
    const checked = try checked_module_index(rt, index);
    const facade = module_namespace.create_require_facade(rt, checked);
    assert(value_module.is_object(facade));
    return facade;
}

//
// Returns the absolute path of the current directory, as the native cwd gave it and
// process.cwd gives it, throwing node's error for that when the system cannot give
// it, such as when the directory was removed.
//
pub fn cwd_value(rt: *Runtime) Thrown!Value {
    var buffer: [4096]u8 = undefined;
    const path = platform_module.current_directory(&rt.platform, &buffer) orelse {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "ENOENT: no such file or directory, uv_cwd");
        return errors.throw_built(rt, .@"error", &message);
    };
    assert(path.len > 0);
    const made = string.string_from_wtf8(rt, path);
    assert(value_module.is_string(made));
    return made;
}

//
// Makes the `module` object of CommonJS module `index`, whose parent is the module
// requiring it, the innermost module on the require stack, and puts it in the registry
// and the cache. The entry module's id is "." and every other module's id is its
// filename. Returns the module.
//
pub fn create_module(rt: *Runtime, state: Value, index: Value, table: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(index != value_module.empty_value);
    const filename = try module_path_value(rt, index);
    const require_stack = try state_value(rt, state, "requireStack");
    const length = try read_property(rt, require_stack, "length");
    var parent = undefined_value;
    if (try operators.compare(rt, .greater, length, number_value(0))) {
        const last = try operators.numeric(rt, .subtract, length, number_value(1));
        parent = try read_key(rt, require_stack, last);
    }
    var id = filename;
    if (operators.strictly_equal(rt, index, number_value(0))) {
        id = node_shared.text_value(rt, ".");
    }
    const module = try construct_module(rt, state, id, parent);
    try assign_property(rt, module, "filename", filename);
    const dirname_method = try read_path_method(rt, state, "dirname");
    const path = try path_of_state(rt, state);
    const directory = try function.call(rt, dirname_method, path, &.{filename});
    try assign_property(rt, module, "path", directory);
    const module_path = try read_property(rt, module, "path");
    const paths = try node_module_paths(rt, state, module_path);
    try assign_property(rt, module, "paths", paths);
    try define_table(rt, state, module, table);
    _ = try call_collection(rt, state, "registry", "set", &.{ index, module });
    const cache = try state_value(rt, state, "cache");
    try assign_key(rt, cache, filename, module);
    if (operators.strictly_equal(rt, index, number_value(0))) {
        set_state_value(rt, state, "mainModule", module);
    }
    assert(value_module.is_object(module));
    return module;
}

//
// Runs a CommonJS module's code, calling its factory with undefined as `this`, as an
// ES module runs, rather than the exports node deprecates for it (DEP0092), and with
// its exports, require function, module object, filename and path. The factory's call
// property is read before the arguments are made, as the JavaScript module read it.
//
pub fn run_factory(rt: *Runtime, state: Value, module: Value, factory: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(module));
    const call_value = try read_property(rt, factory, "call");
    const exports = try read_property(rt, module, "exports");
    const require_function = try make_require_function(rt, state, module);
    const filename = try read_property(rt, module, "filename");
    const path = try read_property(rt, module, "path");
    const arguments = [_]Value{
        undefined_value, exports, require_function, module, filename, path,
    };
    _ = try function.call(rt, call_value, factory, &arguments);
}

//
// Makes the record of a CommonJS module's require table and factory, as the object
// literal the loader kept in its factories table held them.
//
pub fn make_factory_record(rt: *Runtime, table: Value, factory: Value) Thrown!Value {
    assert(table != value_module.empty_value);
    assert(factory != value_module.empty_value);
    const record = object.create_plain_object(rt);
    try assign_property(rt, record, "table", table);
    try assign_property(rt, record, "factory", factory);
    assert(value_module.is_object(record));
    return record;
}

//
// Runs the loader for the CommonJS module whose import.meta is `meta`: records its
// require table and factory by module index, so a module whose code threw runs again
// when it is required again, makes its `module` object and runs its code. Returns the
// module.
//
pub fn loader(rt: *Runtime, state: Value, meta: Value, table: Value, factory: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(meta != value_module.empty_value);
    const index = module_index_of_meta(rt, meta);
    const record = try make_factory_record(rt, table, factory);
    _ = try call_collection(rt, state, "factories", "set", &.{ index, record });
    const module = try create_module(rt, state, index, table);
    try run_factory(rt, state, module, factory);
    assert(value_module.is_object(module));
    return module;
}

//
// loader(meta, table, factory), the default export the source the compiler writes
// around a CommonJS module calls with the module's import.meta, its require table and
// the function holding its code.
//
pub fn loader_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try loader(rt, state, argument(call, 0), argument(call, 1), argument(call, 2));
    assert(value_module.is_object(result));
    return node_shared.finish_construct(made, result);
}

//
// Marks `module` loaded and returns its exports, as loader.finish does for the source
// the compiler writes around a CommonJS module once its code has run.
//
pub fn loader_finish(rt: *Runtime, module: Value) Thrown!Value {
    assert(module != value_module.empty_value);
    try assign_property(rt, module, "loaded", value_module.true_value);
    const exports = try read_property(rt, module, "exports");
    assert(exports != value_module.empty_value);
    return exports;
}

//
// loader.finish(module), as the property of that name on the loader runs it.
//
pub fn loader_finish_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = node_shared.state_of(call);
    const result = try loader_finish(rt, argument(call, 0));
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns the value of the named export `name` of a CommonJS module whose
// module.exports is `exports`, or undefined when the exports are neither an object nor
// a function, as loader.named answers it for the source the compiler writes around a
// CommonJS module.
//
pub fn loader_named(rt: *Runtime, exports: Value, name: Value) Thrown!Value {
    assert(exports != value_module.empty_value);
    assert(name != value_module.empty_value);
    if (value_module.is_object(exports)) {
        return read_key(rt, exports, name);
    }
    return undefined_value;
}

//
// loader.named(exports, name), as the property of that name on the loader runs it.
//
pub fn loader_named_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    _ = node_shared.state_of(call);
    const result = try loader_named(rt, argument(call, 0), argument(call, 1));
    assert(result != value_module.exception_value);
    return node_shared.finish_construct(made, result);
}

//
// Makes the held object a require function and its resolve and paths functions share:
// the loader state and the module the require is for, as the closure variables of
// makeRequireFunction held the module.
//
pub fn make_require_held(rt: *Runtime, state: Value, module: Value) Value {
    assert(value_module.is_object(state));
    assert(module != value_module.empty_value);
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "module", module);
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the module a require function was made for, from its held object.
//
pub fn require_module_of_held(rt: *Runtime, held: Value) Thrown!Value {
    assert(value_module.is_object(held));
    const module = try state_value(rt, held, "module");
    assert(module != undefined_value);
    return module;
}

//
// Makes the `require` function a CommonJS module gets, for `module`: a function named
// require of length 1, with resolve assigned on it, resolve.paths on the resolve
// function, main the main module as it stands when the require is made, and cache the
// loader's cache, in that order. Returns the require function.
//
pub fn make_require_function(rt: *Runtime, state: Value, module: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(module != value_module.empty_value);
    const held = make_require_held(rt, state, module);
    const require_function = node_shared.make_plain_function(rt, require_body, "require", 1, held);
    const resolve_function = node_shared.make_plain_function(rt, resolve_body, "resolve", 2, held);
    const paths_function = node_shared.make_plain_function(
        rt,
        resolve_paths_body,
        "paths",
        1,
        held,
    );
    try assign_property(rt, resolve_function, "paths", paths_function);
    try assign_property(rt, require_function, "resolve", resolve_function);
    const main_module = try state_value(rt, state, "mainModule");
    try assign_property(rt, require_function, "main", main_module);
    const cache = try state_value(rt, state, "cache");
    try assign_property(rt, require_function, "cache", cache);
    assert(object.is_constructor(require_function));
    assert(try read_property(rt, require_function, "resolve") == resolve_function);
    return require_function;
}

//
// require(id): requires `id` from the module this require was made for, by calling the
// module's own require method as it stands at call time.
//
pub fn require_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const module = try require_module_of_held(rt, held);
    const result = try call_method(rt, module, "require", &.{argument(call, 0)});
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// require.resolve(request, options): the filename `request` names for the module this
// require was made for, throwing node's ERR_INVALID_ARG_TYPE for a request that is
// not a string. The options are not read, as the JavaScript module did not read them.
//
pub fn resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const state = try loader_state_of_held(rt, held);
    const module = try require_module_of_held(rt, held);
    const request = argument(call, 0);
    if (!value_module.is_string(request)) {
        const error_value = try invalid_arg_type(rt, "request", "of type string", request);
        return runtime_state.throw_value(rt, error_value);
    }
    const result = try resolve_filename(rt, state, module, request);
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// require.resolve.paths(request): the folders require looks in for `request` from the
// module this require was made for: null for a built-in module, the module's own path
// in an array for a relative request, and a copy of the module's paths otherwise,
// throwing node's ERR_INVALID_ARG_TYPE for a request that is not a string.
//
pub fn resolve_paths_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const held = node_shared.state_of(call);
    const state = try loader_state_of_held(rt, held);
    const module = try require_module_of_held(rt, held);
    const request = argument(call, 0);
    if (!value_module.is_string(request)) {
        const error_value = try invalid_arg_type(rt, "request", "of type string", request);
        return runtime_state.throw_value(rt, error_value);
    }
    const builtin = try is_builtin_value(rt, state, request);
    if (is_truthy(builtin)) {
        return node_shared.finish_construct(made, null_value);
    }
    const relative = try request_is_relative(rt, request);
    if (relative) {
        const path = try read_property(rt, module, "path");
        const result = make_value_array(rt, &.{path});
        return node_shared.finish_construct(made, result);
    }
    const paths = try read_property(rt, module, "paths");
    const result = try call_method(rt, paths, "slice", &.{});
    assert(result != value_module.empty_value);
    return node_shared.finish_construct(made, result);
}

//
// Returns whether `request` starts with "./" or "../" or is "." or "..", reading the
// string methods as the JavaScript module read them and stopping at the first match.
//
pub fn request_is_relative(rt: *Runtime, request: Value) Thrown!bool {
    assert(value_module.is_string(request));
    const dot_slash = try call_method(
        rt,
        request,
        "startsWith",
        &.{node_shared.text_value(rt, "./")},
    );
    if (is_truthy(dot_slash)) {
        return true;
    }
    const dot_dot = try call_method(
        rt,
        request,
        "startsWith",
        &.{node_shared.text_value(rt, "../")},
    );
    if (is_truthy(dot_dot)) {
        return true;
    }
    if (operators.strictly_equal(rt, request, node_shared.text_value(rt, "."))) {
        return true;
    }
    if (operators.strictly_equal(rt, request, node_shared.text_value(rt, ".."))) {
        return true;
    }
    return false;
}

//
// Returns whether `request` is a path request, starting with "./", "../" or "/" or
// equal to "." or "..", testing them in the order resolveAtRunTime tested them and
// stopping at the first match.
//
pub fn request_is_path(rt: *Runtime, request: Value) Thrown!bool {
    assert(value_module.is_string(request));
    const prefixes = [_][]const u8{ "./", "../", "/" };
    for (prefixes) |prefix| {
        const matched = try call_method(
            rt,
            request,
            "startsWith",
            &.{node_shared.text_value(rt, prefix)},
        );
        if (is_truthy(matched)) {
            return true;
        }
    }
    if (operators.strictly_equal(rt, request, node_shared.text_value(rt, "."))) {
        return true;
    }
    if (operators.strictly_equal(rt, request, node_shared.text_value(rt, ".."))) {
        return true;
    }
    return false;
}

//
// Returns the index of the module `request` names for `parent`, or -1: the parent's
// require table answers first when it has one, and a table answer of -2, or no table,
// falls to resolving among the modules compiled into the program at run time.
//
pub fn index_of_request(rt: *Runtime, state: Value, parent: Value, request: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(parent != value_module.empty_value);
    const table_key = try state_value(rt, state, "tableKey");
    const table = try read_key(rt, parent, table_key);
    var index = number_value(-2);
    if (is_truthy(table)) {
        index = try function.call(rt, table, undefined_value, &.{request});
    }
    if (operators.strictly_equal(rt, index, number_value(-2))) {
        index = try resolve_at_run_time(rt, state, parent, request);
    }
    assert(index != value_module.empty_value);
    return index;
}

//
// The map callback resolving a bare specifier at run time gives the paths array's map
// method: it joins the folder it is given with the request the held object keeps and
// makes the separators slashes, as the arrow function in resolveAtRunTime did. It is
// an arrow function, so it has no prototype and cannot be constructed.
//
pub fn join_folder_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    const state = try loader_state_of_held(rt, held);
    const request = try state_value(rt, held, "request");
    const folder = argument(call, 0);
    assert(request != undefined_value);
    const join_method = try read_path_method(rt, state, "join");
    const path = try path_of_state(rt, state);
    const joined = try function.call(rt, join_method, path, &.{ folder, request });
    return slashes(rt, state, joined);
}

//
// Makes the map callback for `request`, holding the loader state and the request in
// its held object, as the arrow function in resolveAtRunTime closed over them.
//
pub fn make_join_folder(rt: *Runtime, state: Value, request: Value) Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(request));
    const held = node_shared.make_state(rt);
    set_state_value(rt, held, "moduleState", state);
    set_state_value(rt, held, "request", request);
    const made = define.create_function(rt, join_folder_body, node_shared.text_value(rt, ""), 1);
    define.slots_of(made)[0] = held;
    assert(object.is_callable(made));
    assert(!object.is_constructor(made));
    return made;
}

//
// Returns the folders a request that is not a built-in module is looked for in, as
// bases for the candidate files: the resolved request itself in an array for a path
// request, and the request joined onto each of the parent's paths, or the paths of
// the current directory when the parent has none, for a bare specifier.
//
pub fn resolve_bases(
    rt: *Runtime,
    state: Value,
    parent: Value,
    request: Value,
    is_path: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(parent != value_module.empty_value);
    if (is_path) {
        const resolve_method = try read_path_method(rt, state, "resolve");
        var base = try read_property(rt, parent, "path");
        if (value_module.is_nullish(base)) {
            base = try cwd_value(rt);
        }
        const path = try path_of_state(rt, state);
        const resolved = try function.call(rt, resolve_method, path, &.{ base, request });
        const slashed = try slashes(rt, state, resolved);
        return make_value_array(rt, &.{slashed});
    }
    var paths = try read_property(rt, parent, "paths");
    if (value_module.is_nullish(paths)) {
        const directory = try cwd_value(rt);
        paths = try node_module_paths(rt, state, directory);
    }
    const join_folder = make_join_folder(rt, state, request);
    const bases = try call_method(rt, paths, "map", &.{join_folder});
    assert(bases != value_module.empty_value);
    return bases;
}

//
// Starts a for-of loop over `iterable`, as the JavaScript loop read its
// Symbol.iterator method and called it, and returns the loop to step and close.
//
pub fn for_of_start(rt: *Runtime, iterable: Value) Thrown!ForOf {
    assert(iterable != value_module.empty_value);
    const record = try iteration.get_iterator(rt, iterable, false);
    assert(value_module.is_object(record));
    return ForOf{
        .record = record,
    };
}

//
// Returns the next value of the for-of loop `loop`, or null when the iterator is
// done, as one turn of the JavaScript loop stepped it.
//
pub fn for_of_next(rt: *Runtime, loop: *ForOf) Thrown!?Value {
    assert(value_module.is_object(loop.record));
    const stepped = try iteration.step(rt, loop.record);
    if (stepped == value_module.empty_value) {
        return null;
    }
    assert(stepped != value_module.exception_value);
    return stepped;
}

//
// Closes the for-of loop `loop` for a return from inside it, calling the iterator's
// return method as for-of does, and throws what closing throws. A loop whose iterator
// is done closes without a call.
//
pub fn for_of_close(rt: *Runtime, loop: *ForOf) Thrown!void {
    assert(value_module.is_object(loop.record));
    try iteration.close_iterator(rt, loop.record);
}

//
// Closes the for-of loop `loop` for a throw from inside it, calling the iterator's
// return method and keeping the thrown value pending, as for-of does.
//
pub fn for_of_close_on_throw(rt: *Runtime, loop: *ForOf) void {
    assert(value_module.is_object(loop.record));
    iteration.close_on_throw(rt, loop.record);
}

//
// Makes the candidate files require looks for at `base`, as the array literal in
// resolveAtRunTime made them: the base itself, with .js and .json added, and the
// index.js and index.json inside it.
//
pub fn candidate_files(rt: *Runtime, base: Value) Thrown!Value {
    assert(base != value_module.empty_value);
    const with_js = try operators.add(rt, base, node_shared.text_value(rt, ".js"));
    const with_json = try operators.add(rt, base, node_shared.text_value(rt, ".json"));
    const index_js = try operators.add(rt, base, node_shared.text_value(rt, "/index.js"));
    const index_json = try operators.add(rt, base, node_shared.text_value(rt, "/index.json"));
    const made = make_value_array(rt, &.{ base, with_js, with_json, index_js, index_json });
    assert(array_module.length_of(made) == 5);
    return made;
}

//
// Finds a module among the candidate files of each base in `bases`, in order, and
// returns its index, or -1 when no candidate names a module compiled into the
// program, stepping the bases and candidates as the for-of loops in resolveAtRunTime
// stepped them and closing their iterators as those loops closed them.
//
pub fn find_candidate_index(rt: *Runtime, bases: Value) Thrown!Value {
    assert(bases != value_module.empty_value);
    var outer = try for_of_start(rt, bases);
    while (true) {
        const base = for_of_next(rt, &outer) catch |err| {
            for_of_close_on_throw(rt, &outer);
            return err;
        };
        if (base == null) {
            break;
        }
        const found = find_in_base(rt, base.?) catch |err| {
            for_of_close_on_throw(rt, &outer);
            return err;
        };
        if (found) |index| {
            for_of_close(rt, &outer) catch |err| {
                return err;
            };
            return index;
        }
    }
    return number_value(-1);
}

//
// Finds a module among the candidate files at `base` and returns its index, or null
// when no candidate names a module compiled into the program, closing the candidate
// iterator as a return from inside its for-of loop closed it.
//
pub fn find_in_base(rt: *Runtime, base: Value) Thrown!?Value {
    assert(base != value_module.empty_value);
    const candidates = try candidate_files(rt, base);
    var inner = try for_of_start(rt, candidates);
    while (true) {
        const candidate = for_of_next(rt, &inner) catch |err| {
            for_of_close_on_throw(rt, &inner);
            return err;
        };
        if (candidate == null) {
            break;
        }
        const index = module_index_of_path(rt, candidate.?) catch |err| {
            for_of_close_on_throw(rt, &inner);
            return err;
        };
        if (try operators.compare(rt, .greater_equal, index, number_value(0))) {
            try for_of_close(rt, &inner);
            return index;
        }
    }
    return null;
}

//
// Finds a module for a specifier the compiler could not see: a built-in module by its
// node: name, and otherwise among the modules compiled into the program, the way
// require looks for a file. Returns the module index, or -1.
//
pub fn resolve_at_run_time(
    rt: *Runtime,
    state: Value,
    parent: Value,
    request: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(request));
    const builtin = try is_builtin_value(rt, state, request);
    if (is_truthy(builtin)) {
        var bare = request;
        const prefixed = try call_method(
            rt,
            request,
            "startsWith",
            &.{node_shared.text_value(rt, "node:")},
        );
        if (is_truthy(prefixed)) {
            bare = try call_method(rt, request, "slice", &.{number_value(5)});
        }
        const name = try operators.add(rt, node_shared.text_value(rt, "node:"), bare);
        return module_index_of_path(rt, name);
    }
    const scheme = try call_method(
        rt,
        request,
        "startsWith",
        &.{node_shared.text_value(rt, "node:")},
    );
    if (is_truthy(scheme)) {
        return number_value(-1);
    }
    const is_path = try request_is_path(rt, request);
    const bases = try resolve_bases(rt, state, parent, request, is_path);
    const index = try find_candidate_index(rt, bases);
    assert(index != value_module.empty_value);
    return index;
}

//
// Builds the require stack of `parent`: the filename of the parent and of each module
// that first required it, innermost first, skipping a module with no filename, by
// walking the parents WeakMap as requireStackOf walked it.
//
pub fn require_stack_of(rt: *Runtime, state: Value, parent: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(parent != value_module.empty_value);
    const stack = node_shared.make_array(rt);
    var module = parent;
    var depth: u64 = 0;
    while (is_truthy(module)) {
        depth += 1;
        assert(depth < 1 << 32);
        const filename = try read_property(rt, module, "filename");
        if (is_truthy(filename)) {
            const again = try read_property(rt, module, "filename");
            _ = try call_method(rt, stack, "push", &.{again});
        }
        module = try call_collection(rt, state, "parents", "get", &.{module});
    }
    assert(value_module.is_object(stack));
    return stack;
}

//
// Makes the MODULE_NOT_FOUND error for `request` required from `parent`, with the
// require stack in its message when there is one and as its requireStack property,
// and returns it without throwing it.
//
pub fn not_found_error(
    rt: *Runtime,
    state: Value,
    parent: Value,
    request: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(request));
    const stack = try require_stack_of(rt, state, parent);
    var message = try prepend_words(rt, "Cannot find module '", request);
    message = try append_words(rt, message, "'");
    const length = try read_property(rt, stack, "length");
    if (try operators.compare(rt, .greater, length, number_value(0))) {
        const joined = try call_method(rt, stack, "join", &.{node_shared.text_value(rt, "\n- ")});
        message = try append_words(rt, message, "\nRequire stack:\n- ");
        message = try join_text(rt, message, try template_text(rt, joined));
    }
    const made = try make_coded_error(rt, "Error", message, "MODULE_NOT_FOUND");
    try assign_property(rt, made, "requireStack", stack);
    assert(made != undefined_value);
    return made;
}

//
// Returns the filename `request` names for `parent`, the request itself for a
// built-in module, throwing the MODULE_NOT_FOUND error when it names no module
// compiled into the program.
//
pub fn resolve_filename(
    rt: *Runtime,
    state: Value,
    parent: Value,
    request: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(request));
    const index = try index_of_request(rt, state, parent, request);
    if (try operators.compare(rt, .less, index, number_value(0))) {
        const error_value = try not_found_error(rt, state, parent, request);
        return runtime_state.throw_value(rt, error_value);
    }
    const filename = try module_path_value(rt, index);
    const builtin = try call_method(
        rt,
        filename,
        "startsWith",
        &.{node_shared.text_value(rt, "node:")},
    );
    if (is_truthy(builtin)) {
        return request;
    }
    assert(value_module.is_string(filename));
    return filename;
}

//
// Takes module `index`, whose code threw, out of the registry and the cache and out
// of its parent's children, as forget did, so requiring it again runs it again.
//
pub fn forget_module(rt: *Runtime, state: Value, index: Value, parent: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(index != value_module.empty_value);
    const failed = try call_collection(rt, state, "registry", "get", &.{index});
    if (!is_truthy(failed)) {
        return;
    }
    _ = try call_collection(rt, state, "registry", "delete", &.{index});
    const cache = try state_value(rt, state, "cache");
    const filename = try read_property(rt, failed, "filename");
    try delete_key(rt, cache, filename);
    var children = undefined_value;
    if (!value_module.is_nullish(parent)) {
        children = try read_property(rt, parent, "children");
    }
    const array_global = try node_shared.read_global(rt, "Array");
    const is_array = try read_property(rt, array_global, "isArray");
    const checked = try function.call(rt, is_array, array_global, &.{children});
    var position = number_value(-1);
    if (is_truthy(checked)) {
        position = try call_method(rt, children, "indexOf", &.{failed});
    }
    if (!operators.strictly_equal(rt, position, number_value(-1))) {
        _ = try call_method(rt, children, "splice", &.{ position, number_value(1) });
    }
}

//
// Evaluates the module at `index` for a require, inside the require stack the caller
// pushed the parent onto: a CommonJS module whose code threw the last time it was
// required runs its factory again and gives its exports, and any other module is
// evaluated by the module records and gives its namespace.
//
pub fn require_from_inner(rt: *Runtime, state: Value, index: Value) Thrown!RequireOutcome {
    assert(value_module.is_object(state));
    assert(index != value_module.empty_value);
    const ran = try call_collection(rt, state, "factories", "get", &.{index});
    if (is_truthy(ran)) {
        const table = try read_property(rt, ran, "table");
        const module = try create_module(rt, state, index, table);
        const factory = try read_property(rt, ran, "factory");
        try run_factory(rt, state, module, factory);
        try assign_property(rt, module, "loaded", value_module.true_value);
        const exports = try read_property(rt, module, "exports");
        return RequireOutcome{
            .from_factory = true,
            .factory_exports = exports,
            .namespace = undefined_value,
        };
    }
    // node's require of an ES module makes its job, and those of what it imports, in the ES
    // module loader's cache before evaluating it.
    try import_attributes.mark_required(rt, try checked_module_index(rt, index));
    const namespace = try evaluate_module_value(rt, index);
    return RequireOutcome{
        .from_factory = false,
        .factory_exports = undefined_value,
        .namespace = namespace,
    };
}

//
// Requires `request` from `parent` and returns what it gives: the exports of a
// CommonJS module, the default export of a built-in module, the value of a JSON
// module, the module.exports of an ES module that exports one and its require facade
// otherwise, from the cache when the module has run before and by evaluating it
// otherwise. A request naming no module throws MODULE_NOT_FOUND, and a node: request
// naming no built-in module throws ERR_UNKNOWN_BUILTIN_MODULE. A module whose code
// throws is forgotten, so requiring it again runs it again.
//
pub fn require_from(rt: *Runtime, state: Value, parent: Value, request: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_string(request));
    const index = try index_of_request(rt, state, parent, request);
    if (try operators.compare(rt, .less, index, number_value(0))) {
        const scheme = try call_method(
            rt,
            request,
            "startsWith",
            &.{node_shared.text_value(rt, "node:")},
        );
        if (is_truthy(scheme)) {
            var message = node_shared.text_value(rt, "No such built-in module: ");
            message = try join_text(rt, message, request);
            const error_value = try make_coded_error(
                rt,
                "Error",
                message,
                "ERR_UNKNOWN_BUILTIN_MODULE",
            );
            return runtime_state.throw_value(rt, error_value);
        }
        const error_value = try not_found_error(rt, state, parent, request);
        return runtime_state.throw_value(rt, error_value);
    }
    const cached = try call_collection(rt, state, "registry", "get", &.{index});
    if (is_truthy(cached)) {
        try update_children(rt, parent, cached, true);
        return read_property(rt, cached, "exports");
    }
    const filename = try module_path_value(rt, index);
    const builtin = try call_method(
        rt,
        filename,
        "startsWith",
        &.{node_shared.text_value(rt, "node:")},
    );
    if (is_truthy(builtin)) {
        const namespace = try evaluate_module_value(rt, index);
        return read_property(rt, namespace, "default");
    }
    const require_stack = try state_value(rt, state, "requireStack");
    _ = try call_method(rt, require_stack, "push", &.{parent});
    const outcome = require_from_inner(rt, state, index) catch {
        var pending = promise.take_exception(rt);
        forget_module(rt, state, index, parent) catch {
            pending = promise.take_exception(rt);
        };
        _ = call_method(rt, require_stack, "pop", &.{}) catch {
            pending = promise.take_exception(rt);
        };
        return runtime_state.throw_value(rt, pending);
    };
    _ = try call_method(rt, require_stack, "pop", &.{});
    if (outcome.from_factory) {
        return outcome.factory_exports;
    }
    const wrapped = try call_collection(rt, state, "registry", "get", &.{index});
    if (is_truthy(wrapped)) {
        return read_property(rt, wrapped, "exports");
    }
    const module = try construct_module(rt, state, filename, parent);
    try assign_property(rt, module, "filename", filename);
    const dirname_method = try read_path_method(rt, state, "dirname");
    const path = try path_of_state(rt, state);
    const directory = try function.call(rt, dirname_method, path, &.{filename});
    try assign_property(rt, module, "path", directory);
    const module_path = try read_property(rt, module, "path");
    const paths = try node_module_paths(rt, state, module_path);
    try assign_property(rt, module, "paths", paths);
    const json = try call_method(rt, filename, "endsWith", &.{node_shared.text_value(rt, ".json")});
    if (is_truthy(json)) {
        const exports = try read_property(rt, outcome.namespace, "default");
        try assign_property(rt, module, "exports", exports);
    } else {
        const has_exports = try operators.has_property_operator(
            rt,
            node_shared.text_value(rt, "module.exports"),
            outcome.namespace,
        );
        if (has_exports) {
            const exports = try read_key(
                rt,
                outcome.namespace,
                node_shared.text_value(rt, "module.exports"),
            );
            try assign_property(rt, module, "exports", exports);
        } else {
            const facade = try require_facade_value(rt, index);
            try assign_property(rt, module, "exports", facade);
        }
    }
    try assign_property(rt, module, "loaded", value_module.true_value);
    _ = try call_collection(rt, state, "registry", "set", &.{ index, module });
    const cache = try state_value(rt, state, "cache");
    try assign_key(rt, cache, filename, module);
    return read_property(rt, module, "exports");
}

//
// Returns whether `file` is a Windows file URL path, a slash, a drive letter, a colon
// and a slash, by testing it with the regular expression the JavaScript module tested
// it with, made afresh as a regular expression literal makes one.
//
pub fn is_windows_file_path(rt: *Runtime, file: Value) Thrown!bool {
    assert(file != value_module.empty_value);
    const prototype = runtime_state.intrinsic(rt, .regexp_prototype);
    const pattern = node_shared.text_value(rt, "^\\/[A-Za-z]:\\/");
    const flags = node_shared.text_value(rt, "");
    const expression = try regexp_builtins.create_regexp(rt, prototype, pattern, flags);
    const tested = try call_method(rt, expression, "test", &.{file});
    assert(tested != value_module.empty_value);
    return is_truthy(tested);
}

//
// Makes node's ERR_INVALID_ARG_VALUE TypeError for a createRequire filename that is
// neither a file URL nor an absolute path, showing the filename as JSON.stringify
// shows it, reading the TypeError constructor before stringifying as the JavaScript
// module read it, and returns the error without throwing it.
//
pub fn invalid_filename_error(rt: *Runtime, filename: Value) Thrown!Value {
    assert(filename != value_module.empty_value);
    const constructor = try node_shared.read_global(rt, "TypeError");
    const json = try node_shared.read_global(rt, "JSON");
    const stringify = try read_property(rt, json, "stringify");
    const shown = try function.call(rt, stringify, json, &.{filename});
    var message = node_shared.text_value(
        rt,
        "The argument 'filename' must be a file URL object, file URL string, or " ++
            "absolute path string. Received ",
    );
    message = try join_text(rt, message, try template_text(rt, shown));
    const made = try function.construct(rt, constructor, &.{message}, constructor);
    try assign_property(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_ARG_VALUE"));
    assert(made != undefined_value);
    return made;
}

//
// node:module's createRequire: makes a require for the module at `filename`, a path
// or a file: URL, which finds the modules compiled into the program, with the require
// table the ES module at that file registered when it has one. A filename that is
// neither a file URL object, a file URL string nor an absolute path string throws
// node's ERR_INVALID_ARG_TYPE or ERR_INVALID_ARG_VALUE.
//
pub fn create_require(rt: *Runtime, state: Value, filename: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(filename != value_module.empty_value);
    var file = filename;
    if (node_shared.has_object_type(file)) {
        const href = try read_property(rt, file, "href");
        if (value_module.is_string(href)) {
            file = try read_property(rt, file, "href");
        }
    }
    if (!value_module.is_string(file)) {
        const expected = "a file URL object, file URL string, or absolute path string";
        const error_value = try invalid_arg_type(rt, "filename", expected, filename);
        return runtime_state.throw_value(rt, error_value);
    }
    const file_url = try call_method(
        rt,
        file,
        "startsWith",
        &.{node_shared.text_value(rt, "file://")},
    );
    if (is_truthy(file_url)) {
        const decode = try node_shared.read_global(rt, "decodeURIComponent");
        const rest = try call_method(rt, file, "slice", &.{number_value(7)});
        file = try function.call(rt, decode, undefined_value, &.{rest});
        if (try is_windows_file_path(rt, file)) {
            file = try call_method(rt, file, "slice", &.{number_value(1)});
        }
    } else {
        const is_absolute_method = try read_path_method(rt, state, "isAbsolute");
        const path = try path_of_state(rt, state);
        const absolute = try function.call(rt, is_absolute_method, path, &.{file});
        if (!is_truthy(absolute)) {
            const error_value = try invalid_filename_error(rt, filename);
            return runtime_state.throw_value(rt, error_value);
        }
    }
    file = try slashes(rt, state, file);
    const trailing = try call_method(rt, file, "endsWith", &.{node_shared.text_value(rt, "/")});
    var directory = file;
    if (!is_truthy(trailing)) {
        const dirname_method = try read_path_method(rt, state, "dirname");
        const path = try path_of_state(rt, state);
        directory = try function.call(rt, dirname_method, path, &.{file});
    }
    const module = try construct_module(rt, state, file, undefined_value);
    try assign_property(rt, module, "filename", file);
    try assign_property(rt, module, "path", directory);
    const paths = try node_module_paths(rt, state, directory);
    try assign_property(rt, module, "paths", paths);
    const index = try module_index_of_path(rt, file);
    const table = try call_collection(rt, state, "esmTables", "get", &.{index});
    if (is_truthy(table)) {
        try define_table(rt, state, module, table);
    }
    const require_function = try make_require_function(rt, state, module);
    assert(object.is_callable(require_function));
    return require_function;
}

//
// createRequire(filename), as the export of that name runs it.
//
pub fn create_require_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const result = try create_require(rt, state, argument(call, 0));
    assert(object.is_callable(result));
    return node_shared.finish_construct(made, result);
}

test {
    _ = @import("node-commonjs.test.zig");
}

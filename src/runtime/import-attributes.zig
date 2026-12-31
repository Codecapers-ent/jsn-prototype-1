//
// The import attributes of `import()` and node's checks of them: the second argument read into a
// list of attributes as V8 reads it (Isolate::GetImportAttributesFromArgument), node's
// validateAttributes from lib/internal/modules/esm/assert.js, and the part of node's module loader
// cache that decides whether those checks run, which loader.js keys by a module's URL and the
// `type` attribute. docs/import-attributes.md explains it.
//

const std = @import("std");
const array = @import("array.zig");
const data_url = @import("data-url.zig");
const errors = @import("errors.zig");
const function = @import("function.zig");
const module_records = @import("module-records.zig");
const object = @import("object.zig");
const program_info = @import("program-info.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const PropertyDescriptor = object.PropertyDescriptor;
const descriptor_field = object.descriptor_field;
const undefined_value = value_module.undefined_value;

//
// Which phase a module is loaded for: the source phase of `import.source()`, which does not link
// the module, or the evaluation phase of `import()`, a static import or a require of an ES module,
// which links it to the modules it imports.
//
pub const Phase = enum {
    source,
    evaluation,
};

//
// The state of a module's job in node's loader cache (loadCache), which holds a job for each
// module the ES module loader has loaded, keyed by its URL and its `type` attribute. A job made
// for the source phase is not linked until an evaluation phase import asks for it again.
//
pub const Job = enum(u8) {
    //
    // The cache holds no job for the module.
    //
    none,

    //
    // The job is being linked: node puts it in the cache before it makes the jobs of the modules
    // it imports, so a cycle finds it there.
    //
    linking,

    //
    // A job made for the source phase, not yet linked.
    //
    source,

    //
    // A linked job.
    //
    loaded,
};

//
// V8's message when the second argument of `import()` is not undefined and not an object.
//
pub const non_object_argument_message = "The second argument to import() must be an object";

//
// V8's message when the `with` option is not undefined and not an object.
//
pub const non_object_attributes_message = "The 'with' option must be an object";

//
// V8's message when an import attribute's value is not a string.
//
pub const non_string_value_message = "Import attribute value must be a string";

//
// How node's validateAttributes treats a module's format: formatTypeMap in assert.js gives the
// `type` attribute each format needs.
//
pub const ValidType = enum {
    //
    // No entry in formatTypeMap, as for node's TypeScript formats, whose attributes are not
    // checked beyond their keys.
    //
    none,

    //
    // kImplicitTypeAttribute, 'javascript', for builtin, commonjs and module: the module takes no
    // `type` attribute.
    //
    implicit,

    //
    // 'json', for a JSON module.
    //
    json,
};

//
// Reads the second argument of `import()`, `options`, into a dense array of its attributes, each
// key followed by its value, as V8's Isolate::GetImportAttributesFromArgument does: undefined
// gives none; anything else that is not an object throws a TypeError; the attributes are the own
// enumerable string keys of options.with, which may be undefined, found first, then each value
// read in turn and checked to be a string. A getter or proxy trap that throws throws the same.
//
pub fn read_import_attributes(rt: *Runtime, options: Value) Thrown!Value {
    const attributes = array.create_array(rt, 0);
    if (options == undefined_value) {
        return attributes;
    }
    if (!value_module.is_object(options)) {
        return errors.throw_type_error(rt, non_object_argument_message);
    }
    const with_key = object.key_from_bytes(rt, "with");
    const attributes_object = try object.get(rt, options, with_key, options);
    if (attributes_object == undefined_value) {
        return attributes;
    }
    if (!value_module.is_object(attributes_object)) {
        return errors.throw_type_error(rt, non_object_attributes_message);
    }
    // KeyAccumulator::GetKeys with ENUMERABLE_STRINGS: the own string keys, each kept when
    // [[GetOwnProperty]] finds it enumerable, before any value is read.
    const keys = array.create_array(rt, 0);
    const list = try object.own_property_keys(rt, attributes_object);
    for (object.keys_of(list)) |key| {
        if (value_module.is_symbol(key)) {
            continue;
        }
        var descriptor: PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, attributes_object, key, &descriptor)) {
            continue;
        }
        if (descriptor.fields & descriptor_field.enumerable == 0) {
            continue;
        }
        array.append(rt, keys, key);
    }
    var position: usize = 0;
    while (position < array.length_of(keys)) : (position += 1) {
        const key = array.dense_elements_of(keys)[position];
        const value = try object.get(rt, attributes_object, key, attributes_object);
        if (!value_module.is_string(value)) {
            return errors.throw_type_error(rt, non_string_value_message);
        }
        array.append(rt, attributes, object.key_to_value(rt, key));
        array.append(rt, attributes, value);
    }
    return attributes;
}

//
// Returns the value of the attribute `name` in `attributes`, the array read_import_attributes
// gives, or EMPTY when it has none.
//
pub fn attribute_value(rt: *Runtime, attributes: Value, name: []const u8) Value {
    const items = array.dense_elements_of(attributes);
    assert(items.len % 2 == 0);
    var position: usize = 0;
    while (position < items.len) : (position += 2) {
        if (string_is(rt, items[position], name)) {
            return items[position + 1];
        }
    }
    return value_module.empty_value;
}

//
// Returns whether the string `value` holds exactly the ASCII bytes `bytes`.
//
pub fn string_is(rt: *Runtime, value: Value, bytes: []const u8) bool {
    assert(value_module.is_string(value));
    return string.equals_latin1(rt, value, bytes);
}

//
// Returns the type node's formatTypeMap gives the format of module `index`, which node's
// defaultGetFormat finds from the file's extension: `.json` is json; `.ts`, `.mts` and `.cts` are
// node's TypeScript formats, which formatTypeMap leaves out; a built-in module, a CommonJS module
// and an ES module take the implicit type.
//
pub fn valid_type_of(rt: *Runtime, index: u64) ValidType {
    return valid_type_of_path(program_info.path_of(module_records.info_of(rt, index)));
}

//
// Returns the type node's formatTypeMap gives the format of the module at `path`, as
// valid_type_of does.
//
pub fn valid_type_of_path(path: []const u8) ValidType {
    if (std.mem.startsWith(u8, path, "node:")) {
        return .implicit;
    }
    if (data_url.is_data_url(path)) {
        return switch (data_url.format_of(path)) {
            .module, .wasm => .implicit,
            .json => .json,
            .unknown => .none,
        };
    }
    if (std.mem.endsWith(u8, path, ".json")) {
        return .json;
    }
    if (std.mem.endsWith(u8, path, ".ts") or std.mem.endsWith(u8, path, ".mts") or
        std.mem.endsWith(u8, path, ".cts"))
    {
        return .none;
    }
    return .implicit;
}

//
// Returns the URL node's errors name module `index` by: its file URL, or `node:` and its name for
// a built-in module.
//
pub fn url_of(rt: *Runtime, index: u64) Value {
    const gpa = runtime_state.system_allocator(rt);
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(gpa);
    module_records.append_module_url(rt, &url, module_records.info_of(rt, index));
    return string.string_from_wtf8(rt, url.items);
}

//
// Returns the URL node's errors name the module at `path` by, as url_of does.
//
pub fn url_of_path(rt: *Runtime, path: []const u8) Value {
    if (std.mem.startsWith(u8, path, "node:")) {
        return string.string_from_wtf8(rt, path);
    }
    const gpa = runtime_state.system_allocator(rt);
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(gpa);
    module_records.append_file_url(rt, &url, path);
    return string.string_from_wtf8(rt, url.items);
}

//
// Returns the export `name` of node:internal/errors, which the compiler compiles into every
// program that calls `import()` or `import.source()`, evaluating the module first if nothing has.
//
pub fn internal_errors_export(rt: *Runtime, name: []const u8) Thrown!Value {
    const program = rt.program.?;
    var index: u64 = 0;
    while (index < program.module_count) : (index += 1) {
        const path = program_info.path_of(module_records.info_of(rt, index));
        if (std.mem.eql(u8, path, "node:internal/errors")) {
            break;
        }
    }
    assert(index < program.module_count);
    if (module_records.record_of(rt, index).status != .evaluated) {
        _ = module_records.evaluate(rt, index);
    }
    assert(module_records.record_of(rt, index).evaluation_error == value_module.empty_value);
    const namespace = module_records.namespace_of(rt, index);
    return object.get(rt, namespace, object.key_from_bytes(rt, name), namespace);
}

//
// Throws `new codes[code](...arguments)` with node:internal/errors' class for `code`, as
// assert.js throws ERR_IMPORT_ATTRIBUTE_MISSING and the others.
//
pub fn throw_coded(rt: *Runtime, code: []const u8, arguments: []const Value) Thrown {
    const codes = try internal_errors_export(rt, "codes");
    const constructor = try object.get(rt, codes, object.key_from_bytes(rt, code), codes);
    const made = try function.construct(rt, constructor, arguments, constructor);
    return runtime_state.throw_value(rt, made);
}

//
// node's validateAttributes(url, format, importAttributes) for module `index`: an attribute other
// than `type` throws ERR_IMPORT_ATTRIBUTE_UNSUPPORTED; then a module of a format with no type in
// formatTypeMap takes any type, one of the implicit type takes none, and a JSON module needs
// `type: "json"`, throwing ERR_IMPORT_ATTRIBUTE_MISSING when it has no type. A wrong type goes to
// handleInvalidType.
//
pub fn validate_attributes(rt: *Runtime, index: u64, attributes: Value) Thrown!void {
    return validate_attributes_of_path(rt, program_info.path_of(module_records.info_of(rt, index)), url_of(rt, index), attributes);
}

//
// validate_attributes for the module at `path`, which may not be in the program, and whose URL is
// `url`.
//
pub fn validate_attributes_of_path(rt: *Runtime, path: []const u8, url: Value, attributes: Value) Thrown!void {
    var position: usize = 0;
    while (position < array.length_of(attributes)) : (position += 2) {
        const items = array.dense_elements_of(attributes);
        const key = items[position];
        if (!string_is(rt, key, "type")) {
            return throw_coded(rt, "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED", &.{ key, items[position + 1], url });
        }
    }
    const type_value = attribute_value(rt, attributes, "type");
    switch (valid_type_of_path(path)) {
        .none => return,
        .implicit => {
            if (type_value == value_module.empty_value) {
                return;
            }
            return handle_invalid_type(rt, url, type_value);
        },
        .json => {
            if (type_value != value_module.empty_value and string_is(rt, type_value, "json")) {
                return;
            }
            if (type_value == value_module.empty_value) {
                return throw_coded(rt, "ERR_IMPORT_ATTRIBUTE_MISSING", &.{
                    url,
                    string.string_from_latin1(rt, "type"),
                    string.string_from_latin1(rt, "json"),
                });
            }
            return handle_invalid_type(rt, url, type_value);
        },
    }
}

//
// node's handleInvalidType(url, type): validateString(type, 'type'), then
// ERR_IMPORT_ATTRIBUTE_UNSUPPORTED for a type node does not support, of which `json` is the only
// one (`text` needs node's --experimental-import-text, a flag jsn has no command line for), and
// ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE for a supported type the module's format does not have.
//
pub fn handle_invalid_type(rt: *Runtime, url: Value, type_value: Value) Thrown {
    const validate_string = try internal_errors_export(rt, "validateString");
    _ = try function.call(rt, validate_string, undefined_value, &.{ type_value, string.string_from_latin1(rt, "type") });
    if (!string_is(rt, type_value, "json")) {
        return throw_coded(rt, "ERR_IMPORT_ATTRIBUTE_UNSUPPORTED", &.{ string.string_from_latin1(rt, "type"), type_value, url });
    }
    return throw_coded(rt, "ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE", &.{ url, type_value });
}

//
// Throws node's error for the static import whose attributes it refuses, from `message`, the
// failure message of a module with module_flag_failed_attributes.
//
pub fn throw_failed_attributes(rt: *Runtime, message: []const u8) Thrown {
    var strings: program_info.FailedAttributes = .{ .rest = message };
    const path = strings.next().?;
    const attributes = array.create_array(rt, 0);
    while (strings.next()) |text| {
        array.append(rt, attributes, string.string_from_wtf8(rt, text));
    }
    try validate_attributes_of_path(rt, path, url_of_path(rt, path), attributes);
    unreachable;
}

//
// Returns the module of the program that is module `index` under the `type` attribute of
// `attributes`: node runs a TypeScript file once for each type it is imported with, so the program
// holds a module for each type the compiler could read, and `index` can be another of them. Any
// other module is the same under every type it takes. A type that the program holds no module for,
// which only a type worked out while the program runs can name, gives the one module of a CommonJS
// file, which runs once in node too, and throws an EvalError for an ES module, once node's checks
// of the attributes have passed.
//
pub fn instance_of(rt: *Runtime, index: u64, attributes: Value) Thrown!u64 {
    const module = module_records.info_of(rt, index);
    const path = program_info.path_of(module);
    if (valid_type_of_path(path) != .none) {
        return index;
    }
    const type_value = attribute_value(rt, attributes, "type");
    const gpa = runtime_state.system_allocator(rt);
    var wanted: std.ArrayList(u8) = .empty;
    defer wanted.deinit(gpa);
    if (type_value != value_module.empty_value) {
        errors.append_string(rt, &wanted, type_value);
    }
    var untyped: ?u64 = null;
    for (program_info.modules_of(rt.program.?), 0..) |*other, position| {
        if (!std.mem.eql(u8, program_info.path_of(other), path) or
            !std.mem.eql(u8, program_info.url_suffix_of(other), program_info.url_suffix_of(module)))
        {
            continue;
        }
        const import_type = program_info.import_type_of(other) orelse {
            if (type_value == value_module.empty_value) {
                return position;
            }
            if (other.flags & program_info.module_flag_commonjs != 0) {
                untyped = position;
            }
            continue;
        };
        if (type_value != value_module.empty_value and std.mem.eql(u8, import_type, wanted.items)) {
            return position;
        }
    }
    try validate_attributes(rt, index, attributes);
    if (untyped) |position| {
        return position;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(gpa);
    errors.append_text(rt, &message, "jsn cannot load a module at run time that it did not compile: '");
    errors.append_text(rt, &message, path);
    errors.append_text(rt, &message, "' with this import type. Write the import's options with the type as a string so jsn " ++
        "compiles it into the program.");
    return errors.throw_built(rt, .eval_error, &message);
}

//
// Returns whether node's loader cache holds a job for module `index` under the `type` attribute
// of `attributes`. jsn gives each module one job, made under the type its format takes, which is
// the only type a job can have passed validate_attributes with, `type: "json"` for a JSON module
// and none for any other. A TypeScript file is a module for each type (instance_of), so its job is
// under the type of `attributes`.
//
pub fn has_job(rt: *Runtime, index: u64, attributes: Value) bool {
    if (module_records.record_of(rt, index).job == .none) {
        return false;
    }
    const type_value = attribute_value(rt, attributes, "type");
    return switch (valid_type_of(rt, index)) {
        .none => true,
        .implicit => type_value == value_module.empty_value,
        .json => type_value != value_module.empty_value and string_is(rt, type_value, "json"),
    };
}

//
// Loads module `index` for an `import()` or `import.source()` with `attributes`, as node's
// getOrCreateModuleJob does once the specifier has resolved: a job already in the cache is used
// as it is, with no check; otherwise defaultLoad checks the attributes, throwing what
// validate_attributes throws, and a module that loads makes its job. A module that cannot run
// gets no job: the import rejects with its error when it is evaluated.
//
pub fn load_module(rt: *Runtime, index: u64, attributes: Value, phase: Phase) Thrown!void {
    if (has_job(rt, index, attributes)) {
        if (phase == .evaluation) {
            try make_job(rt, index, .evaluation);
        }
        return;
    }
    try validate_attributes(rt, index, attributes);
    try make_job(rt, index, phase);
}

//
// Makes the job of module `index` with mark_job, and throws node's error when it stopped at a static
// import whose attributes node refuses for a module it has not loaded.
//
pub fn make_job(rt: *Runtime, index: u64, phase: Phase) Thrown!void {
    if (mark_job(rt, index, phase)) {
        return;
    }
    const table = module_records.table_of(rt);
    if (table.refused_import) |message| {
        table.refused_import = null;
        return throw_failed_attributes(rt, message);
    }
}

//
// Returns whether node refuses a static import of a module on the way to its request `position`:
// the attributes of the import are for a module with no job. Keeps why in the module table.
//
pub fn is_import_refused(rt: *Runtime, conditions: *program_info.LoadConditions, position: u64) bool {
    while (true) {
        var after = conditions.*;
        const condition = after.next() orelse return false;
        if (condition.position != position) {
            return false;
        }
        conditions.* = after;
        if (condition.module == 0xFFFF_FFFF or module_records.record_of(rt, condition.module).job == .none) {
            module_records.table_of(rt).refused_import = condition.message;
            return true;
        }
    }
}

//
// Makes the job of module `index` for `phase` in node's loader cache, and for the evaluation phase
// the jobs of every module it imports statically, as ModuleJobSync's syncLink makes them in the
// order of its imports, the job in the cache while they are made. Returns false when the module,
// or one it imports, cannot be loaded: node's load throws, so the jobs on the way to it are taken
// out of the cache again, and those that loaded before it stay, which the compiler listed as the
// modules the failed one requests. A source phase job that an
// evaluation phase import links stays in the cache even when linking fails, as syncLink leaves a
// job that was there before.
//
pub fn mark_job(rt: *Runtime, index: u64, phase: Phase) bool {
    const record = module_records.record_of(rt, index);
    const before = record.job;
    switch (before) {
        .linking, .loaded => return true,
        .source => {
            if (phase == .source) {
                return true;
            }
        },
        .none => {
            const flags = module_records.info_of(rt, index).flags;
            if (flags & program_info.module_flags_failed_load != 0) {
                if (phase == .evaluation) {
                    _ = mark_requests(rt, index);
                } else if (!module_records.is_broken(module_records.info_of(rt, index))) {
                    // A source phase import loads the module alone.
                    module_records.record_of(rt, index).job = .source;
                    return true;
                }
                return false;
            }
            if (phase == .source) {
                record.job = .source;
                return true;
            }
        },
    }
    record.job = .linking;
    if (!mark_requests(rt, index)) {
        module_records.record_of(rt, index).job = if (before == .source) .loaded else .none;
        return false;
    }
    module_records.record_of(rt, index).job = .loaded;
    return true;
}

//
// Makes the jobs of the modules that module `index` requests, in order, and returns false at the
// first that cannot be loaded or whose import attributes node refuses. The namespace of a CommonJS
// module under a query, a fragment or a type requests the module itself, which node's CommonJS
// loader loads without a job.
//
pub fn mark_requests(rt: *Runtime, index: u64) bool {
    const module = module_records.info_of(rt, index);
    var conditions = program_info.conditions_of(module);
    const requested = program_info.requested_modules_of(module);
    for (requested, 0..) |required, position| {
        if (is_import_refused(rt, &conditions, position)) {
            return false;
        }
        const other = module_records.info_of(rt, required);
        if (program_info.instance_of(module) != null and program_info.instance_of(other) == null and
            other.flags & program_info.module_flag_commonjs != 0 and
            std.mem.eql(u8, program_info.path_of(module), program_info.path_of(other)))
        {
            continue;
        }
        if (!mark_job(rt, required, .evaluation)) {
            return false;
        }
    }
    return !is_import_refused(rt, &conditions, requested.len);
}

//
// Notes that the program's entry module is `entry`, which import.meta.main tells, and makes the jobs
// node's ES module loader has for such a program: the
// entry module's and those of the modules it imports, when it is an ES module. node runs a
// CommonJS entry module with its CommonJS loader, which makes no job.
//
pub fn mark_entry(rt: *Runtime, entry: u64) void {
    module_records.table_of(rt).entry = entry;
    if (module_records.info_of(rt, entry).flags & program_info.module_flag_commonjs != 0) {
        return;
    }
    _ = mark_job(rt, entry, .evaluation);
}

//
// Makes the jobs of a `require` of module `index` when node loads it with its ES module loader: an
// ES module and what it imports. node's CommonJS loader loads a CommonJS module, a JSON file and a
// built-in module without a job.
//
pub fn mark_required(rt: *Runtime, index: u64) Thrown!void {
    const module = module_records.info_of(rt, index);
    if (module.flags & program_info.module_flag_commonjs != 0) {
        return;
    }
    const path = program_info.path_of(module);
    if (std.mem.startsWith(u8, path, "node:") or std.mem.endsWith(u8, path, ".json")) {
        return;
    }
    try make_job(rt, index, .evaluation);
}

test {
    _ = @import("import-attributes.test.zig");
}

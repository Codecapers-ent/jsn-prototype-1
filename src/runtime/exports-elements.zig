//
// The runtime ABI functions for private names, super property references, tagged template
// objects, arguments objects and import() of a computed specifier (docs: runtime-abi.md).
//

const std = @import("std");
const array = @import("array.zig");
const conversions = @import("conversions.zig");
const data_url = @import("data-url.zig");
const errors = @import("errors.zig");
const exports = @import("exports.zig");
const function = @import("function.zig");
const import_attributes = @import("import-attributes.zig");
const platform_module = @import("platform.zig");
const module_records = @import("module-records.zig");
const module_resolution = @import("module-resolution.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const program_info = @import("program-info.zig");
const promise = @import("promise.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

const attribute = property_table.attribute;
const result_of = runtime_state.result_of;
const exception_value = value_module.exception_value;
const undefined_value = value_module.undefined_value;

//
// Private names. A private name is a symbol with the private bit; a private element is an own
// entry of the object's property table under that symbol (property key lists skip them): a field
// is a writable data entry, a method a read-only data entry, an accessor an accessor entry.
//

pub export fn jsn_private_name_create(rt: *Runtime, bytes: u64, length: u64) callconv(.c) Value {
    const description = string.string_from_wtf8(rt, exports.bytes_of(bytes, length));
    return symbol.create_private_name(rt, description);
}

//
// Returns the position of `name` in the object's property table, or null when the object has no
// such private element.
//
pub fn find_private(rt: *Runtime, target: Value, name: Value) ?u32 {
    if (!value_module.is_object(target)) {
        return null;
    }
    return property_table.find_entry(rt, object_layout.object_of(target).properties, name);
}

//
// Returns the private element entry at a position found by find_private.
//
pub fn private_entry(target: Value, position: u32) *property_table.Entry {
    return &property_table.entries_of(object_layout.object_of(target).properties)[position];
}

//
// Throws a TypeError of a prefix, the private name's "#x" text and a suffix.
//
pub fn throw_private(rt: *Runtime, prefix: []const u8, name: Value, suffix: []const u8) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, prefix);
    errors.append_string(rt, &message, symbol.description_of(name));
    errors.append_text(rt, &message, suffix);
    return errors.throw_built(rt, .type_error, &message);
}

//
// The object a private reference's base is looked up on: an object as it is; a primitive is
// coerced (null and undefined throw) and can hold no private element.
//
pub fn private_base(rt: *Runtime, target: Value) Thrown!Value {
    if (value_module.is_object(target)) {
        return target;
    }
    return conversions.to_object(rt, target);
}

pub export fn jsn_private_get(rt: *Runtime, target: Value, name: Value) callconv(.c) Value {
    return result_of(private_get(rt, target, name));
}

//
// PrivateGet: the field's value, the method, or the getter's result.
//
pub fn private_get(rt: *Runtime, target: Value, name: Value) Thrown!Value {
    const base = try private_base(rt, target);
    const position = find_private(rt, base, name) orelse {
        return throw_private(rt, "Cannot read private member ", name, " from an object whose class did not declare it");
    };
    const entry = private_entry(base, position);
    if (entry.attributes & attribute.accessor == 0) {
        return entry.value;
    }
    if (entry.value == undefined_value) {
        return throw_private(rt, "'", name, "' was defined without a getter");
    }
    return function.call(rt, entry.value, target, &.{});
}

pub export fn jsn_private_set(rt: *Runtime, target: Value, name: Value, value: Value) callconv(.c) Value {
    return result_of(private_set(rt, target, name, value));
}

//
// PrivateSet: writes a field, calls a setter, throws for a method or a missing setter. Returns
// the value.
//
pub fn private_set(rt: *Runtime, target: Value, name: Value, value: Value) Thrown!Value {
    const base = try private_base(rt, target);
    const position = find_private(rt, base, name) orelse {
        return throw_private(rt, "Cannot write private member ", name, " to an object whose class did not declare it");
    };
    const entry = private_entry(base, position);
    if (entry.attributes & attribute.accessor == 0) {
        if (entry.attributes & attribute.writable == 0) {
            return errors.throw_type_error(rt, "Private method is not writable");
        }
        entry.value = value;
        return value;
    }
    if (entry.setter == undefined_value) {
        return throw_private(rt, "'", name, "' was defined without a setter");
    }
    const arguments = [_]Value{value};
    _ = try function.call(rt, entry.setter, target, &arguments);
    return value;
}

pub export fn jsn_private_define(rt: *Runtime, target: Value, name: Value, value: Value) callconv(.c) Value {
    return result_of(private_define(rt, target, name, value));
}

//
// PrivateFieldAdd: adds a field (even to a non-extensible object); throws when the object has
// the name already.
//
pub fn private_define(rt: *Runtime, target: Value, name: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(target));
    if (find_private(rt, target, name) != null) {
        return throw_private(rt, "Cannot initialize ", name, " twice on the same object");
    }
    object.add_property(rt, target, name, value, undefined_value, attribute.writable);
    return value;
}

pub export fn jsn_private_define_method(rt: *Runtime, target: Value, name: Value, method: Value, kind: u64) callconv(.c) Value {
    return result_of(private_define_method(rt, target, name, method, kind));
}

//
// PrivateMethodOrAccessorAdd: kind 0 a method, 1 a getter, 2 a setter. A getter and a setter of
// one name arrive as two calls and merge into one accessor element.
//
pub fn private_define_method(rt: *Runtime, target: Value, name: Value, method: Value, kind: u64) Thrown!Value {
    assert(value_module.is_object(target));
    assert(kind <= 2);
    const position = find_private(rt, target, name) orelse {
        switch (kind) {
            0 => object.add_property(rt, target, name, method, undefined_value, 0),
            1 => object.add_property(rt, target, name, method, undefined_value, attribute.accessor),
            else => object.add_property(rt, target, name, undefined_value, method, attribute.accessor),
        }
        return target;
    };
    const entry = private_entry(target, position);
    if (kind == 1 and entry.attributes & attribute.accessor != 0 and entry.value == undefined_value) {
        entry.value = method;
        return target;
    }
    if (kind == 2 and entry.attributes & attribute.accessor != 0 and entry.setter == undefined_value) {
        entry.setter = method;
        return target;
    }
    return errors.throw_type_error(rt, "Cannot initialize private methods of class twice on the same object");
}

pub export fn jsn_private_in(rt: *Runtime, name: Value, target: Value) callconv(.c) Value {
    return result_of(private_in(rt, name, target));
}

//
// `#x in object`: throws a TypeError when the right side is not an object.
//
pub fn private_in(rt: *Runtime, name: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) {
        return throw_private(rt, "Cannot use 'in' operator to search for '", name, "' in a non-object");
    }
    return value_module.from_boolean(find_private(rt, target, name) != null);
}

//
// Super property references.
//

//
// GetSuperBase: the home object's prototype, coerced to an object (null throws).
//
pub fn super_base(rt: *Runtime, home_object: Value) Thrown!Value {
    assert(value_module.is_object(home_object));
    const base = try object.get_prototype_of(rt, home_object);
    if (base == value_module.null_value) {
        return errors.throw_type_error(rt, "Cannot read properties of null (reading a super property)");
    }
    return base;
}

pub export fn jsn_get_super_property(rt: *Runtime, home_object: Value, this: Value, key: Value) callconv(.c) Value {
    return result_of(get_super_property(rt, home_object, this, key));
}

pub fn get_super_property(rt: *Runtime, home_object: Value, this: Value, key: Value) Thrown!Value {
    const base = try super_base(rt, home_object);
    const property_key = try conversions.to_property_key(rt, key);
    return object.get(rt, base, property_key, this);
}

pub export fn jsn_set_super_property(rt: *Runtime, home_object: Value, this: Value, key: Value, value: Value) callconv(.c) Value {
    return result_of(set_super_property(rt, home_object, this, key, value));
}

//
// A strict super property assignment: [[Set]] on the super base with `this` as the receiver;
// a refused write throws. Returns the value.
//
pub fn set_super_property(rt: *Runtime, home_object: Value, this: Value, key: Value, value: Value) Thrown!Value {
    const base = try super_base(rt, home_object);
    const property_key = try conversions.to_property_key(rt, key);
    if (!try object.set(rt, base, property_key, value, this)) {
        return errors.throw_type_error_key(rt, "Cannot assign to read only property '", property_key, "' of object");
    }
    return value;
}

pub export fn jsn_set_super_property_non_strict(rt: *Runtime, home_object: Value, this: Value, key: Value, value: Value) callconv(.c) Value {
    return result_of(set_super_property_non_strict(rt, home_object, this, key, value));
}

//
// A super property assignment in non-strict code: [[Set]] on the super base with `this` as the
// receiver, where a refused write is ignored, as PutValue does when the reference is not strict.
// Returns the value.
//
pub fn set_super_property_non_strict(rt: *Runtime, home_object: Value, this: Value, key: Value, value: Value) Thrown!Value {
    const base = try super_base(rt, home_object);
    const property_key = try conversions.to_property_key(rt, key);
    _ = try object.set(rt, base, property_key, value, this);
    return value;
}

//
// Tagged templates.
//

//
// GetTemplateObject: the frozen strings array of a template site, with its frozen `raw` array,
// made on first use and cached in the program global `cell`. `info` is the record lowering
// writes: a u64 part count, then per part a u64 cooked length (all ones for undefined), a u64
// raw length, the cooked and raw WTF-8 bytes and padding to 8.
//
pub export fn jsn_template_object(rt: *Runtime, cell: u64, info: u64) callconv(.c) Value {
    const slot: *Value = @ptrFromInt(cell);
    if (slot.* != 0) {
        return slot.*;
    }
    const record: [*]const u8 = @ptrFromInt(info);
    const count = std.mem.readInt(u64, record[0..8], .little);
    const strings = array.create_array_from(rt, &.{});
    const raw = array.create_array_from(rt, &.{});
    var offset: usize = 8;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const cooked_length = std.mem.readInt(u64, record[offset..][0..8], .little);
        const raw_length: usize = @intCast(std.mem.readInt(u64, record[offset + 8 ..][0..8], .little));
        offset += 16;
        var cooked_bytes: usize = 0;
        var cooked = undefined_value;
        if (cooked_length != std.math.maxInt(u64)) {
            cooked_bytes = @intCast(cooked_length);
            cooked = string.string_from_wtf8(rt, record[offset..][0..cooked_bytes]);
        }
        const raw_text = string.string_from_wtf8(rt, record[offset + cooked_bytes ..][0..raw_length]);
        offset += std.mem.alignForward(usize, cooked_bytes + raw_length, 8);
        array.append(rt, strings, cooked);
        array.append(rt, raw, raw_text);
    }
    _ = object.set_integrity_level(rt, raw, true) catch unreachable;
    object.define_property_with_attributes(rt, strings, object.key_from_bytes(rt, "raw"), raw, 0);
    _ = object.set_integrity_level(rt, strings, true) catch unreachable;
    slot.* = strings;
    return strings;
}

//
// Arguments objects.
//

//
// CreateUnmappedArgumentsObject: an ordinary object of class arguments with the indexed values,
// `length`, Symbol.iterator (%Array.prototype.values%) and a `callee` accessor that throws.
//
pub export fn jsn_arguments_create(rt: *Runtime, count: u64, values: u64, callee: Value) callconv(.c) Value {
    _ = callee;
    const arguments = __arguments_create(rt, count, values);
    const thrower = runtime_state.intrinsic(rt, .throw_type_error);
    object.define_accessor_with_attributes(rt, arguments, object.key_from_bytes(rt, "callee"), thrower, thrower, 0);
    return arguments;
}

//
// CreateMappedArgumentsObject, the arguments object of a non-strict function with a simple
// parameter list: the indexed values, `length`, Symbol.iterator and `callee`, the function
// itself, as a writable and configurable data property, and a map that ties each index below
// both the argument count and the parameter count to its parameter, so a write to either shows
// in the other. `environment` is the function's environment, which holds the parameters, and
// `map` the address of little-endian u32s: the parameter count, then the environment index of
// each parameter, 0xFFFFFFFF for one that maps nothing because a later parameter repeats its
// name. arguments-object.zig gives the object its exotic behaviour.
//
pub export fn jsn_arguments_create_mapped(
    rt: *Runtime,
    count: u64,
    values: u64,
    callee: Value,
    environment: u64,
    map: u64,
) callconv(.c) Value {
    const arguments = __arguments_create(rt, count, values);
    const hidden = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(rt, arguments, object.key_from_bytes(rt, "callee"), callee, hidden);
    if (map == 0) {
        return arguments;
    }
    const words: [*]const u8 = @ptrFromInt(map);
    const parameter_count = std.mem.readInt(u32, words[0..4], .little);
    const mapped_count = @min(count, parameter_count);
    if (mapped_count == 0) {
        return arguments;
    }
    const indexes = words + 4;
    const entries = value_array.allocate_value_array(rt, mapped_count);
    const slots = value_array.values_of(entries);
    for (0..mapped_count) |index| {
        const slot = std.mem.readInt(u32, indexes[4 * index ..][0..4], .little);
        slots[index] = if (slot == 0xFFFFFFFF) undefined_value else value_module.from_number(@floatFromInt(slot));
    }
    const layout = object_layout.layout_of(object_layout.ArgumentsObject, arguments);
    layout.environment = environment;
    layout.map = entries;
    layout.map_length = mapped_count;
    return arguments;
}

//
// The arguments object both kinds share: the indexed values, `length` and Symbol.iterator.
//
pub fn __arguments_create(rt: *Runtime, count: u64, values: u64) Value {
    const prototype = runtime_state.intrinsic(rt, .object_prototype);
    const made = object.allocate_object(rt, object_layout.ArgumentsObject, .arguments, prototype);
    made.environment = 0;
    made.map = 0;
    made.map_length = 0;
    const arguments = object_layout.value_of_object(&made.object);
    for (exports.values_of(count, values), 0..) |value, index| {
        object.add_property(rt, arguments, object.index_key(@intCast(index)), value, undefined_value, attribute.default_data);
    }
    const length = value_module.from_number(@floatFromInt(count));
    const hidden = attribute.writable | attribute.configurable;
    object.define_property_with_attributes(rt, arguments, runtime_state.name_value(rt, .length), length, hidden);
    const iterator = runtime_state.well_known_symbol(rt, .iterator);
    const values_function = runtime_state.intrinsic(rt, .array_prototype_values);
    object.define_property_with_attributes(rt, arguments, iterator, values_function, hidden);
    return arguments;
}

//
// import() of the specifier `specifier`, a string literal of module `referrer`, which the compiler
// found module `module_index` for, or none.
//
pub export fn jsn_dynamic_import(
    rt: *Runtime,
    module_index: u64,
    referrer: u64,
    specifier: Value,
    options: Value,
) callconv(.c) Value {
    if (module_index == module_records.missing_module) {
        return result_of(dynamic_import_specifier(rt, referrer, specifier, options));
    }
    return result_of(module_records.dynamic_import(rt, module_index, options));
}

//
// import.source() of a specifier, as jsn_dynamic_import has it.
//
pub export fn jsn_dynamic_import_source(
    rt: *Runtime,
    module_index: u64,
    referrer: u64,
    specifier: Value,
    options: Value,
) callconv(.c) Value {
    _ = options;
    if (module_index == module_records.missing_module) {
        return result_of(dynamic_import_source_specifier(rt, referrer, specifier));
    }
    return result_of(module_records.dynamic_import_source(rt, module_index));
}

//
// import() of a computed specifier.
//
pub export fn jsn_dynamic_import_specifier(rt: *Runtime, referrer: u64, specifier: Value, options: Value) callconv(.c) Value {
    return result_of(dynamic_import_specifier(rt, referrer, specifier, options));
}

//
// import.source() of a computed specifier.
//
pub export fn jsn_dynamic_import_source_specifier(rt: *Runtime, referrer: u64, specifier: Value, options: Value) callconv(.c) Value {
    _ = options;
    return result_of(dynamic_import_source_specifier(rt, referrer, specifier));
}

//
// Keeps the code that makes the error of a module whose import names nothing
// (module_records.failure_reason). The linker keeps this for a program with such a module, by its
// name (linker.module_resolution_symbol).
//
pub export fn jsn_keep_module_resolution() callconv(.c) void {
    std.mem.doNotOptimizeAway(&module_resolution.kept_functions);
}

//
// Finds the module `specifier` names in module `referrer`, as node's loader does, or throws why
// it cannot be loaded, with its text in `gpa`, an arena.
//
pub fn find_import(rt: *Runtime, gpa: std.mem.Allocator, referrer: u64, specifier: Value) Thrown!module_resolution.Found {
    std.mem.doNotOptimizeAway(&module_resolution.kept_functions);
    var bytes: errors.MessageText = .empty;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    errors.append_string(rt, &bytes, specifier);
    var parent_url: std.ArrayList(u8) = .empty;
    defer parent_url.deinit(runtime_state.system_allocator(rt));
    module_records.append_module_url(rt, &parent_url, module_records.info_of(rt, referrer));
    return module_resolution.find_import(rt, gpa, parent_url.items, bytes.items);
}

//
// ToString(specifier) (a throw rejects the promise), then the source phase import of the module it
// names, as module_records.dynamic_import_source gives it, or a rejected promise when it names none
// that is compiled in.
//
pub fn dynamic_import_source_specifier(rt: *Runtime, referrer: u64, specifier: Value) Thrown!Value {
    const text = conversions.to_string(rt, specifier) catch {
        return module_records.rejected_promise(rt);
    };
    var arena: std.heap.ArenaAllocator = .init(runtime_state.system_allocator(rt));
    defer arena.deinit();
    const found = find_import(rt, arena.allocator(), referrer, text) catch {
        return module_records.failed_import(rt, promise.take_exception(rt));
    };
    switch (found) {
        .module => |index| return module_records.dynamic_import_source(rt, index),
        .not_compiled => |missing| {
            var jobs = module_records.import_settle_jobs;
            throw_source_not_compiled(rt, missing, &jobs) catch {
                const result = promise.create_intrinsic_promise(rt);
                module_records.settle_import_later(rt, result, promise.take_exception(rt), true, jobs);
                return result;
            };
        },
    }
}

//
// ToString(specifier) (a throw rejects the promise), then the import attributes of `options` (a
// throw rejects the promise), as EvaluateImportCall takes them in that order, then the import of the
// module the specifier names, or a rejected promise when it names none that is compiled in: with
// node's error, or, for a module node would load, with throw_not_compiled's.
//
pub fn dynamic_import_specifier(rt: *Runtime, referrer: u64, specifier: Value, options: Value) Thrown!Value {
    const text = conversions.to_string(rt, specifier) catch {
        return module_records.rejected_promise(rt);
    };
    const attributes = import_attributes.read_import_attributes(rt, options) catch {
        return module_records.rejected_promise(rt);
    };
    var arena: std.heap.ArenaAllocator = .init(runtime_state.system_allocator(rt));
    defer arena.deinit();
    const found = find_import(rt, arena.allocator(), referrer, text) catch {
        return module_records.failed_import(rt, promise.take_exception(rt));
    };
    switch (found) {
        .module => |index| return module_records.dynamic_import_with(rt, index, attributes),
        .not_compiled => |missing| {
            throw_not_compiled(rt, missing) catch {};
            return module_records.failed_import(rt, promise.take_exception(rt));
        },
    }
}

//
// Throws why a source phase import of the module `missing`, which node would load and the program does
// not hold, fails, as node's loader does without running the module: for
// JSON ERR_IMPORT_ATTRIBUTE_MISSING (a source phase import takes no attributes), and for JavaScript
// node's ERR_SOURCE_PHASE_NOT_DEFINED SyntaxError, since a JavaScript module has no source object. A
// file that cannot be read as either would need jsn to compile it while the program runs, so it
// throws the EvalError throw_not_compiled gives. `jobs` holds how many jobs after the call the
// import() rejects, and gets one more for the SyntaxError, which node throws once the module's job
// has loaded.
//
pub fn throw_source_not_compiled(rt: *Runtime, missing: module_resolution.NotCompiled, jobs: *u32) Thrown!noreturn {
    const name = missing.path;
    const url = try string.concat(rt, import_attributes.url_of_path(rt, name), string.string_from_wtf8(rt, missing.url_suffix));
    if (import_attributes.valid_type_of_path(name) == .json) {
        return import_attributes.throw_coded(rt, "ERR_IMPORT_ATTRIBUTE_MISSING", &.{
            url,
            string.string_from_wtf8(rt, "type"),
            string.string_from_wtf8(rt, "json"),
        });
    }
    const is_javascript = std.mem.endsWith(u8, name, ".js") or std.mem.endsWith(u8, name, ".mjs") or
        std.mem.endsWith(u8, name, ".cjs") or (data_url.is_data_url(name) and data_url.format_of(name) == .module);
    if (!is_javascript) {
        return throw_not_compiled(rt, missing);
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Source phase import object is not defined for module '");
    errors.append_string(rt, &message, url);
    errors.append_text(rt, &message, "'");
    const reason = errors.create_error(rt, .syntax_error, message.items);
    jobs.* += 1;
    try object.set_property(rt, reason, object.key_from_bytes(rt, "code"), string.string_from_wtf8(rt, "ERR_SOURCE_PHASE_NOT_DEFINED"));
    return runtime_state.throw_value(rt, reason);
}

//
// Throws jsn's EvalError for a module node would load that was not compiled into the program.
//
pub fn throw_not_compiled(rt: *Runtime, missing: module_resolution.NotCompiled) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "jsn cannot load a module at run time that it did not compile: '");
    errors.append_text(rt, &message, missing.path);
    errors.append_text(rt, &message, missing.url_suffix);
    errors.append_text(rt, &message, "'. Import it with a string literal so jsn compiles it into the program.");
    return errors.throw_built(rt, .eval_error, &message);
}

test {
    _ = @import("exports-elements.test.zig");
}

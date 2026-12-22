//
// Module namespace exotic objects: `import * as ns`, `export * as ns` and import(). Their string
// keys are the module's exported names in code unit order, each reading the live binding in the
// exporting module's environment; symbol keys (Symbol.toStringTag) are ordinary properties.
//

const std = @import("std");
const conversions = @import("conversions.zig");
const errors = @import("errors.zig");
const intern = @import("intern.zig");
const module_records = @import("module-records.zig");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const program_info = @import("program-info.zig");
const property_table = @import("property-table.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_array = @import("value-array.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const ModuleNamespaceObject = object_layout.ModuleNamespaceObject;
const PropertyDescriptor = object.PropertyDescriptor;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const descriptor_field = object.descriptor_field;
const undefined_value = value_module.undefined_value;

//
// Makes the namespace object of module `index`: no prototype, not extensible, the exported names
// as interned strings, and Symbol.toStringTag "Module".
//
pub fn create_namespace(rt: *Runtime, index: u64) Value {
    return __create(rt, index, false);
}

//
// The name a require facade adds to an ES module's exports, the way node marks the object
// `require` gives for an ES module with a default export.
//
pub const es_module_name = "__esModule";

//
// Makes the object `require` gives for module `index`, an ES module: its namespace object, or,
// when the module has a default export and exports no "__esModule", a namespace object with one
// more name, "__esModule", whose value is true, as node gives.
//
pub fn create_require_facade(rt: *Runtime, index: u64) Value {
    const exports = program_info.exports_of(module_records.info_of(rt, index));
    var has_default = false;
    for (exports) |*record| {
        const name = program_info.export_name_of(record);
        if (std.mem.eql(u8, name, es_module_name)) {
            return module_records.namespace_of(rt, index);
        }
        if (std.mem.eql(u8, name, "default")) {
            has_default = true;
        }
    }
    if (!has_default) {
        return module_records.namespace_of(rt, index);
    }
    return __create(rt, index, true);
}

//
// Makes a namespace object of module `index`, with "__esModule" among its names in code unit
// order when `adds_es_module`.
//
pub fn __create(rt: *Runtime, index: u64, adds_es_module: bool) Value {
    const made = object.allocate_object(rt, ModuleNamespaceObject, .module_namespace, value_module.null_value);
    made.module_index = index;
    made.names = 0;
    made.name_count = 0;
    made.es_module_marker = 0;
    const namespace = object_layout.value_of_object(&made.object);
    const exports = program_info.exports_of(module_records.info_of(rt, index));
    const count = exports.len + @intFromBool(adds_es_module);
    if (count > 0) {
        const names = value_array.allocate_value_array(rt, count);
        made.names = names;
        var position: usize = 0;
        for (exports) |*record| {
            const name = program_info.export_name_of(record);
            if (adds_es_module and made.es_module_marker == 0 and std.mem.lessThan(u8, es_module_name, name)) {
                value_array.values_of(names)[position] = intern.intern_wtf8(rt, es_module_name);
                position += 1;
                made.es_module_marker = position;
            }
            // An exported name that is an array index, as in `export { a as "0" }`, is kept
            // as the index key, so a lookup by ns[0] or ns["0"], which give that key, finds it.
            value_array.values_of(names)[position] = object.key_from_bytes(rt, name);
            position += 1;
        }
        if (adds_es_module and made.es_module_marker == 0) {
            value_array.values_of(names)[position] = intern.intern_wtf8(rt, es_module_name);
            position += 1;
            made.es_module_marker = position;
        }
        made.name_count = count;
    }
    const tag = string.string_from_latin1(rt, "Module");
    object.add_property(rt, namespace, runtime_state.well_known_symbol(rt, .to_string_tag), tag, undefined_value, 0);
    made.object.header.flags &= ~object_layout.object_flag.extensible;
    return namespace;
}

//
// Returns the position of an exported name among the namespace's names, or null. The names are
// property keys, an array index as its index key, so a symbol key never matches.
//
pub fn export_position(namespace: Value, key: Value) ?u64 {
    const layout = object_layout.layout_of(ModuleNamespaceObject, namespace);
    if (value_module.is_symbol(key) or layout.names == 0) {
        return null;
    }
    for (value_array.values_of(layout.names)[0..layout.name_count], 0..) |name, position| {
        if (name == key) {
            return position;
        }
    }
    return null;
}

//
// Reads the binding of the export at a position: the slot of the exporting module's
// environment, or another module's namespace. Throws a ReferenceError for a binding still in
// its temporal dead zone.
//
pub fn binding_value(rt: *Runtime, namespace: Value, position: u64) Thrown!Value {
    const layout = object_layout.layout_of(ModuleNamespaceObject, namespace);
    var export_index = position;
    if (layout.es_module_marker != 0) {
        if (position + 1 == layout.es_module_marker) {
            return value_module.true_value;
        }
        if (position + 1 > layout.es_module_marker) {
            export_index -= 1;
        }
    }
    const record = &program_info.exports_of(module_records.info_of(rt, layout.module_index))[export_index];
    if (record.kind == program_info.export_kind_namespace) {
        return module_records.namespace_of(rt, record.module_index);
    }
    var value = value_module.empty_value;
    if (record.kind == program_info.export_kind_global) {
        value = program_info.globals_of(rt.program.?)[record.slot];
    } else if (cell_of(rt, record.module_index).* != 0) {
        const cell = cell_of(rt, record.module_index);
        const environment: [*]const u64 = @ptrFromInt(cell.*);
        value = environment[2 + record.slot];
    }
    if (value == value_module.empty_value) {
        return errors.throw_reference_error_name(rt, "Cannot access '", program_info.export_name_of(record), "' before initialization");
    }
    return value;
}

//
// Returns the global cell that holds a module's environment pointer.
//
fn cell_of(rt: *Runtime, module_index: u64) *const u64 {
    return @ptrFromInt(module_records.info_of(rt, module_index).environment_cell_address);
}

//
// [[GetOwnProperty]]: an export is a writable, enumerable, non-configurable data property.
//
pub fn get_own_property(rt: *Runtime, namespace: Value, key: Value, descriptor: *PropertyDescriptor) Thrown!bool {
    if (value_module.is_symbol(key)) {
        return object.ordinary_get_own_property(rt, namespace, key, descriptor);
    }
    const position = export_position(namespace, key) orelse return false;
    descriptor.* = object.data_descriptor(try binding_value(rt, namespace, position), property_table.attribute.writable | property_table.attribute.enumerable);
    return true;
}

//
// [[DefineOwnProperty]]: succeeds only for a descriptor that changes nothing about an export.
//
pub fn define_own_property(rt: *Runtime, namespace: Value, key: Value, descriptor: *const PropertyDescriptor) Thrown!bool {
    if (value_module.is_symbol(key)) {
        return object.ordinary_define_own_property(rt, namespace, key, descriptor);
    }
    var current: PropertyDescriptor = .{};
    if (!try get_own_property(rt, namespace, key, &current)) {
        return false;
    }
    const fields = descriptor.fields;
    if (fields & descriptor_field.has_configurable != 0 and fields & descriptor_field.configurable != 0) {
        return false;
    }
    if (fields & descriptor_field.has_enumerable != 0 and fields & descriptor_field.enumerable == 0) {
        return false;
    }
    if (object.is_accessor_descriptor(descriptor)) {
        return false;
    }
    if (fields & descriptor_field.has_writable != 0 and fields & descriptor_field.writable == 0) {
        return false;
    }
    if (fields & descriptor_field.has_value != 0) {
        return conversions.same_value(rt, descriptor.value, current.value);
    }
    return true;
}

//
// [[Get]]: the binding of an export, undefined for another string, ordinary for a symbol.
//
pub fn get(rt: *Runtime, namespace: Value, key: Value) Thrown!Value {
    if (value_module.is_symbol(key)) {
        var descriptor: PropertyDescriptor = .{};
        if (!object.ordinary_get_own_property(rt, namespace, key, &descriptor)) {
            return undefined_value;
        }
        return descriptor.value;
    }
    const position = export_position(namespace, key) orelse return undefined_value;
    return binding_value(rt, namespace, position);
}

//
// [[Delete]]: false for an export, ordinary for a symbol, true for any other key.
//
pub fn delete(rt: *Runtime, namespace: Value, key: Value) Thrown!bool {
    if (value_module.is_symbol(key)) {
        return object.ordinary_delete(rt, namespace, key);
    }
    return export_position(namespace, key) == null;
}

//
// [[OwnPropertyKeys]]: the exported names, then the symbol keys.
//
pub fn own_property_keys(rt: *Runtime, namespace: Value) Thrown!object.KeyList {
    const layout = object_layout.layout_of(ModuleNamespaceObject, namespace);
    var list: object.KeyList = .{ .cell = 0, .count = 0 };
    if (layout.names != 0) {
        for (value_array.values_of(layout.names)[0..layout.name_count]) |name| {
            object.append_key(rt, &list, name);
        }
    }
    object.append_table_keys(rt, namespace, &list, true);
    return list;
}

test {
    _ = @import("module-namespace.test.zig");
}

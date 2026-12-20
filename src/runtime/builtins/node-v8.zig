//
// Implements node:v8 in Zig, following lib/v8.js from Node v26.15.0, with what node's
// internalBinding('v8') does in src/node_v8.cc done natively against jsn's own heap:
// cachedDataVersionTag, getHeapStatistics, getHeapSpaceStatistics, getHeapCodeStatistics,
// getCppHeapStatistics, setFlagsFromString, queryObjects (lib/internal/heap_utils.js, with
// node's internal_only_v8 binding walking jsn's heap) and isStringOneByteRepresentation, in
// the order lib/v8.js's module.exports lists them. The names of lib/v8.js that jsn does not give yet,
// such as getHeapSnapshot, Serializer and startCpuProfile, are left out of the exports, so
// a program reading one gets undefined rather than a function that only pretends.
//
// There is no V8 in a jsn executable. Each figure comes from jsn's garbage-collected heap
// (heap.zig) and the runtime's own allocator (system-memory.zig) where it has a meaning
// there, and is 0 where jsn has nothing it measures, such as code in the heap or global
// handles. docs/v8.md lists the source of every figure and every departure from node.
// node-modules.zig evaluates the module by calling evaluate_v8 here.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const gc = @import("../gc.zig");
const heap_module = @import("../heap.zig");
const object_layout = @import("../object-layout.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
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
const undefined_value = value_module.undefined_value;

//
// The names of node:v8's exports other than default, in lib/v8.js's module.exports order,
// leaving out the names jsn does not give yet. src/lib/node-modules.zig lists the same names.
//
pub const export_names = [_][]const u8{
    "cachedDataVersionTag",
    "getHeapStatistics",
    "getHeapSpaceStatistics",
    "getHeapCodeStatistics",
    "getCppHeapStatistics",
    "setFlagsFromString",
    "queryObjects",
    "isStringOneByteRepresentation",
};

//
// The heap spaces V8 v14.6, which node v26.15.0 runs on, reports, in its order: the names
// of internalBinding('v8').kHeapSpaces, which getHeapSpaceStatistics gives one entry for
// each. jsn's heap has two kinds of memory, blocks of small cells and large cells mapped one
// at a time, which it reports as old_space and large_object_space; every other space is
// empty in jsn, so its figures are 0.
//
pub const heap_space_names = [_][]const u8{
    "read_only_space",
    "new_space",
    "old_space",
    "code_space",
    "shared_space",
    "trusted_space",
    "shared_trusted_space",
    "new_large_object_space",
    "large_object_space",
    "code_large_object_space",
    "shared_large_object_space",
    "shared_trusted_large_object_space",
    "trusted_large_object_space",
};

//
// The index in heap_space_names of the space jsn's small cells are reported as.
//
pub const old_space_index: usize = 2;

//
// The index in heap_space_names of the space jsn's large cells are reported as.
//
pub const large_object_space_index: usize = 8;

comptime {
    assert(std.mem.eql(u8, heap_space_names[old_space_index], "old_space"));
    assert(std.mem.eql(u8, heap_space_names[large_object_space_index], "large_object_space"));
}

//
// Fills node:v8's exports in lib/v8.js's module.exports order, with the same values in the
// default export object. The dependencies are node:internal/errors, whose validators and
// errors the functions check their arguments with, as lib/v8.js's did, and its inspect, and
// the process global, whose emitWarning queryObjects warns through.
//
pub fn evaluate_v8(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{ "validateString", "validateOneOf", "validateFunction", "validateObject", "ERR_INVALID_ARG_VALUE", "inspect" };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 1, "default"));
    node_shared.state_set(rt, state, "queryObjectsWarned", value_module.false_value);
    const functions = [_]struct { name: []const u8, value: Value }{
        .{ .name = "cachedDataVersionTag", .value = make_function(rt, cached_data_version_tag, "cachedDataVersionTag", 0, state) },
        .{ .name = "getHeapStatistics", .value = make_function(rt, get_heap_statistics, "getHeapStatistics", 0, state) },
        .{ .name = "getHeapSpaceStatistics", .value = make_function(rt, get_heap_space_statistics, "getHeapSpaceStatistics", 0, state) },
        .{ .name = "getHeapCodeStatistics", .value = make_function(rt, get_heap_code_statistics, "getHeapCodeStatistics", 0, state) },
        .{ .name = "getCppHeapStatistics", .value = make_function(rt, get_cpp_heap_statistics, "getCppHeapStatistics", 0, state) },
        .{ .name = "setFlagsFromString", .value = make_function(rt, set_flags_from_string, "setFlagsFromString", 1, state) },
        .{ .name = "queryObjects", .value = make_function(rt, query_objects, "queryObjects", 1, state) },
        .{ .name = "isStringOneByteRepresentation", .value = make_function(rt, is_string_one_byte_representation, "isStringOneByteRepresentation", 1, state) },
    };
    comptime assert(functions.len == export_names.len);
    const exports = object.create_plain_object(rt);
    for (functions, export_names) |entry, name| {
        assert(std.mem.eql(u8, entry.name, name));
        node_shared.define_data(rt, exports, entry.name, entry.value, attribute.default_data);
        try node_modules.set_export(rt, index, entry.name, entry.value);
    }
    try node_modules.set_export(rt, index, "default", exports);
    assert(value_module.is_object(exports));
}

//
// Makes one of the module's functions, as a function declaration made it: constructible,
// with a prototype object, holding the module's state in its first slot.
//
pub fn make_function(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    state: Value,
) Value {
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    assert(object.is_callable(made));
    return made;
}

//
// The text cachedDataVersionTag hashes: the runtime's version, the version of node it
// follows, and the processor it was compiled for, which together decide whether data one
// executable made could be read by another, as V8's tag hashes its own version, flags and
// processor features.
//
pub const version_tag_text = "jsn runtime for node v26.15.0 on " ++ @tagName(builtin.cpu.arch);

//
// Returns the cached data version tag: the 32-bit FNV-1a hash of version_tag_text. V8 hashes
// its version, its flags and the processor's features with its own hash, so node's number
// differs; jsn has no V8 flags that could change it, so the tag is the same for every run of
// executables built from the same runtime for the same processor.
//
pub fn version_tag() u32 {
    var hash: u32 = 0x811c9dc5;
    for (version_tag_text) |byte| {
        hash ^= byte;
        hash *%= 0x01000193;
    }
    return hash;
}

//
// cachedDataVersionTag(): the version tag as a number, as V8's
// ScriptCompiler::CachedDataVersionTag gives an unsigned 32-bit integer.
//
pub fn cached_data_version_tag(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(@floatFromInt(version_tag()));
}

//
// The figures getHeapStatistics gives, in the order of node's HEAP_STATISTICS_PROPERTIES,
// which is the order of the keys lib/v8.js's getHeapStatistics returns.
//
pub const HeapStatistics = struct {
    total_heap_size: u64,
    total_heap_size_executable: u64,
    total_physical_size: u64,
    total_available_size: u64,
    used_heap_size: u64,
    heap_size_limit: u64,
    malloced_memory: u64,
    peak_malloced_memory: u64,
    does_zap_garbage: u64,
    number_of_native_contexts: u64,
    number_of_detached_contexts: u64,
    total_global_handles_size: u64,
    used_global_handles_size: u64,
    external_memory: u64,
    total_allocated_bytes: u64,
};

//
// Collects the heap statistics from jsn's heap and allocator, as node's
// UpdateHeapStatisticsBuffer collects V8's HeapStatistics:
//
// - total_heap_size and total_physical_size: the bytes of every chunk of small cells and
//   every large cell's mapping; jsn does not ask the system which pages are resident, so the
//   physical size is the committed size.
// - total_heap_size_executable: 0, since jsn never makes heap memory executable.
// - used_heap_size: the bytes of the cells that are not free.
// - heap_size_limit: the system's total memory, since jsn's heap has no limit of its own and
//   grows until the system refuses it memory; total_available_size is the limit less the
//   used size.
// - malloced_memory and peak_malloced_memory: the live and peak bytes of the runtime's own
//   allocator, which holds its tables and queues outside the heap, as V8's malloced memory is
//   what it holds outside its heap.
// - does_zap_garbage: 0, since a sweep does not overwrite freed cells with a pattern.
// - number_of_native_contexts: 1, the one realm a program runs in; there are no detached
//   contexts.
// - total_global_handles_size and used_global_handles_size: 0, since jsn has no global
//   handles: what it holds on to outside the heap it marks from its own tables.
// - external_memory: 0, since every ArrayBuffer's bytes are a cell of the heap itself.
// - total_allocated_bytes: the bytes of every cell allocated since the program started.
//
pub fn heap_statistics(rt: *Runtime) HeapStatistics {
    const figures = heap_module.heap_figures(&rt.heap);
    const total = figures.small_committed + figures.large_committed;
    const used = figures.small_used + figures.large_committed;
    const limit = @max(platform_module.total_memory(&rt.platform), total);
    assert(used <= total);
    return .{
        .total_heap_size = total,
        .total_heap_size_executable = 0,
        .total_physical_size = total,
        .total_available_size = limit - used,
        .used_heap_size = used,
        .heap_size_limit = limit,
        .malloced_memory = rt.system_memory.live_bytes,
        .peak_malloced_memory = rt.system_memory.peak_bytes,
        .does_zap_garbage = 0,
        .number_of_native_contexts = 1,
        .number_of_detached_contexts = 0,
        .total_global_handles_size = 0,
        .used_global_handles_size = 0,
        .external_memory = 0,
        .total_allocated_bytes = rt.heap.total_allocated_bytes,
    };
}

//
// Defines each field of `figures`, a struct of u64 fields, on `target` as a number, in the
// fields' order, as an object literal defines its properties.
//
pub fn define_figures(rt: *Runtime, target: Value, figures: anytype) void {
    inline for (@typeInfo(@TypeOf(figures)).@"struct".fields) |field| {
        const number = value_module.from_number(@floatFromInt(@field(figures, field.name)));
        node_shared.define_data(rt, target, field.name, number, attribute.default_data);
    }
}

//
// getHeapStatistics(): a plain object with the fifteen figures heap_statistics collects, in
// node's key order.
//
pub fn get_heap_statistics(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const result = object.create_plain_object(rt);
    define_figures(rt, result, heap_statistics(rt));
    return result;
}

//
// The figures of one heap space, in the order of node's HEAP_SPACE_STATISTICS_PROPERTIES.
//
pub const SpaceStatistics = struct {
    space_size: u64,
    space_used_size: u64,
    space_available_size: u64,
    physical_space_size: u64,
};

//
// Collects the figures of heap space `space_index` of heap_space_names, as V8's
// GetHeapSpaceStatistics does: old_space is jsn's chunks of small cells, whose available
// size is the bytes of its free cells and unused blocks, large_object_space is its large
// cells, which are used whole, and every other space is empty.
//
pub fn space_statistics(rt: *Runtime, space_index: usize) SpaceStatistics {
    assert(space_index < heap_space_names.len);
    const figures = heap_module.heap_figures(&rt.heap);
    if (space_index == old_space_index) {
        return .{
            .space_size = figures.small_committed,
            .space_used_size = figures.small_used,
            .space_available_size = figures.small_committed - figures.small_used,
            .physical_space_size = figures.small_committed,
        };
    }
    if (space_index == large_object_space_index) {
        return .{
            .space_size = figures.large_committed,
            .space_used_size = figures.large_committed,
            .space_available_size = 0,
            .physical_space_size = figures.large_committed,
        };
    }
    return .{
        .space_size = 0,
        .space_used_size = 0,
        .space_available_size = 0,
        .physical_space_size = 0,
    };
}

//
// getHeapSpaceStatistics(): an array with one plain object for each space of
// heap_space_names, holding its space_name and the four figures space_statistics collects,
// in node's key order, as lib/v8.js filled the array.
//
pub fn get_heap_space_statistics(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const result = array.create_array(rt, heap_space_names.len);
    for (heap_space_names, 0..) |name, index| {
        const entry = object.create_plain_object(rt);
        node_shared.define_data(rt, entry, "space_name", node_shared.text_value(rt, name), attribute.default_data);
        define_figures(rt, entry, space_statistics(rt, index));
        try node_shared.array_set(rt, result, index, entry);
    }
    return result;
}

//
// The figures getHeapCodeStatistics gives, in the order of node's
// HEAP_CODE_STATISTICS_PROPERTIES. Every one is 0 in jsn: its machine code is part of the
// executable, not of the heap, it has no bytecode, it keeps no source text, and it has no
// CPU profiler.
//
pub const CodeStatistics = struct {
    code_and_metadata_size: u64 = 0,
    bytecode_and_metadata_size: u64 = 0,
    external_script_source_size: u64 = 0,
    cpu_profiler_metadata_size: u64 = 0,
};

//
// getHeapCodeStatistics(): a plain object with the four code figures, in node's key order.
//
pub fn get_heap_code_statistics(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    const result = object.create_plain_object(rt);
    define_figures(rt, result, CodeStatistics{});
    return result;
}

//
// getCppHeapStatistics(type = 'detailed'): checks type with validateOneOf against 'brief' and
// 'detailed', as lib/v8.js did, then gives the statistics of the C++ heap, a null-prototype
// object with committed_size_bytes, resident_size_bytes, used_size_bytes, space_statistics
// and type_names, as node's ConvertHeapStatsToJSObject makes it, and sets detail_level to
// the type. node keeps the objects of its C++ code in V8's separate cppgc heap; jsn keeps
// every object of its runtime in its one garbage-collected heap, which getHeapStatistics
// reports, so its C++ heap is empty and has no spaces at either level of detail.
//
pub fn get_cpp_heap_statistics(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    var kind = argument(call, 0);
    if (kind == undefined_value) {
        kind = node_shared.text_value(rt, "detailed");
    }
    const validate_one_of = try node_shared.state_get(rt, state, "validateOneOf");
    const choices = array.create_array_from(rt, &.{
        node_shared.text_value(rt, "brief"),
        node_shared.text_value(rt, "detailed"),
    });
    _ = try function.call(rt, validate_one_of, undefined_value, &.{ kind, node_shared.text_value(rt, "type"), choices });
    const result = object.create_object(rt, value_module.null_value);
    const sizes = [_][]const u8{ "committed_size_bytes", "resident_size_bytes", "used_size_bytes" };
    for (sizes) |name| {
        node_shared.define_data(rt, result, name, value_module.from_number(0), attribute.default_data);
    }
    node_shared.define_data(rt, result, "space_statistics", node_shared.make_array(rt), attribute.default_data);
    node_shared.define_data(rt, result, "type_names", node_shared.make_array(rt), attribute.default_data);
    try node_shared.set_property(rt, result, "detail_level", kind);
    return result;
}

//
// setFlagsFromString(flags): checks flags with validateString, as lib/v8.js did. node then
// hands the flags to V8; a jsn executable has no V8 and no engine flags to set, so the
// flags change nothing, which docs/v8.md notes as a departure.
//
pub fn set_flags_from_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const validate_string = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(rt, validate_string, undefined_value, &.{ argument(call, 0), node_shared.text_value(rt, "flags") });
    return undefined_value;
}

//
// isStringOneByteRepresentation(content): checks content with validateString, as lib/v8.js
// did, then gives whether jsn stores the string one byte for each code unit, as V8's
// String::IsOneByte does: a flat string whose cell holds Latin-1 units, or a rope none of
// whose pieces is two bytes for each unit. jsn, like V8, stores a string of units below 256
// one byte each, so the answers agree for the strings a program makes.
//
pub fn is_string_one_byte_representation(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const content = argument(call, 0);
    const validate_string = try node_shared.state_get(rt, state, "validateString");
    _ = try function.call(rt, validate_string, undefined_value, &.{ content, node_shared.text_value(rt, "content") });
    assert(value_module.is_string(content));
    return value_module.from_boolean(!string.is_wide_tree(rt, content));
}

//
// queryObjects(ctor, options) from node's lib/internal/heap_utils.js: checks ctor with
// validateFunction and options, when given, with validateObject, reads options.format,
// which must be 'count', the default, or 'summary' (ERR_INVALID_ARG_VALUE otherwise), emits
// node's ExperimentalWarning once, then finds every object whose prototype chain holds
// ctor.prototype and gives how many there are, or for 'summary' an array of each one
// inspected with depth 0.
//
pub fn query_objects(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const constructor = argument(call, 0);
    const validate_function = try node_shared.state_get(rt, state, "validateFunction");
    _ = try function.call(rt, validate_function, undefined_value, &.{ constructor, node_shared.text_value(rt, "constructor") });
    // options = kEmptyObject when it is not given; any value given is checked.
    var format = node_shared.text_value(rt, "count");
    if (call.arguments.len >= 2 and argument(call, 1) != undefined_value) {
        const options = argument(call, 1);
        const validate_object = try node_shared.state_get(rt, state, "validateObject");
        _ = try function.call(rt, validate_object, undefined_value, &.{ options, node_shared.text_value(rt, "options") });
        const given = try node_shared.property(rt, options, "format");
        if (@import("../conversions.zig").to_boolean(given)) {
            format = given;
        }
    }
    const is_count = value_module.is_string(format) and string.equals_latin1(rt, format, "count");
    const is_summary = value_module.is_string(format) and string.equals_latin1(rt, format, "summary");
    if (!is_count and !is_summary) {
        const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        return node_shared.throw_node_error(rt, invalid, &.{ node_shared.text_value(rt, "options.format"), format });
    }
    // emitExperimentalWarning('v8.queryObjects()')
    if (try node_shared.state_get(rt, state, "queryObjectsWarned") != value_module.true_value) {
        node_shared.state_set(rt, state, "queryObjectsWarned", value_module.true_value);
        const process = try node_shared.state_get(rt, state, "process");
        _ = try node_shared.call_method(rt, process, "emitWarning", &.{
            node_shared.text_value(rt, "v8.queryObjects() is an experimental feature and might change at any time"),
            node_shared.text_value(rt, "ExperimentalWarning"),
        });
    }
    // Matching the console API behavior - just access the .prototype.
    const prototype = try node_shared.property(rt, constructor, "prototype");
    const found = find_objects_with_prototype(rt, prototype);
    if (is_count) {
        return value_module.from_number(@floatFromInt(try node_shared.array_length(rt, found)));
    }
    const count = try node_shared.array_length(rt, found);
    const inspect = try node_shared.state_get(rt, state, "inspect");
    const result = array.create_array(rt, count);
    var position: u64 = 0;
    while (position < count) : (position += 1) {
        const item = try node_shared.array_at(rt, found, position);
        const options = object.create_plain_object(rt);
        node_shared.define_data(rt, options, "depth", value_module.from_number(0), attribute.default_data);
        const shown = try function.call(rt, inspect, undefined_value, &.{ item, options });
        try node_shared.array_set(rt, result, position, shown);
    }
    return result;
}

//
// node's internal_only_v8 QueryObjects for `prototype`: an array of every object in the heap
// whose prototype chain, not counting the object itself, holds `prototype`, or an empty
// array when `prototype` is not an object. As V8's QueryObjects does, it collects garbage
// first, so only live objects are found, and then walks the heap, here with
// heap.append_cells_of_kind. The chain is walked through each object's own prototype word,
// as V8's GetPrototypeV2 walks it without calling a proxy's trap: a proxy's prototype reads
// as null. Every object is in the one realm a program has, so node's check that an object
// was made in the current context always passes. jsn's collector scans the stack
// conservatively, so an object a stale stack word still points at can be found where V8
// would have collected it.
//
pub fn find_objects_with_prototype(rt: *Runtime, prototype: Value) Value {
    if (!value_module.is_object(prototype)) {
        return node_shared.make_array(rt);
    }
    gc.collect_garbage(rt);
    const gpa = runtime_state.system_allocator(rt);
    var cells: std.ArrayList(u64) = .empty;
    defer cells.deinit(gpa);
    heap_module.append_cells_of_kind(rt, .object, &cells);
    var matches: std.ArrayList(Value) = .empty;
    defer matches.deinit(gpa);
    for (cells.items) |cell| {
        const candidate = object_layout.value_of_object(@ptrFromInt(cell));
        if (prototype_chain_has(candidate, prototype)) {
            matches.append(gpa, candidate) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
    }
    return array.create_array_from(rt, matches.items);
}

//
// Returns whether the prototype chain of `candidate`, from its prototype on, holds `search`,
// reading each object's prototype word and taking a proxy's as null.
//
pub fn prototype_chain_has(candidate: Value, search: Value) bool {
    var current = candidate;
    while (true) {
        if (object_layout.class_of(current) == .proxy) {
            return false;
        }
        const next = object_layout.object_of(current).prototype;
        if (!value_module.is_object(next)) {
            return false;
        }
        if (next == search) {
            return true;
        }
        current = next;
    }
}

test {
    _ = @import("node-v8.test.zig");
}

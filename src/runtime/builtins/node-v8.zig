//
// Implements node:v8 in Zig, following lib/v8.js from Node v26.15.0, with what node's
// internalBinding('v8') does in src/node_v8.cc done natively against jsn's own heap:
// cachedDataVersionTag, getHeapStatistics, getHeapSpaceStatistics, getHeapCodeStatistics,
// getCppHeapStatistics, setFlagsFromString, the Serializer and Deserializer of
// internalBinding('serdes') (node-v8-serdes.zig) with lib/v8.js's DefaultSerializer,
// DefaultDeserializer, serialize and deserialize, promiseHooks (lib/internal/promise_hooks.js,
// over hooks the runtime's promises call), queryObjects (lib/internal/heap_utils.js, with
// node's internal_only_v8 binding walking jsn's heap), GCProfiler (over a binding profiler
// the collector reports to), isStringOneByteRepresentation, startupSnapshot
// (lib/internal/v8/startup_snapshot.js), getHeapSnapshot and writeHeapSnapshot (a V8
// .heapsnapshot of jsn's heap), takeCoverage, stopCoverage, the near-heap-limit setters, and
// startCpuProfile and startHeapProfile, in the order lib/v8.js's module.exports lists them.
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
const collection_table = @import("../collection-table.zig");
const date_module = @import("date.zig");
const node_crypto = @import("node-crypto.zig");
const node_fs = @import("node-fs.zig");
const node_globals_process = @import("node-globals-process.zig");
const program_info = @import("../program-info.zig");
const property_table = @import("../property-table.zig");
const symbol_module = @import("../symbol.zig");
const typed_array_object = @import("../typed-array-object.zig");
const node_util_types = @import("node-util-types.zig");
const node_v8_serdes = @import("node-v8-serdes.zig");
const promise = @import("../promise.zig");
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
// The names of node:v8's exports other than default, in lib/v8.js's module.exports order,
// leaving out the names jsn does not give yet. src/lib/node-modules.zig lists the same names.
//
pub const export_names = [_][]const u8{
    "cachedDataVersionTag",
    "getHeapSnapshot",
    "getHeapStatistics",
    "getHeapSpaceStatistics",
    "getHeapCodeStatistics",
    "getCppHeapStatistics",
    "setFlagsFromString",
    "Serializer",
    "Deserializer",
    "DefaultSerializer",
    "DefaultDeserializer",
    "deserialize",
    "takeCoverage",
    "stopCoverage",
    "serialize",
    "writeHeapSnapshot",
    "promiseHooks",
    "queryObjects",
    "startupSnapshot",
    "setHeapSnapshotNearHeapLimit",
    "setHeapProfileNearHeapLimit",
    "GCProfiler",
    "isStringOneByteRepresentation",
    "startCpuProfile",
    "startHeapProfile",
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
    const error_names = [_][]const u8{
        "validateString",        "validateOneOf",       "validateFunction", "validateObject",
        "ERR_INVALID_ARG_VALUE", "ERR_INVALID_ARG_TYPE", "ERR_INVALID_STATE", "inspect",
        "ERR_OUT_OF_RANGE",      "ERR_NOT_BUILDING_SNAPSHOT", "validateNumber", "validateInteger",
        "validateBoolean",
    };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    node_shared.state_set(rt, state, "process", try node_modules.dependency_export(rt, index, 1, "default"));
    node_shared.state_set(rt, state, "Buffer", try node_modules.dependency_export(rt, index, 2, "Buffer"));
    node_shared.state_set(rt, state, "FastBuffer", try node_modules.dependency_export(rt, index, 3, "FastBuffer"));
    node_shared.state_set(rt, state, "queryObjectsWarned", value_module.false_value);
    node_shared.state_set(rt, state, "Readable", try node_modules.dependency_export(rt, index, 4, "Readable"));
    const flags = [_][]const u8{ "heapSnapshotNearHeapLimitCallbackAdded", "heapProfileNearHeapLimitAdded", "heapProfileRunning" };
    for (flags) |name| {
        node_shared.state_set(rt, state, name, value_module.false_value);
    }
    node_shared.state_set(rt, state, "diagnosticSequence", as_number(0));
    node_shared.state_set(rt, state, "nextCpuProfileId", as_number(1));
    node_shared.state_set(rt, state, "cpuProfilesRunning", as_number(0));
    node_shared.state_set(rt, state, "cpuProfileStarts", node_shared.make_state(rt));
    node_shared.state_set(rt, state, "profileHandles", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "SyncCPUProfileHandle", make_profile_handle(rt, state, "SyncCPUProfileHandle", profile_handle_body, stop_cpu_profile));
    node_shared.state_set(rt, state, "SyncHeapProfileHandle", make_profile_handle(rt, state, "SyncHeapProfileHandle", profile_handle_body, stop_heap_profile));
    node_shared.state_set(rt, state, "HeapSnapshotStream", try make_heap_snapshot_stream(rt, state, try node_shared.state_get(rt, state, "Readable")));
    for (array_buffer_view_types) |name| {
        node_shared.state_set(rt, state, name, try node_shared.read_global(rt, name));
    }
    const serializer = try node_v8_serdes.make_serializer_class(rt, state);
    const deserializer = try node_v8_serdes.make_deserializer_class(rt, state);
    // Serializer.prototype._getDataCloneError = Error;
    try node_shared.set_property(rt, try node_shared.property(rt, serializer, "prototype"), "_getDataCloneError", runtime_state.intrinsic(rt, .error_constructor));
    // Deserializer.prototype.readRawBytes = function readRawBytes(length) { ... };
    try node_shared.set_property(rt, try node_shared.property(rt, deserializer, "prototype"), "readRawBytes", node_shared.make_plain_function(rt, deserializer_read_raw_bytes, "readRawBytes", 1, state));
    node_shared.state_set(rt, state, "Serializer", serializer);
    node_shared.state_set(rt, state, "Deserializer", deserializer);
    const default_serializer = make_default_serializer(rt, state, serializer);
    const default_deserializer = make_default_deserializer(rt, state, deserializer);
    node_shared.state_set(rt, state, "DefaultSerializer", default_serializer);
    node_shared.state_set(rt, state, "DefaultDeserializer", default_deserializer);
    const promise_hooks = try make_promise_hooks(rt, state);
    const gc_profiler = try make_gc_profiler(rt, state);
    const functions = [_]struct { name: []const u8, value: Value }{
        .{ .name = "cachedDataVersionTag", .value = make_function(rt, cached_data_version_tag, "cachedDataVersionTag", 0, state) },
        .{ .name = "getHeapSnapshot", .value = make_function(rt, get_heap_snapshot, "getHeapSnapshot", 1, state) },
        .{ .name = "getHeapStatistics", .value = make_function(rt, get_heap_statistics, "getHeapStatistics", 0, state) },
        .{ .name = "getHeapSpaceStatistics", .value = make_function(rt, get_heap_space_statistics, "getHeapSpaceStatistics", 0, state) },
        .{ .name = "getHeapCodeStatistics", .value = make_function(rt, get_heap_code_statistics, "getHeapCodeStatistics", 0, state) },
        .{ .name = "getCppHeapStatistics", .value = make_function(rt, get_cpp_heap_statistics, "getCppHeapStatistics", 0, state) },
        .{ .name = "setFlagsFromString", .value = make_function(rt, set_flags_from_string, "setFlagsFromString", 1, state) },
        .{ .name = "Serializer", .value = serializer },
        .{ .name = "Deserializer", .value = deserializer },
        .{ .name = "DefaultSerializer", .value = default_serializer },
        .{ .name = "DefaultDeserializer", .value = default_deserializer },
        .{ .name = "deserialize", .value = make_function(rt, deserialize, "deserialize", 1, state) },
        .{ .name = "takeCoverage", .value = make_function(rt, coverage_noop, "takeCoverage", 0, state) },
        .{ .name = "stopCoverage", .value = make_function(rt, coverage_noop, "stopCoverage", 0, state) },
        .{ .name = "serialize", .value = make_function(rt, serialize, "serialize", 1, state) },
        .{ .name = "writeHeapSnapshot", .value = make_function(rt, write_heap_snapshot, "writeHeapSnapshot", 2, state) },
        .{ .name = "promiseHooks", .value = promise_hooks },
        .{ .name = "queryObjects", .value = make_function(rt, query_objects, "queryObjects", 1, state) },
        .{ .name = "startupSnapshot", .value = make_startup_snapshot(rt, state) },
        .{ .name = "setHeapSnapshotNearHeapLimit", .value = make_function(rt, set_heap_snapshot_near_heap_limit, "setHeapSnapshotNearHeapLimit", 1, state) },
        .{ .name = "setHeapProfileNearHeapLimit", .value = make_function(rt, set_heap_profile_near_heap_limit, "setHeapProfileNearHeapLimit", 1, state) },
        .{ .name = "GCProfiler", .value = gc_profiler },
        .{ .name = "isStringOneByteRepresentation", .value = make_function(rt, is_string_one_byte_representation, "isStringOneByteRepresentation", 1, state) },
        .{ .name = "startCpuProfile", .value = make_function(rt, start_cpu_profile, "startCpuProfile", 1, state) },
        .{ .name = "startHeapProfile", .value = make_function(rt, start_heap_profile, "startHeapProfile", 1, state) },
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

//
// The constructors lib/v8.js's arrayBufferViewIndexToType gives for each host object type
// index, by global name; index 10, FastBuffer, comes from node:internal/buffer.
//
pub const array_buffer_view_types = [_][]const u8{
    "Int8Array",     "Uint8Array",     "Uint8ClampedArray", "Int16Array",
    "Uint16Array",   "Int32Array",     "Uint32Array",       "Float32Array",
    "Float64Array",  "DataView",       "BigInt64Array",     "BigUint64Array",
    "Float16Array",  "ArrayBuffer",
};

//
// The [object Name] tags arrayBufferViewTypeToIndex knows, with their indexes.
//
pub const array_buffer_view_tags = [_]struct { tag: []const u8, index: i32 }{
    .{ .tag = "[object Int8Array]", .index = 0 },
    .{ .tag = "[object Uint8Array]", .index = 1 },
    .{ .tag = "[object Uint8ClampedArray]", .index = 2 },
    .{ .tag = "[object Int16Array]", .index = 3 },
    .{ .tag = "[object Uint16Array]", .index = 4 },
    .{ .tag = "[object Int32Array]", .index = 5 },
    .{ .tag = "[object Uint32Array]", .index = 6 },
    .{ .tag = "[object Float32Array]", .index = 7 },
    .{ .tag = "[object Float64Array]", .index = 8 },
    .{ .tag = "[object DataView]", .index = 9 },
    .{ .tag = "[object BigInt64Array]", .index = 11 },
    .{ .tag = "[object BigUint64Array]", .index = 12 },
    .{ .tag = "[object Float16Array]", .index = 13 },
};

//
// lib/v8.js's kX509CertificateHostObject.
//
pub const x509_certificate_host_object: f64 = 14;

//
// Returns a number value.
//
pub fn as_number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Deserializer.prototype.readRawBytes(length): moves past `length` bytes with
// this._readRawBytes and gives a Buffer over them, sharing the memory of this.buffer, which
// can be a Buffer or a plain Uint8Array, as lib/v8.js does.
//
pub fn deserializer_read_raw_bytes(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const length = argument(call, 0);
    const offset = try node_shared.call_method(rt, call.this, "_readRawBytes", &.{length});
    const source = try node_shared.property(rt, call.this, "buffer");
    const buffer = try node_shared.property(rt, source, "buffer");
    const byte_offset = try node_shared.property(rt, source, "byteOffset");
    const start = try @import("../operators.zig").add(rt, byte_offset, offset);
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    const result = try function.construct(rt, fast_buffer, &.{ buffer, start, length }, fast_buffer);
    return node_shared.finish_construct(made, result);
}

//
// Makes the DefaultSerializer class: `class DefaultSerializer extends Serializer`, whose
// constructor calls super() and then this._setTreatArrayBufferViewsAsHostObjects(true),
// with _writeHostObject on its prototype.
//
pub fn make_default_serializer(rt: *Runtime, state: Value, serializer: Value) Value {
    const parent_prototype = node_shared.property(rt, serializer, "prototype") catch unreachable;
    const prototype = object.create_object(rt, parent_prototype);
    const made = node_shared.create_class(rt, default_serializer_body, "DefaultSerializer", 0, prototype, serializer, state);
    _ = node_shared.define_method_on(rt, prototype, "_writeHostObject", write_host_object, 1, state, false);
    return made;
}

//
// The DefaultSerializer constructor: super(), then views written as host objects.
//
pub fn default_serializer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "DefaultSerializer");
    const state = node_shared.state_of(call);
    const parent = try node_shared.state_get(rt, state, "Serializer");
    const this = try function.construct(rt, parent, &.{}, call.new_target);
    _ = try node_shared.call_method(rt, this, "_setTreatArrayBufferViewsAsHostObjects", &.{value_module.true_value});
    return this;
}

//
// arrayBufferViewTypeToIndex(abView): the host object type index of a view's
// Object.prototype.toString tag, or -1.
//
pub fn array_buffer_view_type_to_index(rt: *Runtime, view: Value) Thrown!i32 {
    const to_string = runtime_state.intrinsic(rt, .object_prototype_to_string);
    const tag = try function.call(rt, to_string, view, &.{});
    for (array_buffer_view_tags) |entry| {
        if (value_module.is_string(tag) and string.equals_latin1(rt, tag, entry.tag)) {
            return entry.index;
        }
    }
    return -1;
}

//
// DefaultSerializer.prototype._writeHostObject(abView): writes a Buffer as type index 10
// and any other view as its arrayBufferViewTypeToIndex, then its byte length and bytes,
// through this.writeUint32 and this.writeRawBytes; any other object throws
// `new this._getDataCloneError('Unserializable host object: ...')`. lib/v8.js first writes
// an X509Certificate from its snapshot; jsn's node:crypto makes no X509Certificate
// objects, so that branch, which only such an object takes, is left out.
//
pub fn write_host_object(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const view = argument(call, 0);
    var type_index: i32 = 10;
    const buffer_constructor = try node_shared.state_get(rt, state, "Buffer");
    if (try node_shared.property(rt, view, "constructor") != buffer_constructor) {
        type_index = try array_buffer_view_type_to_index(rt, view);
        if (type_index == -1) {
            const inspect = try node_shared.state_get(rt, state, "inspect");
            const shown = try function.call(rt, inspect, undefined_value, &.{view});
            const message = try string.concat(rt, node_shared.text_value(rt, "Unserializable host object: "), shown);
            const make = try node_shared.property(rt, call.this, "_getDataCloneError");
            const made = try function.construct(rt, make, &.{message}, make);
            return runtime_state.throw_value(rt, made);
        }
    }
    _ = try node_shared.call_method(rt, call.this, "writeUint32", &.{as_number(@floatFromInt(type_index))});
    _ = try node_shared.call_method(rt, call.this, "writeUint32", &.{try node_shared.property(rt, view, "byteLength")});
    const uint8_array = try node_shared.state_get(rt, state, "Uint8Array");
    const bytes = try function.construct(rt, uint8_array, &.{
        try node_shared.property(rt, view, "buffer"),
        try node_shared.property(rt, view, "byteOffset"),
        try node_shared.property(rt, view, "byteLength"),
    }, uint8_array);
    _ = try node_shared.call_method(rt, call.this, "writeRawBytes", &.{bytes});
    return undefined_value;
}

//
// Makes the DefaultDeserializer class: `class DefaultDeserializer extends Deserializer`,
// with the default derived constructor and _readHostObject on its prototype.
//
pub fn make_default_deserializer(rt: *Runtime, state: Value, deserializer: Value) Value {
    const parent_prototype = node_shared.property(rt, deserializer, "prototype") catch unreachable;
    const prototype = object.create_object(rt, parent_prototype);
    const made = node_shared.create_class(rt, default_deserializer_body, "DefaultDeserializer", 0, prototype, deserializer, state);
    _ = node_shared.define_method_on(rt, prototype, "_readHostObject", read_host_object, 0, state, false);
    return made;
}

//
// The DefaultDeserializer constructor: super(...args).
//
pub fn default_deserializer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "DefaultDeserializer");
    const state = node_shared.state_of(call);
    const parent = try node_shared.state_get(rt, state, "Deserializer");
    return function.construct(rt, parent, call.arguments, call.new_target);
}

//
// arrayBufferViewIndexToType(index): the constructor of a host object type index, or
// undefined.
//
pub fn array_buffer_view_index_to_type(rt: *Runtime, state: Value, index: Value) Thrown!Value {
    if (!value_module.is_number(index)) {
        return undefined_value;
    }
    const position = value_module.to_number_unchecked(index);
    if (position == 10) {
        return node_shared.state_get(rt, state, "FastBuffer");
    }
    const names = [_]struct { index: f64, name: []const u8 }{
        .{ .index = 0, .name = "Int8Array" },       .{ .index = 1, .name = "Uint8Array" },
        .{ .index = 2, .name = "Uint8ClampedArray" }, .{ .index = 3, .name = "Int16Array" },
        .{ .index = 4, .name = "Uint16Array" },     .{ .index = 5, .name = "Int32Array" },
        .{ .index = 6, .name = "Uint32Array" },     .{ .index = 7, .name = "Float32Array" },
        .{ .index = 8, .name = "Float64Array" },    .{ .index = 9, .name = "DataView" },
        .{ .index = 11, .name = "BigInt64Array" },  .{ .index = 12, .name = "BigUint64Array" },
        .{ .index = 13, .name = "Float16Array" },
    };
    for (names) |entry| {
        if (entry.index == position) {
            return node_shared.state_get(rt, state, entry.name);
        }
    }
    return undefined_value;
}

//
// DefaultDeserializer.prototype._readHostObject(): reads the type index, the byte length
// and the bytes this._readRawBytes moves past, and gives a view of the type over them in
// this.buffer's memory, or over a copy when the offset does not suit the element size.
// Type index 14 is lib/v8.js's X509Certificate: a count of 0 throws ERR_INVALID_STATE,
// and otherwise each part of the snapshot is read as node reads it, after which jsn,
// whose node:crypto cannot make an X509Certificate yet, throws its not-implemented error.
//
pub fn read_host_object(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const type_index = try node_shared.call_method(rt, call.this, "readUint32", &.{});
    if (value_module.is_number(type_index) and value_module.to_number_unchecked(type_index) == x509_certificate_host_object) {
        const count = try node_shared.call_method(rt, call.this, "readUint32", &.{});
        if (value_module.is_number(count) and value_module.to_number_unchecked(count) == 0) {
            const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_STATE");
            return node_shared.throw_node_error(rt, invalid, &.{node_shared.text_value(rt, "Invalid serialized X509Certificate")});
        }
        const total: u64 = @intFromFloat(value_module.to_number_unchecked(count));
        const snapshot = array.create_array(rt, 0);
        var entry: u64 = 0;
        while (entry < total) : (entry += 1) {
            const byte_length = try node_shared.call_method(rt, call.this, "readUint32", &.{});
            const bytes = try node_shared.call_method(rt, call.this, "readRawBytes", &.{byte_length});
            try node_shared.array_set(rt, snapshot, entry, bytes);
        }
        // createX509CertificateFromSnapshot(snapshot): jsn's node:crypto cannot make an
        // X509Certificate yet, so this throws its not-implemented error.
        return node_crypto.throw_not_implemented(rt, "X509Certificate");
    }
    const constructor = try array_buffer_view_index_to_type(rt, state, type_index);
    const byte_length = try node_shared.call_method(rt, call.this, "readUint32", &.{});
    const byte_offset = try node_shared.call_method(rt, call.this, "_readRawBytes", &.{byte_length});
    var bytes_per_element = try node_shared.property(rt, constructor, "BYTES_PER_ELEMENT");
    if (!@import("../conversions.zig").to_boolean(bytes_per_element)) {
        bytes_per_element = as_number(1);
    }
    const operators = @import("../operators.zig");
    const source = try node_shared.property(rt, call.this, "buffer");
    const offset = try operators.add(rt, try node_shared.property(rt, source, "byteOffset"), byte_offset);
    const remainder = try operators.numeric(rt, .remainder, offset, bytes_per_element);
    const count = try operators.numeric(rt, .divide, byte_length, bytes_per_element);
    if (value_module.is_number(remainder) and value_module.to_number_unchecked(remainder) == 0) {
        return function.construct(rt, constructor, &.{ try node_shared.property(rt, source, "buffer"), offset, count }, constructor);
    }
    // Copy to an aligned buffer first.
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const copy = try node_shared.call_method(rt, buffer, "allocUnsafe", &.{byte_length});
    const uint8_array = try node_shared.state_get(rt, state, "Uint8Array");
    const start = try operators.add(rt, try node_shared.property(rt, source, "byteOffset"), byte_offset);
    const seen = try function.construct(rt, uint8_array, &.{ try node_shared.property(rt, source, "buffer"), start, byte_length }, uint8_array);
    _ = try node_shared.call_method(rt, copy, "set", &.{seen});
    return function.construct(rt, constructor, &.{
        try node_shared.property(rt, copy, "buffer"),
        try node_shared.property(rt, copy, "byteOffset"),
        count,
    }, constructor);
}

//
// serialize(value): a DefaultSerializer's header and the value, as a Buffer.
//
pub fn serialize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DefaultSerializer");
    const serializer = try function.construct(rt, constructor, &.{}, constructor);
    _ = try node_shared.call_method(rt, serializer, "writeHeader", &.{});
    _ = try node_shared.call_method(rt, serializer, "writeValue", &.{argument(call, 0)});
    const result = try node_shared.call_method(rt, serializer, "releaseBuffer", &.{});
    return node_shared.finish_construct(made, result);
}

//
// deserialize(buffer): the value a DefaultDeserializer reads after the header.
//
pub fn deserialize(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "DefaultDeserializer");
    const deserializer = try function.construct(rt, constructor, &.{argument(call, 0)}, constructor);
    _ = try node_shared.call_method(rt, deserializer, "readHeader", &.{});
    const result = try node_shared.call_method(rt, deserializer, "readValue", &.{});
    return node_shared.finish_construct(made, result);
}

// --------------------------------------------------------------------------------------
// promiseHooks: node's lib/internal/promise_hooks.js
// --------------------------------------------------------------------------------------

//
// The four hook lists of lib/internal/promise_hooks.js, by name, and the module state
// names they are kept under.
//
pub const hook_lists = [_]struct { name: []const u8, list: []const u8 }{
    .{ .name = "init", .list = "promiseHooksInit" },
    .{ .name = "before", .list = "promiseHooksBefore" },
    .{ .name = "after", .list = "promiseHooksAfter" },
    .{ .name = "settled", .list = "promiseHooksSettled" },
};

//
// Makes the promiseHooks object, in module.exports order: createHook, onInit, onBefore,
// onAfter and onSettled, with the hook lists and the functions that run every hook of a
// list in the module state.
//
pub fn make_promise_hooks(rt: *Runtime, state: Value) Thrown!Value {
    for (hook_lists) |entry| {
        node_shared.state_set(rt, state, entry.list, node_shared.make_array(rt));
    }
    node_shared.state_set(rt, state, "initAll", node_shared.make_plain_function(rt, init_all, "initAll", 2, state));
    node_shared.state_set(rt, state, "beforeAll", make_run_hook(rt, state, "promiseHooksBefore"));
    node_shared.state_set(rt, state, "afterAll", make_run_hook(rt, state, "promiseHooksAfter"));
    node_shared.state_set(rt, state, "settledAll", make_run_hook(rt, state, "promiseHooksSettled"));
    node_shared.state_set(rt, state, "stop", node_shared.make_plain_function(rt, stop_hook, "stop", 2, state));
    const hooks = object.create_plain_object(rt);
    const create_hook_function = node_shared.make_plain_function(rt, create_hook, "createHook", 0, state);
    node_shared.define_data(rt, hooks, "createHook", create_hook_function, attribute.default_data);
    const uses = [_]struct { name: []const u8, list: []const u8 }{
        .{ .name = "onInit", .list = "promiseHooksInit" },
        .{ .name = "onBefore", .list = "promiseHooksBefore" },
        .{ .name = "onAfter", .list = "promiseHooksAfter" },
        .{ .name = "onSettled", .list = "promiseHooksSettled" },
    };
    for (uses, 0..) |entry, position| {
        const made = make_use_hook(rt, state, position);
        node_shared.state_set(rt, state, entry.name, made);
        node_shared.define_data(rt, hooks, entry.name, made, attribute.default_data);
    }
    return hooks;
}

//
// Returns the hook list of `position` in hook_lists.
//
pub fn hook_list(rt: *Runtime, state: Value, position: usize) Thrown!Value {
    return node_shared.state_get(rt, state, hook_lists[position].list);
}

//
// initAll(promise, parent): calls every init hook with the promise and its parent, on a
// copy of the list, then throws each error a hook threw as an uncaught exception, so
// every hook runs first.
//
pub fn init_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    return run_all(rt, try hook_list(rt, state, 0), &.{ argument(call, 0), argument(call, 1) });
}

//
// Calls every hook of a copy of `list` with `arguments`, collecting what they throw, then
// triggers each as an uncaught exception, as initAll and makeRunHook's function do.
//
pub fn run_all(rt: *Runtime, list: Value, arguments: []const Value) Thrown!Value {
    const hook_set = try node_shared.array_copy(rt, list);
    const exceptions = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, hook_set);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const hook = try node_shared.array_at(rt, hook_set, index);
        _ = function.call(rt, hook, undefined_value, arguments) catch {
            _ = try node_shared.array_push(rt, exceptions, promise.take_exception(rt));
        };
    }
    const thrown_count = try node_shared.array_length(rt, exceptions);
    index = 0;
    while (index < thrown_count) : (index += 1) {
        promise.trigger_uncaught_exception(rt, try node_shared.array_at(rt, exceptions, index));
    }
    return undefined_value;
}

//
// makeRunHook(list): an arrow function that calls every hook of the list with the promise.
//
pub fn make_run_hook(rt: *Runtime, state: Value, list_name: []const u8) Value {
    const made = function.create_native_function(rt, define.native_code(run_hook), node_shared.text_value(rt, ""), 1, .{});
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = node_shared.state_get(rt, state, list_name) catch unreachable;
    return made;
}

//
// The function makeRunHook makes: every hook of its list, with the promise.
//
pub fn run_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const list = define.slots_of(call.callee)[1];
    return run_all(rt, list, &.{argument(call, 0)});
}

//
// maybeFastPath(list, runAll): the run-all function when the list has more than one hook,
// and otherwise its one hook, or undefined.
//
pub fn maybe_fast_path(rt: *Runtime, list: Value, run_all_function: Value) Thrown!Value {
    if (try node_shared.array_length(rt, list) > 1) {
        return run_all_function;
    }
    return node_shared.array_at(rt, list, 0);
}

//
// update(): sets V8's promise hooks, setPromiseHooks(init, before, after, settled), from
// the four lists, which the runtime's promises call.
//
pub fn update_promise_hooks(rt: *Runtime, state: Value) Thrown!void {
    const init = try maybe_fast_path(rt, try hook_list(rt, state, 0), try node_shared.state_get(rt, state, "initAll"));
    const before = try maybe_fast_path(rt, try hook_list(rt, state, 1), try node_shared.state_get(rt, state, "beforeAll"));
    const after = try maybe_fast_path(rt, try hook_list(rt, state, 2), try node_shared.state_get(rt, state, "afterAll"));
    const settled = try maybe_fast_path(rt, try hook_list(rt, state, 3), try node_shared.state_get(rt, state, "settledAll"));
    rt.promise_hook_init = if (object.is_callable(init)) init else undefined_value;
    rt.promise_hook_before = if (object.is_callable(before)) before else undefined_value;
    rt.promise_hook_after = if (object.is_callable(after)) after else undefined_value;
    rt.promise_hook_settled = if (object.is_callable(settled)) settled else undefined_value;
}

//
// stop(list, hook): removes the hook from the list, when it is there, and updates the
// promise hooks.
//
pub fn stop_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const list = argument(call, 0);
    const hook = argument(call, 1);
    const index_of = try node_shared.property(rt, runtime_state.intrinsic(rt, .array_prototype), "indexOf");
    const found = try function.call(rt, index_of, list, &.{hook});
    const index = value_module.to_number_unchecked(found);
    if (index >= 0) {
        _ = try node_shared.array_remove_at(rt, list, @intFromFloat(index));
        try update_promise_hooks(rt, state);
    }
    return node_shared.finish_construct(made, undefined_value);
}

//
// makeUseHook(name): an arrow function that checks the hook with validatePlainFunction,
// adds it to the list, updates the promise hooks and gives the stop function bound to the
// list and the hook.
//
pub fn make_use_hook(rt: *Runtime, state: Value, position: usize) Value {
    const made = function.create_native_function(rt, define.native_code(use_hook), node_shared.text_value(rt, ""), 1, .{});
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = as_number(@floatFromInt(position));
    return made;
}

//
// The function makeUseHook makes.
//
pub fn use_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = define.slots_of(call.callee)[0];
    const position: usize = @intFromFloat(value_module.to_number_unchecked(define.slots_of(call.callee)[1]));
    const hook = argument(call, 0);
    var name_buffer: [16]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buffer, "{s}Hook", .{hook_lists[position].name}) catch unreachable;
    try validate_plain_function(rt, state, hook, name);
    const list = try hook_list(rt, state, position);
    _ = try node_shared.array_push(rt, list, hook);
    try update_promise_hooks(rt, state);
    const stop = try node_shared.state_get(rt, state, "stop");
    const bind = try node_shared.property(rt, runtime_state.intrinsic(rt, .function_prototype), "bind");
    return function.call(rt, bind, stop, &.{ value_module.null_value, list, hook });
}

//
// validatePlainFunction(value, name): a function that is not async, or ERR_INVALID_ARG_TYPE.
//
pub fn validate_plain_function(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    if (object.is_callable(value)) {
        const tag = node_util_types.tag_of(value);
        if (!std.mem.eql(u8, tag, "async_function") and !std.mem.eql(u8, tag, "async_generator_function")) {
            return;
        }
    }
    const invalid = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(rt, invalid, &.{ node_shared.text_value(rt, name), node_shared.text_value(rt, "Function"), value });
}

//
// createHook({ init, before, after, settled } = kEmptyObject): adds each hook given with
// its use function and gives an arrow function that stops them all.
//
pub fn create_hook(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    if (options == value_module.null_value) {
        return @import("../errors.zig").throw_type_error(rt, "Cannot destructure property 'init' of '(intermediate value)(intermediate value)(intermediate value)' as it is null.");
    }
    var given: [4]Value = undefined;
    for (hook_lists, 0..) |entry, position| {
        given[position] = try node_shared.property(rt, options, entry.name);
    }
    const stops = node_shared.make_array(rt);
    const uses = [_][]const u8{ "onInit", "onBefore", "onAfter", "onSettled" };
    for (given, uses) |hook, use_name| {
        if (@import("../conversions.zig").to_boolean(hook)) {
            const use = try node_shared.state_get(rt, state, use_name);
            _ = try node_shared.array_push(rt, stops, try function.call(rt, use, undefined_value, &.{hook}));
        }
    }
    const stop_all = function.create_native_function(rt, define.native_code(stop_all_hooks), node_shared.text_value(rt, ""), 0, .{});
    define.slots_of(stop_all)[0] = state;
    define.slots_of(stop_all)[1] = stops;
    return node_shared.finish_construct(made, stop_all);
}

//
// The function createHook gives: calls every stop function it holds.
//
pub fn stop_all_hooks(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const stops = define.slots_of(call.callee)[1];
    const count = try node_shared.array_length(rt, stops);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        _ = try function.call(rt, try node_shared.array_at(rt, stops, index), undefined_value, &.{});
    }
    return undefined_value;
}

// --------------------------------------------------------------------------------------
// GCProfiler: lib/v8.js's class over node's binding GCProfiler (src/node_v8.cc)
// --------------------------------------------------------------------------------------

//
// The heap figures a GCProfiler records before and after a collection: the statistics
// node's SetHeapStatistics writes, and each heap space's.
//
pub const GcSnapshot = struct {
    heap: HeapStatistics,
    spaces: [heap_space_names.len]SpaceStatistics,
};

//
// One collection a GCProfiler saw, as node's BeforeGCCallback and AfterGCCallback write
// it: the figures before and after and the microseconds it took.
//
pub const GcRecord = struct {
    before: GcSnapshot,
    after: GcSnapshot,
    cost_microseconds: f64,
};

//
// The collections recorded while a GCProfiler runs, how many are running, and the
// figures and start time of a collection under way. The runtime of a thread is its own,
// so these are kept for each thread.
//
pub threadlocal var gc_records: std.ArrayList(GcRecord) = .empty;
pub threadlocal var gc_profilers_running: u32 = 0;
pub threadlocal var gc_before: ?GcSnapshot = null;
pub threadlocal var gc_start_nanoseconds: u64 = 0;

//
// Takes the heap figures of a snapshot. It allocates no cell, so it can run while the
// collector is about to start or has just finished.
//
pub fn take_snapshot(rt: *Runtime) GcSnapshot {
    var snapshot: GcSnapshot = .{ .heap = heap_statistics(rt), .spaces = undefined };
    for (0..heap_space_names.len) |index| {
        snapshot.spaces[index] = space_statistics(rt, index);
    }
    return snapshot;
}

//
// The collector's hook: while a GCProfiler runs, records the figures before a collection
// and, after it, the record of it, as node's GC prologue and epilogue callbacks do.
//
pub fn gc_hook(rt: *Runtime, before: bool) void {
    if (gc_profilers_running == 0) {
        return;
    }
    if (before) {
        gc_before = take_snapshot(rt);
        gc_start_nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
        return;
    }
    const recorded_before = gc_before orelse return;
    gc_before = null;
    const elapsed = platform_module.monotonic_nanoseconds(&rt.platform) - gc_start_nanoseconds;
    const record: GcRecord = .{
        .before = recorded_before,
        .after = take_snapshot(rt),
        .cost_microseconds = @as(f64, @floatFromInt(elapsed)) / 1e3,
    };
    gc_records.append(runtime_state.system_allocator(rt), record) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Makes the GCProfiler class: start, stop and [Symbol.dispose] on its prototype, each
// instance's #profiler kept in a WeakMap of the module state.
//
pub fn make_gc_profiler(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "gcProfilers", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "gcBindings", try node_shared.make_weak_map(rt));
    const prototype = object.create_plain_object(rt);
    const made = node_shared.create_class(rt, gc_profiler_body, "GCProfiler", 0, prototype, 0, state);
    _ = node_shared.define_method_on(rt, prototype, "start", gc_profiler_start, 0, state, false);
    _ = node_shared.define_method_on(rt, prototype, "stop", gc_profiler_stop, 0, state, false);
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = define.create_function(rt, gc_profiler_dispose, define.symbol_function_name(rt, dispose_key, ""), 0);
    define.slots_of(dispose)[0] = state;
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, attribute.writable | attribute.configurable);
    return made;
}

//
// The GCProfiler constructor: the instance with #profiler null.
//
pub fn gc_profiler_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "GCProfiler");
    const state = node_shared.state_of(call);
    const prototype = try node_shared.prototype_from_new_target(rt, call, runtime_state.intrinsic(rt, .object_prototype));
    const made = object.create_object(rt, prototype);
    const profilers = try node_shared.state_get(rt, state, "gcProfilers");
    _ = try node_shared.call_weak_map(rt, profilers, "set", &.{ made, value_module.null_value });
    return made;
}

//
// Reads this.#profiler, throwing the TypeError reading a private field throws on an
// object the class did not make.
//
pub fn private_profiler(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const profilers = try node_shared.state_get(rt, state, "gcProfilers");
    if (value_module.is_object(this)) {
        if (conversions_to_boolean(try node_shared.call_weak_map(rt, profilers, "has", &.{this}))) {
            return node_shared.call_weak_map(rt, profilers, "get", &.{this});
        }
    }
    return @import("../errors.zig").throw_type_error(rt, "Cannot read private member #profiler from an object whose class did not declare it");
}

fn conversions_to_boolean(value: Value) bool {
    return @import("../conversions.zig").to_boolean(value);
}

//
// start(): makes and starts a binding profiler when there is none.
//
pub fn gc_profiler_start(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (try private_profiler(rt, state, call.this) != value_module.null_value) {
        return undefined_value;
    }
    const binding = node_shared.make_state(rt);
    node_shared.state_set(rt, binding, "state", node_shared.text_value(rt, "initialized"));
    const profilers = try node_shared.state_get(rt, state, "gcProfilers");
    _ = try node_shared.call_weak_map(rt, profilers, "set", &.{ call.this, binding });
    binding_start(rt, binding);
    return undefined_value;
}

//
// The binding profiler's Start: records the version, the start time in milliseconds since
// the epoch and the first collection it will report, and starts listening to the
// collector, unless it has been started before.
//
pub fn binding_start(rt: *Runtime, binding: Value) void {
    const current = node_shared.state_get(rt, binding, "state") catch unreachable;
    if (!string.equals_latin1(rt, current, "initialized")) {
        return;
    }
    const now = platform_module.wall_clock_nanoseconds(&rt.platform) / std.time.ns_per_ms;
    node_shared.state_set(rt, binding, "startTime", as_number(@floatFromInt(now)));
    node_shared.state_set(rt, binding, "firstRecord", as_number(@floatFromInt(gc_records.items.len)));
    gc_profilers_running += 1;
    rt.gc_hook = gc_hook;
    node_shared.state_set(rt, binding, "state", node_shared.text_value(rt, "started"));
}

//
// stop(): stops the binding profiler, if any, and gives its data parsed from JSON.
//
pub fn gc_profiler_stop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const binding = try private_profiler(rt, state, call.this);
    if (binding == value_module.null_value) {
        return undefined_value;
    }
    const data = try binding_stop(rt, binding);
    const profilers = try node_shared.state_get(rt, state, "gcProfilers");
    _ = try node_shared.call_weak_map(rt, profilers, "set", &.{ call.this, value_module.null_value });
    const json = try node_shared.read_global(rt, "JSON");
    return node_shared.call_method(rt, json, "parse", &.{data});
}

//
// [Symbol.dispose](): this.stop().
//
pub fn gc_profiler_dispose(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.call_method(rt, call.this, "stop", &.{});
    return undefined_value;
}

//
// The binding profiler's Stop: the JSON text of node's GCProfiler, with the version, the
// start time, a statistics entry for each collection since it started and the end time,
// or undefined when it is not running.
//
pub fn binding_stop(rt: *Runtime, binding: Value) Thrown!Value {
    const current = try node_shared.state_get(rt, binding, "state");
    if (!string.equals_latin1(rt, current, "started")) {
        return undefined_value;
    }
    const gpa = runtime_state.system_allocator(rt);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    const start_time = value_module.to_number_unchecked(try node_shared.state_get(rt, binding, "startTime"));
    const first: usize = @intFromFloat(value_module.to_number_unchecked(try node_shared.state_get(rt, binding, "firstRecord")));
    const writer: JsonText = .{ .text = &text, .gpa = gpa };
    writer.print("{{\"version\":1,\"startTime\":{d},\"statistics\":[", .{start_time}) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    for (gc_records.items[first..], 0..) |record, position| {
        if (position > 0) {
            writer.writeAll(",") catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
        write_record(writer, record) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    const end_time = platform_module.wall_clock_nanoseconds(&rt.platform) / std.time.ns_per_ms;
    writer.print("],\"endTime\":{d}}}", .{end_time}) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    gc_profilers_running -= 1;
    if (gc_profilers_running == 0) {
        gc_records.clearRetainingCapacity();
        gc_before = null;
    }
    node_shared.state_set(rt, binding, "state", node_shared.text_value(rt, "stopped"));
    return string.string_from_latin1(rt, text.items);
}

//
// The JSON text a binding profiler's Stop builds, appended to in the system allocator.
//
pub const JsonText = struct {
    text: *std.ArrayList(u8),
    gpa: std.mem.Allocator,

    pub fn print(self: JsonText, comptime format: []const u8, arguments: anytype) !void {
        try self.text.print(self.gpa, format, arguments);
    }

    pub fn writeAll(self: JsonText, bytes: []const u8) !void {
        try self.text.appendSlice(self.gpa, bytes);
    }
};

//
// Writes one statistics entry as node's GC callbacks write it: gcType, beforeGC, cost and
// afterGC. jsn's collector marks and sweeps the whole heap at once, which V8 names
// MarkSweepCompact.
//
pub fn write_record(writer: anytype, record: GcRecord) !void {
    try writer.writeAll("{\"gcType\":\"MarkSweepCompact\",\"beforeGC\":");
    try write_snapshot(writer, record.before);
    try writer.print(",\"cost\":{d},\"afterGC\":", .{record.cost_microseconds});
    try write_snapshot(writer, record.after);
    try writer.writeAll("}");
}

//
// Writes node's SetHeapStatistics object: heapStatistics, then heapSpaceStatistics.
//
pub fn write_snapshot(writer: anytype, snapshot: GcSnapshot) !void {
    const heap = snapshot.heap;
    try writer.print(
        "{{\"heapStatistics\":{{\"totalHeapSize\":{d},\"totalHeapSizeExecutable\":{d},\"totalPhysicalSize\":{d},\"totalAvailableSize\":{d},\"totalGlobalHandlesSize\":{d},\"usedGlobalHandlesSize\":{d},\"usedHeapSize\":{d},\"heapSizeLimit\":{d},\"mallocedMemory\":{d},\"externalMemory\":{d},\"peakMallocedMemory\":{d}}},\"heapSpaceStatistics\":[",
        .{
            heap.total_heap_size,          heap.total_heap_size_executable, heap.total_physical_size,
            heap.total_available_size,     heap.total_global_handles_size,  heap.used_global_handles_size,
            heap.used_heap_size,           heap.heap_size_limit,            heap.malloced_memory,
            heap.external_memory,          heap.peak_malloced_memory,
        },
    );
    for (snapshot.spaces, heap_space_names, 0..) |space, name, index| {
        if (index > 0) {
            try writer.writeAll(",");
        }
        try writer.print(
            "{{\"spaceName\":\"{s}\",\"spaceSize\":{d},\"spaceUsedSize\":{d},\"spaceAvailableSize\":{d},\"physicalSpaceSize\":{d}}}",
            .{ name, space.space_size, space.space_used_size, space.space_available_size, space.physical_space_size },
        );
    }
    try writer.writeAll("]}");
}

// --------------------------------------------------------------------------------------
// startupSnapshot: lib/internal/v8/startup_snapshot.js's namespace
// --------------------------------------------------------------------------------------

//
// Makes the startupSnapshot namespace, in its order: addDeserializeCallback,
// addSerializeCallback, setDeserializeMainFunction and isBuildingSnapshot. A jsn
// executable never builds a node startup snapshot, so isBuildingSnapshot gives
// isBuildingSnapshotBuffer[0], which is 0, and the other three throw
// ERR_NOT_BUILDING_SNAPSHOT before they check their callback, as node does outside
// --build-snapshot.
//
pub fn make_startup_snapshot(rt: *Runtime, state: Value) Value {
    const namespace = object.create_plain_object(rt);
    const functions = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "addDeserializeCallback", .body = not_building_snapshot, .length = 2 },
        .{ .name = "addSerializeCallback", .body = not_building_snapshot, .length = 2 },
        .{ .name = "setDeserializeMainFunction", .body = not_building_snapshot, .length = 2 },
        .{ .name = "isBuildingSnapshot", .body = is_building_snapshot, .length = 0 },
    };
    inline for (functions) |entry| {
        const made = node_shared.make_plain_function(rt, entry.body, entry.name, entry.length, state);
        node_shared.define_data(rt, namespace, entry.name, made, attribute.default_data);
    }
    return namespace;
}

//
// isBuildingSnapshot(): isBuildingSnapshotBuffer[0], 0 in a program that is not building a
// startup snapshot, which no jsn executable is.
//
pub fn is_building_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, as_number(0));
}

//
// addDeserializeCallback, addSerializeCallback and setDeserializeMainFunction:
// throwIfNotBuildingSnapshot() comes first in each, and throws ERR_NOT_BUILDING_SNAPSHOT.
//
pub fn not_building_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ERR_NOT_BUILDING_SNAPSHOT");
    return node_shared.throw_node_error(rt, constructor, &.{});
}

// --------------------------------------------------------------------------------------
// Validators lib/v8.js and its helpers use that node:internal/errors does not export
// --------------------------------------------------------------------------------------

//
// Throws ERR_OUT_OF_RANGE(name, range, value) with `range` as text.
//
pub fn throw_out_of_range(rt: *Runtime, state: Value, name: []const u8, range: []const u8, value: Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    return node_shared.throw_node_error(rt, constructor, &.{ node_shared.text_value(rt, name), string.string_from_wtf8(rt, range), value });
}

//
// Throws ERR_INVALID_ARG_TYPE(name, 'number', value).
//
pub fn throw_not_number(rt: *Runtime, state: Value, name: []const u8, value: Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(rt, constructor, &.{ node_shared.text_value(rt, name), node_shared.text_value(rt, "number"), value });
}

//
// node's validateUint32(value, name, positive): a number, an integer, and from 0, or 1 when
// positive, to 4294967295.
//
pub fn validate_uint32(rt: *Runtime, state: Value, value: Value, name: []const u8, positive: bool) Thrown!void {
    if (!value_module.is_number(value)) {
        return throw_not_number(rt, state, name, value);
    }
    const given = value_module.to_number_unchecked(value);
    if (!std.math.isFinite(given) or given != @trunc(given)) {
        return throw_out_of_range(rt, state, name, "an integer", value);
    }
    const min: f64 = if (positive) 1 else 0;
    if (given < min or given > 4294967295) {
        const range = if (positive) ">= 1 && <= 4294967295" else ">= 0 && <= 4294967295";
        return throw_out_of_range(rt, state, name, range, value);
    }
}

//
// node's validateInt32(value, name, min): a number, an integer, and from `min` to
// 2147483647.
//
pub fn validate_int32(rt: *Runtime, state: Value, value: Value, name: []const u8, min: i64) Thrown!void {
    if (!value_module.is_number(value)) {
        return throw_not_number(rt, state, name, value);
    }
    const given = value_module.to_number_unchecked(value);
    if (!std.math.isFinite(given) or given != @trunc(given)) {
        return throw_out_of_range(rt, state, name, "an integer", value);
    }
    if (given < @as(f64, @floatFromInt(min)) or given > 2147483647) {
        var buffer: [64]u8 = undefined;
        const range = std.fmt.bufPrint(&buffer, ">= {d} && <= 2147483647", .{min}) catch unreachable;
        return throw_out_of_range(rt, state, name, range, value);
    }
}

//
// Calls one of node:internal/errors' validators the module state holds.
//
pub fn call_validator(rt: *Runtime, state: Value, validator: []const u8, arguments: []const Value) Thrown!void {
    const function_value = try node_shared.state_get(rt, state, validator);
    _ = try function.call(rt, function_value, undefined_value, arguments);
}

// --------------------------------------------------------------------------------------
// setHeapSnapshotNearHeapLimit, setHeapProfileNearHeapLimit, takeCoverage, stopCoverage
// --------------------------------------------------------------------------------------

//
// setHeapSnapshotNearHeapLimit(limit): checks limit with validateUint32(limit, 'limit',
// true), then, the first time and when --heapsnapshot-near-heap-limit gave none, asks for
// up to `limit` snapshots near the heap limit. jsn's heap has no limit of its own, so the
// callback that would write them never runs; the request is kept in the module state.
//
pub fn set_heap_snapshot_near_heap_limit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const limit = argument(call, 0);
    try validate_uint32(rt, state, limit, "limit", true);
    // getOptionValue('--heapsnapshot-near-heap-limit') is 0: jsn takes no such option.
    if (try node_shared.state_get(rt, state, "heapSnapshotNearHeapLimitCallbackAdded") == value_module.true_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    node_shared.state_set(rt, state, "heapSnapshotNearHeapLimitCallbackAdded", value_module.true_value);
    node_shared.state_set(rt, state, "heapSnapshotNearHeapLimit", limit);
    return node_shared.finish_construct(made, undefined_value);
}

//
// setHeapProfileNearHeapLimit(limit): checks limit as setHeapSnapshotNearHeapLimit does and,
// the first time, asks for a heap profile near the heap limit, which jsn, whose heap has
// no limit, keeps but never takes.
//
pub fn set_heap_profile_near_heap_limit(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const limit = argument(call, 0);
    try validate_uint32(rt, state, limit, "limit", true);
    if (try node_shared.state_get(rt, state, "heapProfileNearHeapLimitAdded") == value_module.true_value) {
        return node_shared.finish_construct(made, undefined_value);
    }
    node_shared.state_set(rt, state, "heapProfileNearHeapLimit", limit);
    node_shared.state_set(rt, state, "heapProfileNearHeapLimitAdded", value_module.true_value);
    return node_shared.finish_construct(made, undefined_value);
}

//
// takeCoverage() and stopCoverage(): node's profiler binding writes the coverage V8 has
// gathered when NODE_V8_COVERAGE names a directory, and does nothing otherwise. A jsn
// executable gathers no source coverage, so both do nothing.
//
pub fn coverage_noop(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    return node_shared.finish_construct(made, undefined_value);
}

// --------------------------------------------------------------------------------------
// startCpuProfile and startHeapProfile
// --------------------------------------------------------------------------------------

//
// V8's kMaxSimultaneousProfiles: starting one more CPU profile throws
// ERR_CPU_PROFILE_TOO_MANY.
//
pub const cpu_profiles_max: u32 = 100;

//
// Makes a class of a profile handle: a constructor and stop and [Symbol.dispose] on its
// prototype, its private fields kept in a WeakMap of the module state.
//
pub fn make_profile_handle(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    comptime stop: define.NativeBody,
) Value {
    const prototype = object.create_plain_object(rt);
    const made = node_shared.create_class(rt, body, name, 0, prototype, 0, state);
    _ = node_shared.define_method_on(rt, prototype, "stop", stop, 0, state, false);
    const dispose_key = runtime_state.well_known_symbol(rt, .dispose);
    const dispose = define.create_function(rt, gc_profiler_dispose, define.symbol_function_name(rt, dispose_key, ""), 0);
    define.slots_of(dispose)[0] = state;
    object.define_property_with_attributes(rt, prototype, dispose_key, dispose, attribute.writable | attribute.configurable);
    return made;
}

//
// The SyncCPUProfileHandle and SyncHeapProfileHandle constructors: the handle, with
// #stopped false and, for a CPU profile, #id the profile's id.
//
pub fn profile_handle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "SyncProfileHandle");
    const state = node_shared.state_of(call);
    const prototype = try node_shared.prototype_from_new_target(rt, call, runtime_state.intrinsic(rt, .object_prototype));
    const made = object.create_object(rt, prototype);
    const fields = node_shared.make_state(rt);
    node_shared.state_set(rt, fields, "id", argument(call, 0));
    node_shared.state_set(rt, fields, "stopped", value_module.false_value);
    const handles = try node_shared.state_get(rt, state, "profileHandles");
    _ = try node_shared.call_weak_map(rt, handles, "set", &.{ made, fields });
    return made;
}

//
// Reads a handle's private fields, throwing what reading #stopped throws on an object the
// class did not make.
//
pub fn handle_fields(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    const handles = try node_shared.state_get(rt, state, "profileHandles");
    if (value_module.is_object(this)) {
        const held = try node_shared.call_weak_map(rt, handles, "get", &.{this});
        if (held != undefined_value) {
            return held;
        }
    }
    return @import("../errors.zig").throw_type_error(rt, "Cannot read private member #stopped from an object whose class did not declare it");
}

//
// startCpuProfile(options): normalizeCpuProfileOptions checks options.sampleInterval, in
// milliseconds from 0 to 0x7FFFFFFF microseconds, and options.maxBufferSize, from 1 to
// 0xFFFFFFFF samples, then the binding starts a profile, throwing
// ERR_CPU_PROFILE_TOO_MANY past V8's hundred at once, and the id goes into a
// SyncCPUProfileHandle.
//
pub fn start_cpu_profile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try call_validator(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options") });
    const sample_interval = try node_shared.property(rt, options, "sampleInterval");
    const max_buffer_size = try node_shared.property(rt, options, "maxBufferSize");
    if (sample_interval != undefined_value) {
        try call_validator(rt, state, "validateNumber", &.{ sample_interval, node_shared.text_value(rt, "options.sampleInterval"), as_number(0), as_number(@as(f64, 0x7FFFFFFF) / 1000) });
    }
    if (max_buffer_size != undefined_value) {
        try call_validator(rt, state, "validateNumber", &.{ max_buffer_size, node_shared.text_value(rt, "options.maxBufferSize"), as_number(1), as_number(0xFFFF_FFFF) });
    }
    const running: u32 = @intFromFloat(value_module.to_number_unchecked(try node_shared.state_get(rt, state, "cpuProfilesRunning")));
    if (running >= cpu_profiles_max) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_CPU_PROFILE_TOO_MANY", "There are too many CPU profiles");
    }
    const id = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "nextCpuProfileId"));
    node_shared.state_set(rt, state, "nextCpuProfileId", as_number(id + 1));
    node_shared.state_set(rt, state, "cpuProfilesRunning", as_number(@floatFromInt(running + 1)));
    const starts = try node_shared.state_get(rt, state, "cpuProfileStarts");
    const now = platform_module.monotonic_nanoseconds(&rt.platform) / std.time.ns_per_us;
    try object.set_property(rt, starts, object.key_from_number(rt, id), as_number(@floatFromInt(now)));
    const handle_class = try node_shared.state_get(rt, state, "SyncCPUProfileHandle");
    const handle = try function.construct(rt, handle_class, &.{as_number(id)}, handle_class);
    return node_shared.finish_construct(made, handle);
}

//
// SyncCPUProfileHandle.prototype.stop(): undefined once stopped, and otherwise the JSON
// of the profile V8's CpuProfile::Serialize writes: nodes, startTime, endTime, samples
// and timeDeltas, in microseconds. jsn has no sampling profiler, so the profile holds
// the root node only and no samples.
//
pub fn stop_cpu_profile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const fields = try handle_fields(rt, state, call.this);
    if (try node_shared.state_get(rt, fields, "stopped") == value_module.true_value) {
        return undefined_value;
    }
    node_shared.state_set(rt, fields, "stopped", value_module.true_value);
    const id = try node_shared.state_get(rt, fields, "id");
    const starts = try node_shared.state_get(rt, state, "cpuProfileStarts");
    const key = object.key_from_number(rt, value_module.to_number_unchecked(id));
    const start = try object.get_property(rt, starts, key);
    if (start == undefined_value) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_CPU_PROFILE_NOT_STARTED", "CPU profile not started");
    }
    _ = try object.delete(rt, starts, key);
    const running = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "cpuProfilesRunning"));
    node_shared.state_set(rt, state, "cpuProfilesRunning", as_number(running - 1));
    const end = platform_module.monotonic_nanoseconds(&rt.platform) / std.time.ns_per_us;
    var buffer: [512]u8 = undefined;
    const text = std.fmt.bufPrint(
        &buffer,
        "{{\"nodes\":[{{\"id\":1,\"hitCount\":0,\"callFrame\":{{\"functionName\":\"(root)\",\"lineNumber\":-1,\"columnNumber\":-1,\"scriptId\":0,\"url\":\"\"}},\"children\":[]}}],\"startTime\":{d},\"endTime\":{d},\"samples\":[],\"timeDeltas\":[]}}",
        .{ value_module.to_number_unchecked(start), end },
    ) catch unreachable;
    return string.string_from_latin1(rt, text);
}

//
// startHeapProfile(options): normalizeHeapProfileOptions checks sampleInterval (an integer
// from 1, 512 KiB by default), stackDepth (an int32 from 0, 16 by default), forceGC,
// includeObjectsCollectedByMajorGC and includeObjectsCollectedByMinorGC (booleans, false
// by default), then the binding starts the sampling heap profiler, throwing
// ERR_HEAP_PROFILE_HAVE_BEEN_STARTED when it runs already, and gives a
// SyncHeapProfileHandle.
//
pub fn start_heap_profile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    var options = argument(call, 0);
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try call_validator(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options") });
    const defaults = [_]struct { name: []const u8, value: Value }{
        .{ .name = "sampleInterval", .value = as_number(512 * 1024) },
        .{ .name = "stackDepth", .value = as_number(16) },
        .{ .name = "forceGC", .value = value_module.false_value },
        .{ .name = "includeObjectsCollectedByMajorGC", .value = value_module.false_value },
        .{ .name = "includeObjectsCollectedByMinorGC", .value = value_module.false_value },
    };
    var given: [defaults.len]Value = undefined;
    for (defaults, 0..) |entry, index| {
        given[index] = try node_shared.property(rt, options, entry.name);
        if (given[index] == undefined_value) {
            given[index] = entry.value;
        }
    }
    try call_validator(rt, state, "validateInteger", &.{ given[0], node_shared.text_value(rt, "options.sampleInterval"), as_number(1) });
    try validate_int32(rt, state, given[1], "options.stackDepth", 0);
    try call_validator(rt, state, "validateBoolean", &.{ given[2], node_shared.text_value(rt, "options.forceGC") });
    try call_validator(rt, state, "validateBoolean", &.{ given[3], node_shared.text_value(rt, "options.includeObjectsCollectedByMajorGC") });
    try call_validator(rt, state, "validateBoolean", &.{ given[4], node_shared.text_value(rt, "options.includeObjectsCollectedByMinorGC") });
    if (try node_shared.state_get(rt, state, "heapProfileRunning") == value_module.true_value) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_HEAP_PROFILE_HAVE_BEEN_STARTED", "Heap profile has been started");
    }
    node_shared.state_set(rt, state, "heapProfileRunning", value_module.true_value);
    const handle_class = try node_shared.state_get(rt, state, "SyncHeapProfileHandle");
    const handle = try function.construct(rt, handle_class, &.{}, handle_class);
    return node_shared.finish_construct(made, handle);
}

//
// SyncHeapProfileHandle.prototype.stop(): undefined once stopped, and otherwise the JSON
// node's SerializeHeapProfile writes of V8's sampling heap profile: the samples and the
// head of the allocation tree. jsn takes no allocation samples, so the tree is the root
// alone, as V8's is when nothing was sampled; with no profile running it throws
// ERR_HEAP_PROFILE_NOT_STARTED.
//
pub fn stop_heap_profile(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const fields = try handle_fields(rt, state, call.this);
    if (try node_shared.state_get(rt, fields, "stopped") == value_module.true_value) {
        return undefined_value;
    }
    node_shared.state_set(rt, fields, "stopped", value_module.true_value);
    if (try node_shared.state_get(rt, state, "heapProfileRunning") != value_module.true_value) {
        return node_crypto.throw_coded_error(rt, "Error", "ERR_HEAP_PROFILE_NOT_STARTED", "heap profile not started");
    }
    node_shared.state_set(rt, state, "heapProfileRunning", value_module.false_value);
    return string.string_from_latin1(rt, "{\"samples\":[],\"head\":{\"selfSize\":0,\"selfCount\":0,\"id\":1,\"callFrame\":{\"scriptId\":0,\"lineNumber\":-1,\"columnNumber\":-1,\"functionName\":\"(root)\",\"url\":\"\"},\"children\":[]}}");
}

// --------------------------------------------------------------------------------------
// Heap snapshots: getHeapSnapshot and writeHeapSnapshot
// --------------------------------------------------------------------------------------

//
// getHeapSnapshotOptions(options): checks options and its exposeInternals and
// exposeNumericValues, booleans that are false by default, as lib/internal/heap_utils.js
// does. jsn's snapshot has no internal nodes to expose, and no numbers in the heap.
//
pub fn check_heap_snapshot_options(rt: *Runtime, state: Value, given: Value) Thrown!void {
    var options = given;
    if (options == undefined_value) {
        options = object.create_plain_object(rt);
    }
    try call_validator(rt, state, "validateObject", &.{ options, node_shared.text_value(rt, "options") });
    for ([_][]const u8{ "exposeInternals", "exposeNumericValues" }) |name| {
        var value = try node_shared.property(rt, options, name);
        if (value == undefined_value) {
            value = value_module.false_value;
        }
        var buffer: [32]u8 = undefined;
        const label = std.fmt.bufPrint(&buffer, "options.{s}", .{name}) catch unreachable;
        try call_validator(rt, state, "validateBoolean", &.{ value, node_shared.text_value(rt, label) });
    }
}

//
// V8's heap snapshot node types, in node_types' order.
//
pub const NodeType = enum(u8) {
    hidden,
    array,
    string,
    object,
    code,
    closure,
    regexp,
    number,
    native,
    synthetic,
    concatenated_string,
    sliced_string,
    symbol,
    bigint,
    object_shape,
};

//
// V8's heap snapshot edge types, in edge_types' order.
//
pub const EdgeType = enum(u8) {
    context,
    element,
    property,
    internal,
    hidden,
    shortcut,
    weak,
};

//
// One edge of the snapshot graph: its type, its name (a string index) or element index,
// and the node it leads to.
//
pub const SnapshotEdge = struct {
    edge_type: EdgeType,
    name_or_index: u64,
    to: u32,
};

//
// One node: its type, name (a string index), size, and where its edges start.
//
pub const SnapshotNode = struct {
    node_type: NodeType,
    name: u32,
    self_size: u64,
    first_edge: u32,
    edge_count: u32,
};

//
// Builds V8's .heapsnapshot JSON of the values jsn's heap holds, as V8's
// HeapSnapshotJSONSerializer writes it, from the graph a walk from the roots finds: a
// synthetic root, "(GC roots)" under it, the global object and "(Module bindings)",
// which holds the program's module-level bindings, then every object, string, symbol
// and BigInt they reach. An object's edges are its own properties (accessors as "get"
// and "set" edges), its elements, its prototype as __proto__, and the internal values of
// wrappers, collections, views and RegExps. jsn keeps no heap numbers and no machine code
// in its heap, so there are no number or code nodes.
//
pub const SnapshotBuilder = struct {
    rt: *Runtime,
    gpa: std.mem.Allocator,
    nodes: std.ArrayList(SnapshotNode) = .empty,
    values: std.ArrayList(Value) = .empty,
    edges: std.ArrayList(SnapshotEdge) = .empty,
    strings: std.ArrayList([]const u8) = .empty,
    string_indexes: std.StringHashMapUnmanaged(u32) = .empty,
    node_of_value: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    pub fn deinit(self: *SnapshotBuilder) void {
        for (self.strings.items) |text| {
            self.gpa.free(text);
        }
        self.strings.deinit(self.gpa);
        self.string_indexes.deinit(self.gpa);
        self.nodes.deinit(self.gpa);
        self.values.deinit(self.gpa);
        self.edges.deinit(self.gpa);
        self.node_of_value.deinit(self.gpa);
    }

    fn oom(self: *SnapshotBuilder) noreturn {
        runtime_state.fatal(self.rt, "Fatal: the runtime ran out of memory.");
    }

    //
    // The index of `text` in the strings table, adding it the first time.
    //
    pub fn intern(self: *SnapshotBuilder, text: []const u8) u32 {
        if (self.string_indexes.get(text)) |index| {
            return index;
        }
        const copy = self.gpa.dupe(u8, text) catch self.oom();
        const index: u32 = @intCast(self.strings.items.len);
        self.strings.append(self.gpa, copy) catch self.oom();
        self.string_indexes.put(self.gpa, copy, index) catch self.oom();
        return index;
    }

    //
    // The index of a string value's UTF-8 text in the strings table.
    //
    pub fn intern_value(self: *SnapshotBuilder, text: Value) u32 {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(self.gpa);
        string.append_utf8(self.rt, &bytes, self.gpa, text, true) catch self.oom();
        return self.intern(bytes.items);
    }

    //
    // Adds a node standing for `value`, or a synthetic one when it is undefined.
    //
    pub fn add_node(self: *SnapshotBuilder, node_type: NodeType, name: u32, self_size: u64, value: Value) u32 {
        const index: u32 = @intCast(self.nodes.items.len);
        self.nodes.append(self.gpa, .{ .node_type = node_type, .name = name, .self_size = self_size, .first_edge = 0, .edge_count = 0 }) catch self.oom();
        self.values.append(self.gpa, value) catch self.oom();
        if (value != undefined_value) {
            self.node_of_value.put(self.gpa, value, index) catch self.oom();
        }
        return index;
    }

    //
    // Returns the node of a value the snapshot shows, adding it when it is new, or null for
    // a value that is no heap object, string, symbol or BigInt.
    //
    pub fn node_for(self: *SnapshotBuilder, value: Value) Thrown!?u32 {
        if (!value_module.is_object(value) and !value_module.is_string(value) and !value_module.is_symbol(value) and !value_module.is_bigint(value)) {
            return null;
        }
        if (self.node_of_value.get(value)) |index| {
            return index;
        }
        const rt = self.rt;
        const cell = value_module.pointer_of(value);
        const size = heap_module.size_of_cell(&rt.heap, cell);
        if (value_module.is_string(value)) {
            const header: *const heap_module.CellHeader = @ptrFromInt(cell);
            const node_type: NodeType = if (header.kind == .rope) .concatenated_string else .string;
            return self.add_node(node_type, self.intern_value(value), size, value);
        }
        if (value_module.is_symbol(value)) {
            return self.add_node(.symbol, self.intern("symbol"), size, value);
        }
        if (value_module.is_bigint(value)) {
            return self.add_node(.bigint, self.intern("bigint"), size, value);
        }
        const class = object_layout.class_of(value);
        if (object.is_callable(value)) {
            var name = self.intern("");
            var descriptor: object.PropertyDescriptor = .{};
            if (object.ordinary_get_own_property(rt, value, runtime_state.name_value(rt, .name), &descriptor) and value_module.is_string(descriptor.value)) {
                name = self.intern_value(descriptor.value);
            }
            return self.add_node(.closure, name, size, value);
        }
        if (class == .regexp) {
            return self.add_node(.regexp, self.intern_value(object_layout.layout_of(object_layout.RegExpObject, value).source), size, value);
        }
        if (class == .array) {
            return self.add_node(.object, self.intern("Array"), size, value);
        }
        return self.add_node(.object, self.intern_value(constructor_name(rt, value)), size, value);
    }

    //
    // Adds an edge from the node being expanded.
    //
    pub fn add_edge(self: *SnapshotBuilder, edge_type: EdgeType, name_or_index: u64, to: u32) void {
        self.edges.append(self.gpa, .{ .edge_type = edge_type, .name_or_index = name_or_index, .to = to }) catch self.oom();
    }

    //
    // Adds a named edge to `value`'s node, when the snapshot shows it.
    //
    pub fn edge_to(self: *SnapshotBuilder, edge_type: EdgeType, name: []const u8, value: Value) Thrown!void {
        if (try self.node_for(value)) |to| {
            self.add_edge(edge_type, self.intern(name), to);
        }
    }

    //
    // Adds the edge of a property key to `value`'s node: an element edge for an index,
    // a property edge named by the string or by Symbol(description) otherwise, with
    // `prefix` before the name for an accessor's getter or setter.
    //
    pub fn property_edge(self: *SnapshotBuilder, key: Value, value: Value, prefix: []const u8) Thrown!void {
        const to = try self.node_for(value) orelse return;
        if (object.index_of_key(key)) |index| {
            if (prefix.len == 0) {
                self.add_edge(.element, index, to);
                return;
            }
        }
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(self.gpa);
        bytes.appendSlice(self.gpa, prefix) catch self.oom();
        if (value_module.is_symbol(key)) {
            bytes.appendSlice(self.gpa, "Symbol(") catch self.oom();
            const description = symbol_module.description_of(key);
            if (value_module.is_string(description)) {
                string.append_utf8(self.rt, &bytes, self.gpa, description, true) catch self.oom();
            }
            bytes.appendSlice(self.gpa, ")") catch self.oom();
        } else {
            string.append_utf8(self.rt, &bytes, self.gpa, object.key_to_value(self.rt, key), true) catch self.oom();
        }
        self.add_edge(.property, self.intern(bytes.items), to);
    }

    //
    // Adds the edges of node `index`, the object or synthetic node at that place.
    //
    pub fn expand(self: *SnapshotBuilder, index: u32) Thrown!void {
        const value = self.values.items[index];
        self.nodes.items[index].first_edge = @intCast(self.edges.items.len);
        defer self.nodes.items[index].edge_count = @as(u32, @intCast(self.edges.items.len)) - self.nodes.items[index].first_edge;
        if (!value_module.is_object(value)) {
            return;
        }
        const layout = object_layout.object_of(value);
        if (layout.properties != 0) {
            const entries = property_table.entries_of(layout.properties);
            const used = property_table.header_of(layout.properties).used;
            for (entries[0..used]) |entry| {
                if (entry.key == value_module.empty_value or !object.is_property_key(entry.key)) {
                    continue;
                }
                if (entry.attributes & attribute.accessor != 0) {
                    try self.property_edge(entry.key, entry.value, "get ");
                    try self.property_edge(entry.key, entry.setter, "set ");
                } else {
                    try self.property_edge(entry.key, entry.value, "");
                }
            }
        }
        const class = object_layout.class_of(value);
        if ((class == .array) and array.is_dense(value)) {
            for (array.dense_elements_of(value), 0..) |element, element_index| {
                if (try self.node_for(element)) |to| {
                    self.add_edge(.element, element_index, to);
                }
            }
        }
        switch (class) {
            .boolean_wrapper, .number_wrapper, .string_wrapper, .symbol_wrapper, .bigint_wrapper => {
                try self.edge_to(.internal, "value", object_layout.layout_of(object_layout.WrapperObject, value).primitive);
            },
            .regexp => try self.edge_to(.internal, "source", object_layout.layout_of(object_layout.RegExpObject, value).source),
            .typed_array => try self.edge_to(.internal, "buffer", typed_array_object.typed_array_of(value).buffer),
            .data_view => try self.edge_to(.internal, "buffer", @import("data-view.zig").data_view_of(value).buffer),
            .map, .set => {
                const pairs = collection_table.pairs_of(collection_table.table_of(value));
                var position: usize = 0;
                var element_index: u64 = 0;
                while (position + 1 < pairs.len) : (position += 2) {
                    if (pairs[position] == value_module.empty_value) {
                        continue;
                    }
                    if (try self.node_for(pairs[position])) |to| {
                        self.add_edge(.element, element_index, to);
                    }
                    element_index += 1;
                    if (class == .map) {
                        if (try self.node_for(pairs[position + 1])) |to| {
                            self.add_edge(.element, element_index, to);
                        }
                        element_index += 1;
                    }
                }
            },
            else => {},
        }
        if (class != .proxy) {
            try self.edge_to(.property, "__proto__", layout.prototype);
        }
    }

    //
    // Walks the graph from the roots, expanding each node once.
    //
    pub fn build(self: *SnapshotBuilder) Thrown!void {
        const rt = self.rt;
        _ = self.intern("<dummy>");
        const root = self.add_node(.synthetic, self.intern(""), 0, undefined_value);
        const gc_roots = self.add_node(.synthetic, self.intern("(GC roots)"), 0, undefined_value);
        const bindings = self.add_node(.synthetic, self.intern("(Module bindings)"), 0, undefined_value);
        const global = try self.node_for(runtime_state.intrinsic(rt, .global_object));
        // The root: the GC roots and a shortcut to the global object, as V8's.
        self.nodes.items[root].first_edge = @intCast(self.edges.items.len);
        self.add_edge(.element, 1, gc_roots);
        if (global) |node| {
            self.add_edge(.shortcut, self.intern("global"), node);
        }
        self.nodes.items[root].edge_count = @as(u32, @intCast(self.edges.items.len)) - self.nodes.items[root].first_edge;
        self.nodes.items[gc_roots].first_edge = @intCast(self.edges.items.len);
        self.add_edge(.element, 1, bindings);
        if (global) |node| {
            self.add_edge(.element, 2, node);
        }
        self.nodes.items[gc_roots].edge_count = @as(u32, @intCast(self.edges.items.len)) - self.nodes.items[gc_roots].first_edge;
        self.nodes.items[bindings].first_edge = @intCast(self.edges.items.len);
        if (rt.program) |program| {
            for (program_info.globals_of(program), 0..) |word, binding_index| {
                if (word == value_module.empty_value) {
                    continue;
                }
                if (try self.node_for(word)) |to| {
                    self.add_edge(.element, binding_index + 1, to);
                }
            }
        }
        self.nodes.items[bindings].edge_count = @as(u32, @intCast(self.edges.items.len)) - self.nodes.items[bindings].first_edge;
        // Expanding a node adds the nodes it reaches after it, so this walks them all.
        var index: u32 = 3;
        while (index < self.nodes.items.len) : (index += 1) {
            try self.expand(index);
        }
    }

    //
    // Writes the snapshot's JSON, in V8's order: snapshot, nodes, edges,
    // trace_function_infos, trace_tree, samples, locations and strings. Node ids are odd
    // numbers in the order the walk found the nodes, from 1.
    //
    pub fn write(self: *SnapshotBuilder, out: *std.ArrayList(u8)) !void {
        const gpa = self.gpa;
        try out.appendSlice(gpa, "{\"snapshot\":{\"meta\":{\"node_fields\":[\"type\",\"name\",\"id\",\"self_size\",\"edge_count\",\"detachedness\"],\"node_types\":[[\"hidden\",\"array\",\"string\",\"object\",\"code\",\"closure\",\"regexp\",\"number\",\"native\",\"synthetic\",\"concatenated string\",\"sliced string\",\"symbol\",\"bigint\",\"object shape\"],\"string\",\"number\",\"number\",\"number\",\"number\"],\"edge_fields\":[\"type\",\"name_or_index\",\"to_node\"],\"edge_types\":[[\"context\",\"element\",\"property\",\"internal\",\"hidden\",\"shortcut\",\"weak\"],\"string_or_number\",\"node\"],\"trace_function_info_fields\":[\"function_id\",\"name\",\"script_name\",\"script_id\",\"line\",\"column\"],\"trace_node_fields\":[\"id\",\"function_info_index\",\"count\",\"size\",\"children\"],\"sample_fields\":[\"timestamp_us\",\"last_assigned_id\"],\"location_fields\":[\"object_index\",\"script_id\",\"line\",\"column\"]},");
        try out.print(gpa, "\"node_count\":{d},\"edge_count\":{d},\"trace_function_count\":0,\"extra_native_bytes\":0}},\n\"nodes\":[", .{ self.nodes.items.len, self.edges.items.len });
        for (self.nodes.items, 0..) |node, index| {
            if (index > 0) {
                try out.appendSlice(gpa, ",\n");
            }
            try out.print(gpa, "{d},{d},{d},{d},{d},0", .{ @intFromEnum(node.node_type), node.name, index * 2 + 1, node.self_size, node.edge_count });
        }
        try out.appendSlice(gpa, "],\n\"edges\":[");
        for (self.edges.items, 0..) |edge, index| {
            if (index > 0) {
                try out.appendSlice(gpa, ",\n");
            }
            try out.print(gpa, "{d},{d},{d}", .{ @intFromEnum(edge.edge_type), edge.name_or_index, @as(u64, edge.to) * 6 });
        }
        try out.appendSlice(gpa, "],\n\"trace_function_infos\":[],\n\"trace_tree\":[],\n\"samples\":[],\n\"locations\":[],\n\"strings\":[");
        for (self.strings.items, 0..) |text, index| {
            if (index > 0) {
                try out.appendSlice(gpa, ",\n");
            }
            try write_json_string(out, gpa, text);
        }
        try out.appendSlice(gpa, "]}");
    }
};

//
// Writes `text`, UTF-8, as a JSON string.
//
pub fn write_json_string(out: *std.ArrayList(u8), gpa: std.mem.Allocator, text: []const u8) !void {
    try out.append(gpa, '"');
    for (text) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(gpa, "\\\""),
            '\\' => try out.appendSlice(gpa, "\\\\"),
            '\n' => try out.appendSlice(gpa, "\\n"),
            '\r' => try out.appendSlice(gpa, "\\r"),
            '\t' => try out.appendSlice(gpa, "\\t"),
            0...8, 11, 12, 14...31 => try out.print(gpa, "\\u{x:0>4}", .{byte}),
            else => try out.append(gpa, byte),
        }
    }
    try out.append(gpa, '"');
}

//
// Returns the name V8 gives an object's node: the name of the constructor found as an own
// data property of the object or a prototype, read without running a getter or a trap, or
// "Object".
//
pub fn constructor_name(rt: *Runtime, value: Value) Value {
    var current = value;
    var depth: u32 = 0;
    while (value_module.is_object(current) and depth < 1000) : (depth += 1) {
        if (object_layout.class_of(current) == .proxy) {
            break;
        }
        var descriptor: object.PropertyDescriptor = .{};
        if (object.ordinary_get_own_property(rt, current, runtime_state.name_value(rt, .constructor), &descriptor)) {
            if (object.is_data_descriptor(&descriptor) and value_module.is_object(descriptor.value)) {
                var name_descriptor: object.PropertyDescriptor = .{};
                if (object.ordinary_get_own_property(rt, descriptor.value, runtime_state.name_value(rt, .name), &name_descriptor) and
                    value_module.is_string(name_descriptor.value) and string.length_of(name_descriptor.value) > 0)
                {
                    return name_descriptor.value;
                }
            }
            break;
        }
        current = object_layout.object_of(current).prototype;
    }
    return node_shared.text_value(rt, "Object");
}

//
// Takes a heap snapshot: collects garbage first, as V8 does, then gives the JSON text in
// system memory, which the caller frees.
//
pub fn heap_snapshot_text(rt: *Runtime) Thrown![]u8 {
    gc.collect_garbage(rt);
    const gpa = runtime_state.system_allocator(rt);
    var builder: SnapshotBuilder = .{ .rt = rt, .gpa = gpa };
    defer builder.deinit();
    try builder.build();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    builder.write(&out) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    return out.toOwnedSlice(gpa) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// writeHeapSnapshot(filename, options): checks filename with getValidatedPath when given and
// options with getHeapSnapshotOptions, writes the snapshot to the file, and gives its
// name: the path given, or node's DiagnosticFilename in the current directory,
// Heap.<date>.<time>.<pid>.<thread>.<sequence>.heapsnapshot, from local time.
//
pub fn write_heap_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    var filename = argument(call, 0);
    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(gpa);
    if (filename != undefined_value) {
        try node_globals_process.validated_path_bytes(rt, state, filename, &path);
        if (!value_module.is_string(filename) and !node_globals_process.is_uint8_array_value(filename)) {
            filename = string.string_from_wtf8(rt, path.items);
        }
    }
    try check_heap_snapshot_options(rt, state, argument(call, 1));
    if (filename == undefined_value) {
        const sequence = value_module.to_number_unchecked(try node_shared.state_get(rt, state, "diagnosticSequence")) + 1;
        node_shared.state_set(rt, state, "diagnosticSequence", as_number(sequence));
        const now = @as(f64, @floatFromInt(platform_module.wall_clock_nanoseconds(&rt.platform) / std.time.ns_per_ms));
        const local = date_module.local_time(rt, now);
        const fields = date_module.fields_of(local);
        path.print(gpa, "Heap.{d:0>4}{d:0>2}{d:0>2}.{d:0>2}{d:0>2}{d:0>2}.{d}.0.{d:0>3}.heapsnapshot", .{
            @as(u64, @intFromFloat(fields.values[0])), @as(u64, @intFromFloat(fields.values[1] + 1)), @as(u64, @intFromFloat(fields.values[2])),
            @as(u64, @intFromFloat(fields.values[3])), @as(u64, @intFromFloat(fields.values[4])),     @as(u64, @intFromFloat(fields.values[5])),
            platform_module.process_id(&rt.platform), @as(u64, @intFromFloat(sequence)),
        }) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        filename = string.string_from_latin1(rt, path.items);
    }
    const text = try heap_snapshot_text(rt);
    defer gpa.free(text);
    const path_text = string.string_from_wtf8(rt, path.items);
    const flags = platform_module.file_open_write | platform_module.file_open_create | platform_module.file_open_truncate;
    const fd = try node_fs.open_file(rt, path.items, flags, 0o666, "open", path_text);
    defer node_fs.close_quietly(rt, fd);
    _ = try node_fs.write_all(rt, fd, text, -1, path_text);
    return node_shared.finish_construct(made, filename);
}

//
// getHeapSnapshot(options): checks options with getHeapSnapshotOptions and gives a
// HeapSnapshotStream, a Readable of the snapshot's JSON.
//
pub fn get_heap_snapshot(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = try node_shared.begin_construct(rt, call);
    const state = node_shared.state_of(call);
    try check_heap_snapshot_options(rt, state, argument(call, 0));
    const text = try heap_snapshot_text(rt);
    defer runtime_state.system_allocator(rt).free(text);
    const stream_class = try node_shared.state_get(rt, state, "HeapSnapshotStream");
    const handle = try buffer_module_of_bytes(rt, text);
    const stream = try function.construct(rt, stream_class, &.{handle}, stream_class);
    return node_shared.finish_construct(made, stream);
}

//
// Copies bytes into a new ArrayBuffer, which stands in for node's heap snapshot stream
// handle.
//
pub fn buffer_module_of_bytes(rt: *Runtime, bytes: []const u8) Thrown!Value {
    const typed_array_buffer = @import("../typed-array-buffer.zig");
    const made = try typed_array_buffer.create_buffer(rt, runtime_state.intrinsic(rt, .array_buffer_prototype), bytes.len, bytes.len, 0);
    @memcpy(typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(made)), bytes);
    return made;
}

//
// The size of each chunk a HeapSnapshotStream pushes, as node's stream handle reads them.
//
pub const snapshot_chunk_size: u64 = 64 * 1024;

//
// Makes the HeapSnapshotStream class of lib/internal/heap_utils.js: `class
// HeapSnapshotStream extends Readable`, with _read and _destroy on its prototype.
//
pub fn make_heap_snapshot_stream(rt: *Runtime, state: Value, readable: Value) Thrown!Value {
    node_shared.state_set(rt, state, "snapshotHandles", try node_shared.make_weak_map(rt));
    const parent_prototype = try node_shared.property(rt, readable, "prototype");
    const prototype = object.create_object(rt, parent_prototype);
    const made = node_shared.create_class(rt, heap_snapshot_stream_body, "HeapSnapshotStream", 1, prototype, readable, state);
    _ = node_shared.define_method_on(rt, prototype, "_read", heap_snapshot_stream_read, 0, state, false);
    _ = node_shared.define_method_on(rt, prototype, "_destroy", heap_snapshot_stream_destroy, 2, state, false);
    return made;
}

//
// The HeapSnapshotStream constructor: super({ autoDestroy: true }), keeping the handle.
//
pub fn heap_snapshot_stream_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try node_shared.require_new(rt, call, "HeapSnapshotStream");
    const state = node_shared.state_of(call);
    const readable = try node_shared.state_get(rt, state, "Readable");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "autoDestroy", value_module.true_value);
    const this = try function.construct(rt, readable, &.{options}, call.new_target);
    const handles = try node_shared.state_get(rt, state, "snapshotHandles");
    _ = try node_shared.call_weak_map(rt, handles, "set", &.{ this, argument(call, 0) });
    return this;
}

//
// HeapSnapshotStream.prototype._read(): while the handle is held, pushes the snapshot in
// chunks, each a Buffer, then the end, and lets go of the handle, as node's handle does
// once it has read the whole snapshot.
//
pub fn heap_snapshot_stream_read(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handles = try node_shared.state_get(rt, state, "snapshotHandles");
    const handle = try node_shared.call_weak_map(rt, handles, "get", &.{call.this});
    if (handle == undefined_value) {
        return undefined_value;
    }
    _ = try node_shared.call_weak_map(rt, handles, "delete", &.{call.this});
    const typed_array_buffer = @import("../typed-array-buffer.zig");
    const length = typed_array_buffer.buffer_of(handle).byte_length;
    const fast_buffer = try node_shared.state_get(rt, state, "FastBuffer");
    var offset: u64 = 0;
    while (offset < length) : (offset += snapshot_chunk_size) {
        const size = @min(snapshot_chunk_size, length - offset);
        const chunk = try function.construct(rt, fast_buffer, &.{ handle, as_number(@floatFromInt(offset)), as_number(@floatFromInt(size)) }, fast_buffer);
        _ = try node_shared.call_method(rt, call.this, "push", &.{chunk});
    }
    _ = try node_shared.call_method(rt, call.this, "push", &.{value_module.null_value});
    return undefined_value;
}

//
// HeapSnapshotStream.prototype._destroy(err, callback): lets go of the handle and calls
// callback(err).
//
pub fn heap_snapshot_stream_destroy(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const handles = try node_shared.state_get(rt, state, "snapshotHandles");
    _ = try node_shared.call_weak_map(rt, handles, "delete", &.{call.this});
    _ = try function.call(rt, argument(call, 1), undefined_value, &.{argument(call, 0)});
    return undefined_value;
}

test {
    _ = @import("node-v8.test.zig");
}

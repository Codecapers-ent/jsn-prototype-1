//
// The one place the realm's built-ins are installed: install_builtins calls every built-in
// area's install function in an order where each area finds the intrinsics it builds on.
//
// To add a built-in area (Map and Set, JSON, Math, String methods, ...):
//
//   1. Write src/runtime/builtins/<area>.zig with `pub fn install(rt: *Runtime) void`. Make its
//      functions with define.zig (define_method, define_getter, create_constructor, ...), whose
//      native bodies take a NativeCall and return Thrown!Value, so a throw is a Zig error.
//   2. Add the intrinsics other code needs from it (its prototype, its constructor) to
//      runtime_state.Intrinsic and store them with define.set_intrinsic.
//   3. Put its global names on the global object with global_object.define_global.
//   4. Add its entry to `installers` below, after the areas whose intrinsics it uses (everything
//      needs the fundamental objects; constructors need Function.prototype; iterators need
//      %IteratorPrototype%), with its global names in `globals` and the areas that put
//      properties on its objects in `requires`, and give its intrinsics their area in
//      runtime_state.area_of. registry.test.zig prints what is missing.
//   5. Give it a <area>.test.zig that calls each native body through the realm a test runtime
//      builds.
//
// An object class of its own (a Map's entries, a Date's time) goes in
// object_layout.ObjectClass with its layout struct; only words that are values, raw heap
// pointers or integers, so the collector needs no new tracing.
//

const std = @import("std");
const builtin = @import("builtin");
const array_builtins = @import("array.zig");
const console_builtins = @import("console.zig");
const error_builtins = @import("error.zig");
const function_builtins = @import("function.zig");
const fundamental = @import("fundamental.zig");
const global_object = @import("global-object.zig");
const iterator_builtins = @import("iterator.zig");
const object_builtins = @import("object.zig");
const primitive_builtins = @import("primitive.zig");
const promise_builtins = @import("promise.zig");
const json_builtins = @import("json.zig");
const math_builtins = @import("math.zig");
const collections_builtins = @import("collections.zig");
const regexp_builtins = @import("regexp.zig");
const date_builtins = @import("date.zig");
const proxy_reflect_builtins = @import("proxy-reflect.zig");
const typed_arrays_builtins = @import("typed-arrays.zig");
const typed_array_methods_builtins = @import("typed-array-methods.zig");
const data_view_builtins = @import("data-view.zig");
const disposable_stack_builtins = @import("disposable-stack.zig");
const intl_builtins = @import("intl.zig");
const temporal_builtins = @import("temporal.zig");
const atomics_builtins = @import("atomics.zig");
const string_methods_builtins = @import("string-methods.zig");
const number_methods_builtins = @import("number-methods.zig");
const bigint_methods_builtins = @import("bigint-methods.zig");
const global_functions_builtins = @import("global-functions.zig");
const eval_builtins = @import("eval.zig");
const runtime_state = @import("../runtime-state.zig");
const symbol_builtins = @import("symbol.zig");
const timer_builtins = @import("timer.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Area = runtime_state.Area;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// One built-in area and its install function.
//
pub const Installer = struct {
    //
    // The area.
    //
    area: Area,

    //
    // Makes the area's intrinsics and puts its names on the global object.
    //
    install: *const fn (rt: *Runtime) void,

    //
    // The areas that put properties on the objects this area makes, which the linker keeps
    // whenever it keeps this area. registry.test.zig checks the list.
    //
    requires: []const Area = &.{},

    //
    // The global names whose values this area makes, each exported as jsn_global_ and the
    // name, so a program that names one keeps the area. registry.test.zig checks the list.
    //
    globals: []const []const u8 = &.{},
};

//
// The area whose installers entry lists the global name `name`, or null.
//
pub fn area_of_global(name: []const u8) ?Area {
    for (installers) |entry| {
        for (entry.globals) |listed| {
            if (std.mem.eql(u8, listed, name)) return entry.area;
        }
    }
    return null;
}

//
// Every area, in dependency order: each area finds the intrinsics it builds on made by an area
// before it.
//
pub const installers = [_]Installer{
    .{ .area = .fundamental, .install = &fundamental.install, .requires = &.{ .function, .object }, .globals = &.{ "global", "globalThis" } },
    .{ .area = .object, .install = &object_builtins.install, .globals = &.{ "Object" } },
    .{ .area = .function, .install = &function_builtins.install, .globals = &.{ "Function" } },
    .{ .area = .symbol, .install = &symbol_builtins.install, .globals = &.{ "Symbol" } },
    .{ .area = .@"error", .install = &error_builtins.install, .globals = &.{ "Error", "EvalError", "RangeError", "ReferenceError", "SuppressedError", "SyntaxError", "TypeError", "URIError" } },
    .{ .area = .aggregate_error, .install = &error_builtins.install_aggregate_error, .globals = &.{ "AggregateError" } },
    .{ .area = .iterator, .install = &iterator_builtins.install, .requires = &.{ .disposable_stack }, .globals = &.{ "Iterator" } },
    .{ .area = .array, .install = &array_builtins.install, .globals = &.{ "Array" } },
    .{ .area = .disposable_stack, .install = &disposable_stack_builtins.install, .globals = &.{ "AsyncDisposableStack", "DisposableStack" } },
    .{ .area = .primitive, .install = &primitive_builtins.install, .requires = &.{ .bigint_methods, .number_methods, .string_methods }, .globals = &.{ "BigInt", "Boolean", "Number", "String" } },
    .{ .area = .promise, .install = &promise_builtins.install, .globals = &.{ "Promise" } },
    .{ .area = .timer, .install = &timer_builtins.install, .globals = &.{ "clearImmediate", "clearInterval", "clearTimeout", "queueMicrotask", "setImmediate", "setInterval", "setTimeout" } },
    .{ .area = .json, .install = &json_builtins.install, .globals = &.{ "JSON" } },
    .{ .area = .math, .install = &math_builtins.install, .globals = &.{ "Math" } },
    .{ .area = .collections, .install = &collections_builtins.install, .globals = &.{ "FinalizationRegistry", "Map", "Set", "WeakMap", "WeakRef", "WeakSet" } },
    .{ .area = .regexp, .install = &regexp_builtins.install, .globals = &.{ "RegExp" } },
    .{ .area = .date, .install = &date_builtins.install, .globals = &.{ "Date" } },
    .{ .area = .proxy_reflect, .install = &proxy_reflect_builtins.install, .globals = &.{ "Proxy", "Reflect" } },
    .{ .area = .typed_arrays, .install = &typed_arrays_builtins.install, .requires = &.{ .typed_array_methods }, .globals = &.{ "ArrayBuffer", "BigInt64Array", "BigUint64Array", "Float16Array", "Float32Array", "Float64Array", "Int16Array", "Int32Array", "Int8Array", "SharedArrayBuffer", "Uint16Array", "Uint32Array", "Uint8Array", "Uint8ClampedArray" } },
    .{ .area = .typed_array_methods, .install = &typed_array_methods_builtins.install },
    .{ .area = .data_view, .install = &data_view_builtins.install, .globals = &.{ "DataView" } },
    .{ .area = .atomics, .install = &atomics_builtins.install, .globals = &.{ "Atomics" } },
    .{ .area = .string_methods, .install = &string_methods_builtins.install },
    .{ .area = .number_methods, .install = &number_methods_builtins.install },
    .{ .area = .bigint_methods, .install = &bigint_methods_builtins.install },
    .{ .area = .global_functions, .install = &global_functions_builtins.install, .globals = &.{ "decodeURI", "decodeURIComponent", "encodeURI", "encodeURIComponent", "escape", "isFinite", "isNaN", "parseFloat", "parseInt", "unescape" } },
    .{ .area = .eval, .install = &eval_builtins.install, .globals = &.{ "eval" } },
    .{ .area = .intl, .install = &intl_builtins.install, .globals = &.{ "Intl" } },
    .{ .area = .temporal, .install = &temporal_builtins.install, .globals = &.{ "Temporal" } },
    .{ .area = .console, .install = &console_builtins.install, .globals = &.{ "console" } },
    .{ .area = .global_object, .install = &global_object.install, .globals = &.{ "Infinity", "NaN", "undefined" } },
};

//
// For each area, its marker under the name jsn_area_ and the area's name, which the empty
// relocations of runtime_state.keep_area name, and under jsn_global_ and each name in its
// `globals`; and jsn_area_all, a table that refers to every marker, which
// runtime_state.intrinsic_of names (docs/tree-shaking.md).
//
comptime {
    for (installers) |entry| {
        @export(&marker_of(entry).references, .{ .name = runtime_state.area_symbol_prefix ++ @tagName(entry.area) });
        for (entry.globals) |name| {
            @export(&marker_of(entry).references, .{ .name = runtime_state.global_symbol_prefix ++ name });
        }
    }
    @export(&all_markers, .{ .name = runtime_state.all_areas_symbol });
}

//
// The marker of `entry`: data that refers to the area's install function and to the markers of
// the areas it requires, so the linker keeps all of them wherever it keeps a reference to the
// marker. Nothing reads it. It is data, not a function that calls the install function, which
// the compiler could inline, leaving the install function itself unreferenced.
//
fn marker_of(comptime entry: Installer) type {
    return struct {
        const references: [1 + entry.requires.len]*const anyopaque = blk: {
            var result: [1 + entry.requires.len]*const anyopaque = undefined;
            result[0] = @ptrCast(entry.install);
            for (entry.requires, 1..) |required, index| {
                result[index] = @ptrCast(&marker_of(installer_of(required)).references);
            }
            break :blk result;
        };
    };
}

//
// The installers entry of `area`.
//
fn installer_of(comptime area: Area) Installer {
    for (installers) |entry| {
        if (entry.area == area) return entry;
    }
    unreachable;
}

//
// The marker of every area, the table jsn_area_all names.
//
const all_markers: [installers.len]*const anyopaque = blk: {
    var result: [installers.len]*const anyopaque = undefined;
    for (installers, 0..) |entry, index| result[index] = @ptrCast(&marker_of(entry).references);
    break :blk result;
};

//
// The install functions startup runs, in the runtime package: a table in a section whose name
// holds `.jsn_weak.`, so its references keep nothing, and each entry is zero when the linker left
// the area out (src/pack-runtime.zig, runtime-shake.zig). Elsewhere the table is every area's.
//
var kept_installers: [installers.len]?*const fn (rt: *Runtime) void linksection(kept_installers_section) = blk: {
    var result: [installers.len]?*const fn (rt: *Runtime) void = undefined;
    for (installers, 0..) |entry, index| result[index] = entry.install;
    break :blk result;
};

//
// The section of kept_installers: one whose references keep nothing in the runtime package, or
// the default data section elsewhere.
//
const kept_installers_section = if (builtin.os.tag == .freestanding) ".data.rel.ro.jsn_weak.installers" else switch (builtin.object_format) {
    .macho => "__DATA,__const",
    .coff => ".rdata",
    else => ".data.rel.ro",
};

//
// The area install_builtins is installing, for registry.test.zig, which checks which area makes
// each intrinsic, or null.
//
pub var installing: ?Area = null;

//
// The area that made each intrinsic, as set_intrinsic records it in a unit test.
//
pub var made_by: [@typeInfo(runtime_state.Intrinsic).@"enum".fields.len]?Area = @splat(null);

//
// The number of areas.
//
const area_count = @typeInfo(Area).@"enum".fields.len;

//
// In a unit test, whether an area put a property on an object another area made, by the area
// that made the object and then the area that put the property there: keeping the first area
// must keep the second, or the object would lack the property.
//
pub var crossings: [area_count][area_count]bool = @splat(@splat(false));

//
// A global name an area put on the global object, as a unit test records it.
//
pub const DefinedGlobal = struct {
    //
    // The name's bytes, of which `length` are used.
    //
    bytes: [64]u8,

    //
    // The number of bytes of the name.
    //
    length: usize,

    //
    // The area whose code makes the name's value.
    //
    area: Area,
};

//
// The global names the areas put on the global object in a unit test, of which
// defined_global_count are used.
//
pub var defined_globals: [256]DefinedGlobal = undefined;

//
// The number of defined_globals used.
//
pub var defined_global_count: usize = 0;

//
// Records, in a unit test while install_builtins runs, the area that puts the property `key` on
// `target`, so registry.test.zig can check the requires and globals of `installers`.
//
pub fn note_definition(rt: *Runtime, target: Value, key: Value, value: Value) void {
    comptime assert(builtin.is_test);
    const area = installing orelse return;
    const global = rt.intrinsics[@intFromEnum(runtime_state.Intrinsic.global_object)];
    if (target == global and value_module.is_string(key)) {
        const string = @import("../string.zig");
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(std.testing.allocator);
        string.append_utf8(rt, &text, std.testing.allocator, key, false) catch return;
        assert(text.items.len <= 64);
        assert(defined_global_count < defined_globals.len);
        var entry: DefinedGlobal = .{ .bytes = undefined, .length = text.items.len, .area = intrinsic_area(rt, value) orelse area };
        @memcpy(entry.bytes[0..text.items.len], text.items);
        defined_globals[defined_global_count] = entry;
        defined_global_count += 1;
        return;
    }
    const owner = intrinsic_area(rt, target) orelse return;
    if (owner != area) crossings[@intFromEnum(owner)][@intFromEnum(area)] = true;
}

//
// The area that made `value` when it is an intrinsic, or null.
//
fn intrinsic_area(rt: *Runtime, value: Value) ?Area {
    for (rt.intrinsics, 0..) |intrinsic, index| {
        if (intrinsic == value and value_module.is_object(value)) return made_by[index];
    }
    return null;
}

//
// Installs every built-in area the executable holds, in dependency order. create_runtime calls
// it once the heap, the common names and the well-known symbols exist. The table is read through
// a volatile pointer, so the compiler cannot call the install functions directly, which would
// keep every area.
//
pub fn install_builtins(rt: *Runtime) void {
    assert(value_module.is_string(runtime_state.name_value(rt, .length)));
    // Every program needs the fundamental objects and the global object's own names.
    runtime_state.keep_area(.fundamental);
    runtime_state.keep_area(.global_object);
    if (builtin.is_test) defined_global_count = 0;
    const table: *const volatile [installers.len]?*const fn (rt: *Runtime) void = &kept_installers;
    for (installers, 0..) |entry, index| {
        const install = table[index] orelse continue;
        if (builtin.is_test) installing = entry.area;
        install(rt);
    }
    if (builtin.is_test) installing = null;
    for (rt.intrinsics) |intrinsic| {
        assert(value_module.is_object(intrinsic) or intrinsic == value_module.undefined_value);
    }
}

test {
    _ = @import("registry.test.zig");
}

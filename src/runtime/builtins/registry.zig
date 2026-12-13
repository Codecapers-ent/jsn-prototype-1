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
//   4. Call its install function below, after the areas whose intrinsics it uses (everything
//      needs the fundamental objects; constructors need Function.prototype; iterators need
//      %IteratorPrototype%).
//   5. Give it a <area>.test.zig that calls each native body through the realm a test runtime
//      builds.
//
// An object class of its own (a Map's entries, a Date's time) goes in
// object_layout.ObjectClass with its layout struct; only words that are values, raw heap
// pointers or integers, so the collector needs no new tracing.
//

const std = @import("std");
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
const runtime_state = @import("../runtime-state.zig");
const symbol_builtins = @import("symbol.zig");
const timer_builtins = @import("timer.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;

//
// Installs every built-in of the realm, in dependency order. create_runtime calls it once the
// heap, the common names and the well-known symbols exist.
//
pub fn install_builtins(rt: *Runtime) void {
    assert(value_module.is_string(runtime_state.name_value(rt, .length)));
    fundamental.install(rt);
    object_builtins.install(rt);
    function_builtins.install(rt);
    symbol_builtins.install(rt);
    error_builtins.install(rt);
    iterator_builtins.install(rt);
    array_builtins.install(rt);
    primitive_builtins.install(rt);
    promise_builtins.install(rt);
    timer_builtins.install(rt);
    console_builtins.install(rt);
    global_object.install(rt);
    for (rt.intrinsics) |intrinsic| {
        assert(value_module.is_object(intrinsic));
    }
}

test {
    _ = @import("registry.test.zig");
}

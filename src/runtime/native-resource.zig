//
// Native resources: memory a built-in keeps outside the heap for a JavaScript object, such as a
// hash's state or an HTTP parser, held by a NativeResourceObject. A built-in makes one with
// create, keeps the object in a hidden record of the JavaScript object it serves, reads the
// memory with get and may give it back early with release, as when a hash is digested. Whatever
// it does not release, the collector releases when the object dies, and the runtime when it is
// destroyed, so a program that drops the object without finishing with it leaves nothing behind.
//

const std = @import("std");
const object = @import("object.zig");
const object_layout = @import("object-layout.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const NativeResourceObject = object_layout.NativeResourceObject;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Makes a native resource that holds a copy of `held` in memory from the runtime's own
// allocator. When the resource is released, a `T` with a `release_native(*T, *Runtime)` method
// has it called first, to give back what it holds itself, and then its memory is freed.
//
pub fn create(rt: *Runtime, comptime T: type, held: T) Value {
    const gpa = runtime_state.system_allocator(rt);
    const made = gpa.create(T) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    made.* = held;
    const resource = object.allocate_object(rt, NativeResourceObject, .native_resource, value_module.null_value);
    resource.pointer = @intFromPtr(made);
    resource.release = @intFromPtr(&release_typed(T));
    const value = object_layout.value_of_object(&resource.object);
    assert(is_native_resource(value));
    return value;
}

//
// Returns the function that releases a `T` made by create: its release_native method, when it
// has one, then its memory.
//
pub fn release_typed(comptime T: type) fn (*Runtime, u64) void {
    return struct {
        //
        // Gives back the `T` at `pointer`.
        //
        fn release(rt: *Runtime, pointer: u64) void {
            const held: *T = @ptrFromInt(pointer);
            if (comptime has_release_native(T)) {
                held.release_native(rt);
            }
            runtime_state.system_allocator(rt).destroy(held);
        }
    }.release;
}

//
// Returns whether `T` is a type with a release_native method to call before its memory is freed.
//
pub fn has_release_native(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"enum", .@"union", .@"opaque" => @hasDecl(T, "release_native"),
        else => false,
    };
}

//
// Returns whether `value` is a native resource.
//
pub fn is_native_resource(value: Value) bool {
    return object_layout.is_class(value, .native_resource);
}

//
// Returns the `T` the native resource `value` holds, or null once it was released or when
// `value` is not a native resource.
//
pub fn get(comptime T: type, value: Value) ?*T {
    if (!is_native_resource(value)) {
        return null;
    }
    const resource = object_layout.layout_of(NativeResourceObject, value);
    if (resource.pointer == 0) {
        return null;
    }
    assert(resource.release == @intFromPtr(&release_typed(T)));
    return @ptrFromInt(resource.pointer);
}

//
// Gives back the memory of the native resource `value` now, as the collector would. Releasing it
// again, or releasing a value that is not a native resource, does nothing.
//
pub fn release(rt: *Runtime, value: Value) void {
    if (!is_native_resource(value)) {
        return;
    }
    const resource = object_layout.layout_of(NativeResourceObject, value);
    if (resource.pointer == 0) {
        return;
    }
    const release_function: *const fn (*Runtime, u64) void = @ptrFromInt(resource.release);
    const pointer = resource.pointer;
    resource.pointer = 0;
    release_function(rt, pointer);
    assert(resource.pointer == 0);
}

test {
    _ = @import("native-resource.test.zig");
}

//
// Built-in area: node-native. The native helpers the built-in Node.js modules share: the
// current directory and the platform name for the process global and node:path, and the kind
// names node:util's types functions tell objects apart by. Every built-in module is native
// Zig and calls these directly. docs/node-modules.md explains how the built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function_info = @import("../function-info.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_buffer = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Returns node's name for an operating system, as process.platform gives it.
//
pub fn platform_name(os: platform_module.Os) []const u8 {
    return switch (os) {
        .linux => "linux",
        .macos => "darwin",
        .windows => "win32",
    };
}

//
// Returns the absolute path of the current directory, as process.cwd gives it. When the system
// cannot give it, such as when the directory was removed, it throws node's error for that.
//
pub fn cwd(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [4096]u8 = undefined;
    const path = platform_module.current_directory(&rt.platform, &buffer) orelse {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "ENOENT: no such file or directory, uv_cwd");
        return errors.throw_built(rt, .@"error", &message);
    };
    assert(path.len > 0);
    return string.string_from_wtf8(rt, path);
}

//
// Returns the kind name of an object, as node:util's types functions read it: the object's
// class as object-layout.zig names it, such as "map" or "promise", "shared_array_buffer" for
// a SharedArrayBuffer, and for a function the kind its code is.
//
pub fn tag_of_object(value: Value) []const u8 {
    const class = object_layout.class_of(value);
    switch (class) {
        .function => {
            const layout = object_layout.layout_of(object_layout.FunctionObject, value);
            if (layout.info == 0) {
                return "function";
            }
            return tag_of_function_kind(function_info.kind_of(@ptrFromInt(layout.info)));
        },
        .array_buffer => {
            if (typed_array_buffer.is_shared(typed_array_buffer.buffer_of(value))) {
                return "shared_array_buffer";
            }
            return "array_buffer";
        },
        else => return @tagName(class),
    }
}

//
// Returns the kind name of a function of a kind.
//
pub fn tag_of_function_kind(kind: function_info.FunctionKind) []const u8 {
    if (function_info.is_generator_kind(kind)) {
        return "generator_function";
    }
    if (function_info.is_async_generator_kind(kind)) {
        return "async_generator_function";
    }
    if (function_info.is_async_kind(kind)) {
        return "async_function";
    }
    return "function";
}

test {
    _ = @import("node-native.test.zig");
}

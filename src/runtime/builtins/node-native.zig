//
// Built-in area: node-native. The native functions jsn's built-in Node.js modules call, such as
// the current directory for path.resolve. They sit on one object that only a built-in module
// can reach, as `import.meta.jsn`: module-records.zig adds it to the import.meta object of every
// module whose path starts with `node:`, and a program's own modules never have one. Each
// built-in module is JavaScript in src/node, so these functions are only what JavaScript cannot
// do itself. docs/node-modules.md explains how the built-in modules work.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Makes the object of native functions a built-in module reads as `import.meta.jsn`: a null
// prototype, its functions, and `platform`, the operating system as node's process.platform
// names it.
//
pub fn create_native_object(rt: *Runtime) Value {
    const native = object.create_object(rt, value_module.null_value);
    _ = define.define_method(rt, native, "cwd", cwd, 0);
    const platform_text = string.string_from_latin1(rt, platform_name(rt.platform.os));
    object.add_property(
        rt,
        native,
        define.key_of(rt, "platform"),
        platform_text,
        value_module.undefined_value,
        property_table.attribute.default_data,
    );
    assert(value_module.is_object(native));
    return native;
}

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
// cwd(): the absolute path of the current directory, as process.cwd gives it. When the system
// cannot give it, such as when the directory was removed, it throws node's error for that.
//
pub fn cwd(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    var buffer: [4096]u8 = undefined;
    const path = platform_module.current_directory(&rt.platform, &buffer) orelse {
        var message: errors.MessageText = .empty;
        errors.append_text(rt, &message, "ENOENT: no such file or directory, uv_cwd");
        return errors.throw_built(rt, .@"error", &message);
    };
    assert(path.len > 0);
    return string.string_from_wtf8(rt, path);
}

test {
    _ = @import("node-native.test.zig");
}

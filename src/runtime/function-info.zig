//
// Reads the FunctionInfo records lowering writes into read-only data, one per compiled function:
// its code address, kind, flags, expected argument count, module and name. jsn_function_create,
// jsn_class_create and module startup read them to build function objects and call module code.
//

const std = @import("std");
const runtime_state = @import("runtime-state.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;

//
// What kind of function a compiled function is, which decides whether it can be constructed,
// how it binds `this` and whether it runs on a coroutine.
//
pub const FunctionKind = enum(u32) {
    normal = 0,
    arrow = 1,
    method = 2,
    getter = 3,
    setter = 4,
    generator = 5,
    async_function = 6,
    async_generator = 7,
    async_arrow = 8,
    base_class_constructor = 9,
    derived_class_constructor = 10,
    class_field_initializer = 11,
    generator_method = 12,
    async_method = 13,
    async_generator_method = 14,
    module_body = 15,
    async_module_body = 16,
};

//
// The flag bits of a FunctionInfo.
//
pub const flag_strict: u32 = 1 << 0;
pub const flag_simple_parameters: u32 = 1 << 1;
pub const flag_uses_arguments: u32 = 1 << 2;

//
// The fixed part of a FunctionInfo record. The name's WTF-8 bytes follow it, padded to 8 bytes.
//
pub const FunctionInfo = extern struct {
    //
    // The address of the function's machine code, which the linker fills in.
    //
    code_address: u64,

    //
    // A FunctionKind.
    //
    kind: u32,

    //
    // The flag bits above.
    //
    flags: u32,

    //
    // The function's `length`: its expected argument count.
    //
    length: u32,

    //
    // The byte length of the name that follows.
    //
    name_length: u32,

    //
    // The index of the module the function is in, in the program's module list.
    //
    module_index: u64,

    //
    // The address of the module's source text, which the linker fills in, or 0 when the record
    // carries no source text.
    //
    source_address: u64,

    //
    // The byte offset of the function's source text in the module's source text.
    //
    source_start: u32,

    //
    // The byte length of the function's source text, which Function.prototype.toString returns.
    //
    source_length: u32,
};

comptime {
    assert(@sizeOf(FunctionInfo) == 48);
    assert(@offsetOf(FunctionInfo, "code_address") == 0);
    assert(@offsetOf(FunctionInfo, "module_index") == 24);
    assert(@offsetOf(FunctionInfo, "source_address") == 32);
    assert(@offsetOf(FunctionInfo, "source_start") == 40);
    assert(@offsetOf(FunctionInfo, "source_length") == 44);
}

//
// The signature of every compiled JavaScript function and every native built-in function: the
// runtime, the function object called, `this`, the argument count, the arguments and
// `new.target`. It returns the result, or the exception marker with the thrown value pending.
//
pub const CompiledFunction = *const fn (
    runtime: *Runtime,
    callee: u64,
    this: u64,
    argument_count: u64,
    arguments: [*]const u64,
    new_target: u64,
) callconv(.c) u64;

//
// Returns the kind of a function from its record.
//
pub fn kind_of(info: *const FunctionInfo) FunctionKind {
    assert(info.kind <= @intFromEnum(FunctionKind.async_module_body));
    return @enumFromInt(info.kind);
}

//
// Returns the WTF-8 bytes of a function's name, which follow its record.
//
pub fn name_of(info: *const FunctionInfo) []const u8 {
    const bytes: [*]const u8 = @ptrCast(info);
    const name = bytes[@sizeOf(FunctionInfo)..][0..info.name_length];
    assert(name.len == info.name_length);
    return name;
}

//
// Returns the exact source text of a function or class from its record, the WTF-8 bytes
// Function.prototype.toString returns, or null when the record carries none.
//
pub fn source_of(info: *const FunctionInfo) ?[]const u8 {
    if (info.source_address == 0) {
        return null;
    }
    const module_source: [*]const u8 = @ptrFromInt(info.source_address);
    const source = module_source[info.source_start..][0..info.source_length];
    assert(source.len == info.source_length);
    return source;
}

//
// Returns the machine code of a function from its record.
//
pub fn code_of(info: *const FunctionInfo) CompiledFunction {
    assert(info.code_address != 0);
    return @ptrFromInt(info.code_address);
}

//
// Returns whether functions of a kind can be called with `new`.
//
pub fn is_constructor_kind(kind: FunctionKind) bool {
    switch (kind) {
        .normal, .base_class_constructor, .derived_class_constructor => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Returns whether functions of a kind take `this` from the enclosing function instead of the
// call.
//
pub fn is_arrow_kind(kind: FunctionKind) bool {
    return kind == .arrow or kind == .async_arrow;
}

//
// Returns whether a kind is a generator function of any form, whose call makes a generator
// object.
//
pub fn is_generator_kind(kind: FunctionKind) bool {
    switch (kind) {
        .generator, .generator_method => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Returns whether a kind is an async generator of any form.
//
pub fn is_async_generator_kind(kind: FunctionKind) bool {
    return kind == .async_generator or kind == .async_generator_method;
}

//
// Returns whether a kind is an async function of any form (not an async generator), whose call
// returns a promise. An async module body runs as one.
//
pub fn is_async_kind(kind: FunctionKind) bool {
    switch (kind) {
        .async_function, .async_arrow, .async_method, .async_module_body => {
            return true;
        },
        else => {
            return false;
        },
    }
}

test {
    _ = @import("function-info.test.zig");
}

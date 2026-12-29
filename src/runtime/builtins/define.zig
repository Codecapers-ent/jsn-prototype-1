//
// Gives every built-in area the same way to make native functions and put them on objects: a
// native body is a Zig function of the runtime and one NativeCall, wrapped into a function with
// the compiled-function signature, and the define functions add methods, getters, constants and
// constructors with the attributes ECMA-262 gives built-ins (methods non-enumerable, writable and
// configurable; constants on constructors non-writable).
//

const std = @import("std");
const builtin = @import("builtin");
const function = @import("../function.zig");
const function_info = @import("../function-info.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
pub const CompiledFunction = function_info.CompiledFunction;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const errors = @import("../errors.zig");
const Value = value_module.Value;
const attribute = property_table.attribute;

//
// Whether members the linker left out are defined as ones that stop the program when read, in
// the test version of the runtime (runtime.check_left_out). Every other build, the unit tests'
// included, defines nothing in their place.
//
pub const check_left_out = if (@hasDecl(@import("root"), "check_left_out")) @import("root").check_left_out else false;

//
// One call of a native built-in: the function object called, `this`, the arguments and
// new.target (undefined for a plain call).
//
pub const NativeCall = struct {
    //
    // The function object called, whose slots hold what a native closure keeps.
    //
    callee: Value,

    //
    // The `this` value of the call.
    //
    this: Value,

    //
    // The arguments passed.
    //
    arguments: []const Value,

    //
    // new.target, undefined unless the function was called with `new`.
    //
    new_target: Value,
};

//
// The Zig function a native built-in runs.
//
pub const NativeBody = fn (rt: *Runtime, call: *const NativeCall) Thrown!Value;

//
// Returns argument `index` of a native call, or undefined when the call passed fewer.
//
pub fn argument(call: *const NativeCall, index: usize) Value {
    if (index < call.arguments.len) {
        return call.arguments[index];
    }
    return value_module.undefined_value;
}

//
// Returns the compiled-function entry of a native body: a C-convention function that gathers
// the call into a NativeCall, runs the body and turns its error into the exception marker.
//
pub fn native_code(comptime body: NativeBody) CompiledFunction {
    const Entry = struct {
        //
        // Runs `body` for one call from compiled code or the runtime.
        //
        pub fn entry(
            rt: *Runtime,
            callee: Value,
            this: Value,
            argument_count: u64,
            arguments: [*]const Value,
            new_target: Value,
        ) callconv(.c) Value {
            const call: NativeCall = .{
                .callee = callee,
                .this = this,
                .arguments = function.arguments_slice(argument_count, arguments),
                .new_target = new_target,
            };
            return runtime_state.result_of(body(rt, &call));
        }
    };
    return &Entry.entry;
}

//
// Returns the property key of an ASCII name.
//
pub fn key_of(rt: *Runtime, name: []const u8) Value {
    assert(name.len > 0);
    return object.key_from_bytes(rt, name);
}

//
// Makes a native function with a name and a length, as a plain function (no [[Construct]]).
//
pub fn create_function(rt: *Runtime, comptime body: NativeBody, name: Value, length: u32) Value {
    assert(value_module.is_string(name));
    return function.create_native_function(rt, native_code(body), name, length, .{});
}

//
// Defines a method named by ASCII text on a built-in object: a non-enumerable, writable,
// configurable data property holding a native function. Returns the function.
//
pub fn define_method(rt: *Runtime, target: Value, name: []const u8, comptime body: NativeBody, length: u32) Value {
    const key = key_of(rt, name);
    const made = create_function(rt, body, key, length);
    object.define_builtin_property(rt, target, key, made);
    return made;
}

//
// Defines a method named by ASCII text on a built-in object, as define_method does, when the
// executable holds it. In the runtime package the slot that holds its code sits in a section
// named for the method (member_slot_prefix and its name) whose references keep nothing, so the linker keeps a method only when the program or a kept part of the runtime
// names it, or names properties by keys worked out as it runs (docs/tree-shaking.md). A method
// left out is not defined, which only a lookup by its name could see.
//
pub inline fn method(
    rt: *Runtime,
    target: Value,
    comptime name: []const u8,
    comptime body: NativeBody,
    length: u32,
    comptime place: std.builtin.SourceLocation,
) void {
    const Member = member(name, body, place);
    const slot: *const volatile ?CompiledFunction = &Member.slot;
    if (slot.*) |code| {
        define_method_code(rt, target, &Member.text, code, length);
    } else if (check_left_out) {
        define_left_out(rt, target, key_of(rt, &Member.text));
    }
}

//
// Defines, in the test version of the runtime, a member the linker left out as an accessor that
// stops the program with a message that names it when the member is read or written, so a test
// run shows the reference tree shaking missed. Nothing that only lists keys sees it as missing,
// since a program that lists keys keeps every member.
//
pub fn define_left_out(rt: *Runtime, target: Value, key: Value) void {
    assert(check_left_out);
    const getter = function.create_native_function(rt, native_code(left_out_member_body), accessor_name(rt, key, "get "), 0, .{});
    const setter = function.create_native_function(rt, native_code(left_out_member_body), accessor_name(rt, key, "set "), 1, .{});
    object.define_accessor_with_attributes(rt, target, key, getter, setter, attribute.configurable);
}

//
// The getter and setter define_left_out gives: they write which member was left out and stop the
// program with exit code 70.
//
fn left_out_member_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    text.appendSlice(gpa, "jsn left out the member ") catch {};
    const name = object.get_property(rt, call.callee, key_of(rt, "name")) catch value_module.undefined_value;
    if (value_module.is_string(name)) string.append_utf8(rt, &text, gpa, name, false) catch {};
    text.appendSlice(gpa, ", which the program used: tree shaking missed a reference to it.\n") catch {};
    _ = platform_module.write_bytes(&rt.platform, .standard_error, text.items);
    platform_module.exit_process(&rt.platform, 70);
}

//
// The pieces of the method `name` with `body`, which `place`, the call of `method` that defines
// it, tells apart from other methods of that name: its slot and its name's text.
//
pub fn member(comptime name: []const u8, comptime body: NativeBody, comptime place: std.builtin.SourceLocation) type {
    return struct {
        //
        // The method's code, or null when the linker left it out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?CompiledFunction linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }))) = native_code(body);

        //
        // The method's name, in a section of its own rather than among the runtime's strings,
        // since a reference to a string of a method's name keeps the method.
        //
        pub const text: [name.len]u8 linksection(member_text_section) = name[0..name.len].*;
    };
}

//
// The code of a function named `name` with `body`, which `place` tells apart from others of that
// name, for a function that must exist whether or not anything calls it, such as one a Node.js
// module puts on its exports: the code `body` runs when the executable keeps it, which it does
// as it keeps a method (`method`), and otherwise code that throws, which nothing can call,
// since nothing names the function (docs/tree-shaking.md).
//
pub inline fn kept_code(comptime name: []const u8, comptime body: NativeBody, comptime place: std.builtin.SourceLocation) CompiledFunction {
    const Member = member(name, body, place);
    const slot: *const volatile ?CompiledFunction = &Member.slot;
    return slot.* orelse native_code(left_out_body);
}

//
// The code of `Member`, a type `member` returns, when the executable holds it, and otherwise
// null, as `method` reads it.
//
pub inline fn member_code(comptime Member: type) ?CompiledFunction {
    const slot: *const volatile ?CompiledFunction = &Member.slot;
    return slot.*;
}

//
// The code of `Member`, a type `member` returns, when the executable holds it, and otherwise
// code that throws, as kept_code gives it.
//
pub inline fn member_code_or_left_out(comptime Member: type) CompiledFunction {
    return member_code(Member) orelse native_code(left_out_body);
}

//
// The pieces of the accessor `name` with `getter` and `setter`, which `place`, the call of
// `accessor` that defines it, tells apart from other members of that name: its slot, which holds
// the getter's code and the setter's, and its name's text. The linker keeps the slot, and with
// it both functions, as it keeps a method's (`member`).
//
pub fn accessor_member(
    comptime name: []const u8,
    comptime getter: NativeBody,
    comptime setter: ?NativeBody,
    comptime place: std.builtin.SourceLocation,
) type {
    return struct {
        //
        // The getter's code and the setter's, each null when the linker left the accessor out
        // or it has no setter.
        //
        // A var, so the compiler cannot read the values it starts with in place of the slot.
        pub var slot: [2]?CompiledFunction linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }))) = .{
            native_code(getter),
            if (setter) |body| native_code(body) else null,
        };

        //
        // The accessor's name, apart from the runtime's strings, as a method's is.
        //
        pub const text: [name.len]u8 linksection(member_text_section) = name[0..name.len].*;
    };
}

//
// Defines an accessor named by ASCII text, as define_getter does, when the executable holds it,
// which it does as it holds a method (`method`): only when the program or a kept part of the
// runtime names it, or names properties by keys worked out as it runs (docs/tree-shaking.md).
// An accessor left out is not defined, which only a lookup by its name could see.
//
pub inline fn accessor(
    rt: *Runtime,
    target: Value,
    comptime name: []const u8,
    comptime getter: NativeBody,
    comptime setter: ?NativeBody,
    comptime place: std.builtin.SourceLocation,
) void {
    const Member = accessor_member(name, getter, setter, place);
    const slot: *const volatile [2]?CompiledFunction = &Member.slot;
    const codes = slot.*;
    const getter_code = codes[0] orelse {
        if (check_left_out) define_left_out(rt, target, key_of(rt, &Member.text));
        return;
    };
    define_accessor_code(rt, target, key_of(rt, &Member.text), getter_code, codes[1]);
}

//
// Defines an accessor whose getter's code is `getter_code` and setter's `setter_code`, named
// "get x" and "set x", non-enumerable and configurable, as define_getter does.
//
fn define_accessor_code(
    rt: *Runtime,
    target: Value,
    key: Value,
    getter_code: CompiledFunction,
    setter_code: ?CompiledFunction,
) void {
    assert(object.is_property_key(key));
    const getter_function = function.create_native_function(rt, getter_code, accessor_name(rt, key, "get "), 0, .{});
    var setter_function = value_module.undefined_value;
    if (setter_code) |code| {
        setter_function = function.create_native_function(rt, code, accessor_name(rt, key, "set "), 1, .{});
    }
    object.define_accessor_with_attributes(rt, target, key, getter_function, setter_function, attribute.configurable);
}

//
// The body of a function whose code the executable left out, which nothing names, so nothing
// calls it.
//
fn left_out_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    // In the test version of the runtime a call of a function left out stops the program, as a
    // read of a member left out does, so a test run shows the missed reference.
    if (check_left_out) return left_out_member_body(rt, call);
    return errors.throw_type_error(rt, "This function was left out of the executable");
}

//
// The prefix of the sections of the methods' slots in the runtime package, which the method's
// name follows: sections whose references keep nothing, and whose slots' targets the packer
// takes as the methods of that name (src/pack-runtime.zig).
//
pub const member_slot_prefix = ".data.rel.ro.jsn_weak.member.";

//
// The section of the slot of the method `name`, which `unique` tells apart from the slots of other
// methods of that name: member_slot_prefix, the name, a colon and a tag.
//
fn member_slot_section(comptime name: []const u8, comptime unique: []const u8) []const u8 {
    if (builtin.os.tag == .freestanding) {
        // Each slot in a section of its own, so the linker keeps it only with its own code.
        return member_slot_prefix ++ name ++ std.fmt.comptimePrint(":{x}", .{std.hash.Wyhash.hash(0, unique)});
    }
    return switch (builtin.object_format) {
        .macho => "__DATA,__const",
        .coff => ".rdata",
        else => ".data.rel.ro",
    };
}

//
// The section of a method's name.
//
const member_text_section = if (builtin.os.tag == .freestanding) ".rodata.jsn_member_name" else switch (builtin.object_format) {
    .macho => "__TEXT,__const",
    .coff => ".rdata",
    else => ".rodata",
};

//
// A node the packer links to every built-in method (src/pack-runtime.zig): keep_all_members
// names it.
//
//
// In a section of its own in the runtime package, so no other constant, such as the marker of a
// well-known symbol, shares its node.
//
export const jsn_members_all: u8 linksection(if (builtin.os.tag == .freestanding) ".rodata.jsn_members_all" else member_text_section) = 0;

//
// Keeps every built-in method in the runtime package wherever the linker keeps the calling
// function: for runtime code that lists every own key of what it is given or looks up a key it
// is given, such as Object.getOwnPropertyNames and Reflect.get.
//
pub inline fn keep_all_members() void {
    if (comptime builtin.os.tag == .freestanding) {
        asm volatile (".reloc ., BFD_RELOC_NONE, jsn_members_all");
    }
}

//
// Defines a method whose code is `code` under the name `name`.
//
fn define_method_code(rt: *Runtime, target: Value, name: []const u8, code: CompiledFunction, length: u32) void {
    const key = key_of(rt, name);
    const made = function.create_native_function(rt, code, key, length, .{});
    object.define_builtin_property(rt, target, key, made);
}

//
// Defines a method keyed by a well-known symbol, named "[Symbol.x]" as ECMA-262 names them.
// Returns the function.
//
pub fn define_symbol_method(
    rt: *Runtime,
    target: Value,
    which: runtime_state.WellKnownSymbol,
    comptime body: NativeBody,
    length: u32,
    attributes: u64,
) Value {
    const key = runtime_state.well_known_symbol_value(rt, which);
    const made = create_function(rt, body, symbol_function_name(rt, key, ""), length);
    object.define_property_with_attributes(rt, target, key, made, attributes);
    return made;
}

//
// Defines a method keyed by the well-known symbol `which`, as define_symbol_method does, when the
// executable holds it, which it does as it holds a method (`method`) named `@@` and the symbol's
// name: only when kept runtime code looks a property up by the symbol (well_known_symbol), the
// program names the symbol, as in `Symbol.iterator`, or lists keys (docs/tree-shaking.md). A
// method left out is not defined, which only a lookup by the symbol could see.
//
pub inline fn symbol_method(
    rt: *Runtime,
    target: Value,
    comptime which: runtime_state.WellKnownSymbol,
    comptime body: NativeBody,
    length: u32,
    attributes: u64,
    comptime place: std.builtin.SourceLocation,
) void {
    const Member = member(symbol_member_prefix ++ runtime_state.symbol_name(which), body, place);
    const code = member_code(Member) orelse {
        if (check_left_out) define_left_out(rt, target, runtime_state.well_known_symbol_value(rt, which));
        return;
    };
    const key = runtime_state.well_known_symbol_value(rt, which);
    const made = function.create_native_function(rt, code, symbol_function_name(rt, key, ""), length, .{});
    object.define_property_with_attributes(rt, target, key, made, attributes);
}

//
// What the name of a member keyed by a well-known symbol starts with, before the symbol's name.
//
pub const symbol_member_prefix = "@@";

//
// Returns the name a function keyed by a symbol gets: the prefix, then "[description]".
//
pub fn symbol_function_name(rt: *Runtime, key: Value, prefix: []const u8) Value {
    const description = symbol.description_of(key);
    var text: std.ArrayList(u8) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer text.deinit(gpa);

    text.appendSlice(gpa, prefix) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    text.append(gpa, '[') catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    string.append_utf8(rt, &text, gpa, description, false) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    text.append(gpa, ']') catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    return string.string_from_wtf8(rt, text.items);
}

//
// Defines an accessor with a native getter (and optionally a setter) named "get x" and "set x",
// non-enumerable and configurable, as built-in accessors are.
//
pub fn define_getter(
    rt: *Runtime,
    target: Value,
    key: Value,
    comptime getter: NativeBody,
    comptime setter: ?NativeBody,
) void {
    assert(object.is_property_key(key));
    const getter_function = function.create_native_function(
        rt,
        native_code(getter),
        accessor_name(rt, key, "get "),
        0,
        .{},
    );
    var setter_function = value_module.undefined_value;
    if (setter) |body| {
        setter_function = function.create_native_function(
            rt,
            native_code(body),
            accessor_name(rt, key, "set "),
            1,
            .{},
        );
    }
    object.define_accessor_with_attributes(rt, target, key, getter_function, setter_function, attribute.configurable);
}

//
// Returns the name of an accessor function: the prefix and the key's text.
//
pub fn accessor_name(rt: *Runtime, key: Value, prefix: []const u8) Value {
    if (value_module.is_symbol(key)) {
        return symbol_function_name(rt, key, prefix);
    }
    const text = object.key_to_value(rt, key);
    return string.concat(rt, string.string_from_latin1(rt, prefix), text) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// define_value for a name known at compile time, whose text sits apart from the runtime's
// strings: defining a property does not use its name, which would keep the built-in methods of
// that name (docs/tree-shaking.md).
//
pub inline fn named_value(rt: *Runtime, target: Value, comptime name: []const u8, made: Value, attributes: u64) void {
    const Text = struct {
        const text: [name.len]u8 linksection(member_text_section) = name[0..name.len].*;
    };
    define_value(rt, target, &Text.text, made, attributes);
}

//
// Defines a data property named by ASCII text with explicit attributes.
//
pub fn define_value(rt: *Runtime, target: Value, name: []const u8, value: Value, attributes: u64) void {
    object.define_property_with_attributes(rt, target, key_of(rt, name), value, attributes);
}

//
// Makes a constructor: a native function that [[Construct]] reaches, with its `prototype`
// (non-writable, non-enumerable, non-configurable) and the prototype's `constructor` (writable,
// configurable). `parent` is the constructor's own [[Prototype]], 0 for Function.prototype.
//
pub fn create_constructor(
    rt: *Runtime,
    comptime body: NativeBody,
    name: []const u8,
    length: u32,
    prototype: Value,
    parent: Value,
) Value {
    assert(value_module.is_object(prototype));
    const made = function.create_native_function(rt, native_code(body), key_of(rt, name), length, .{
        .constructor = true,
        .prototype = parent,
    });
    object.define_property_with_attributes(rt, made, runtime_state.name_value(rt, .prototype), prototype, 0);
    object.define_builtin_property(rt, prototype, runtime_state.name_value(rt, .constructor), made);
    return made;
}

//
// Defines Symbol.toStringTag on a prototype: non-writable, non-enumerable, configurable.
//
pub fn define_string_tag(rt: *Runtime, target: Value, tag: []const u8) void {
    const key = runtime_state.well_known_symbol(rt, .to_string_tag);
    object.define_property_with_attributes(rt, target, key, string.string_from_latin1(rt, tag), attribute.configurable);
}

//
// Stores an intrinsic once its area made it.
//
pub fn set_intrinsic(rt: *Runtime, which: runtime_state.Intrinsic, value: Value) void {
    assert(value_module.is_object(value));
    rt.intrinsics[@intFromEnum(which)] = value;
    if (builtin.is_test) {
        const registry = @import("registry.zig");
        if (registry.made_by[@intFromEnum(which)] == null) registry.made_by[@intFromEnum(which)] = registry.installing;
    }
}

//
// Returns the function object a native closure is, to read and write its slots.
//
pub fn slots_of(callee: Value) *[3]Value {
    return &object_layout.layout_of(object_layout.FunctionObject, callee).slots;
}

test {
    _ = @import("define.test.zig");
}

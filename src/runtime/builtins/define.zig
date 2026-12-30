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
    if (builtin.is_test) assert_not_held(rt, target);
    define_member_method(rt, target, member(name, body, place), length);
}

//
// Defines a method on the object `holder` names, as `method` does, with its slot marked as one
// of that object's, so a program that asks whether an object of its own has a key worked out as
// it runs, whose prototype chain holds that object, keeps it (docs/tree-shaking.md).
//
pub inline fn held_method(
    rt: *Runtime,
    target: Value,
    comptime holder: Holder,
    comptime name: []const u8,
    comptime body: NativeBody,
    length: u32,
    comptime place: std.builtin.SourceLocation,
) void {
    if (builtin.is_test) assert(target == rt.intrinsics[@intFromEnum(holder_intrinsic(holder))]);
    define_member_method(rt, target, held_member(name, body, place, holder), length);
}

//
// Defines the method of `Member`, a type `member` returns, when the executable holds it, as
// `method` does.
//
inline fn define_member_method(rt: *Runtime, target: Value, comptime Member: type, length: u32) void {
    const slot: *const volatile ?CompiledFunction = &Member.slot;
    const text_slot: *const volatile ?[*]const u8 = &Member.text_slot;
    // Both are kept together when the method is named; code kept for another reason, with its
    // name left out, belongs to a method nothing names.
    if (slot.*) |code| {
        if (text_slot.*) |text| {
            define_method_code(rt, target, text[0..Member.text.len], code, length);
            return;
        }
    }
    if (check_left_out) define_left_out(rt, target, key_of(rt, &Member.text));
}

//
// The built-in objects whose members the linker can keep as a set (`held_method`): the
// prototypes of the objects and arrays a program makes. Their names follow an `@` at the end of
// each member slot's section name (src/lib/runtime-shake.zig).
//
pub const Holder = enum {
    //
    // Object.prototype.
    //
    object_prototype,

    //
    // Array.prototype.
    //
    array_prototype,
};

//
// The intrinsic each holder is.
//
fn holder_intrinsic(comptime holder: Holder) runtime_state.Intrinsic {
    return switch (holder) {
        .object_prototype => .object_prototype,
        .array_prototype => .array_prototype,
    };
}

//
// Stops a unit test that defines a member that may be left out on a holder's object without
// naming the holder, which would let the linker leave it out of a program that asks whether one
// of its own objects has a key worked out as it runs.
//
fn assert_not_held(rt: *Runtime, target: Value) void {
    comptime assert(builtin.is_test);
    inline for (@typeInfo(Holder).@"enum".fields) |field| {
        const intrinsic = holder_intrinsic(@enumFromInt(field.value));
        if (target == rt.intrinsics[@intFromEnum(intrinsic)]) {
            @panic("A member that may be left out of " ++ field.name ++ " must name it as its holder (define.held_method).");
        }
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
    return held_member(name, body, place, null);
}

//
// member for a method on the object `holder` names, or on another object when it is null.
//
pub fn held_member(
    comptime name: []const u8,
    comptime body: NativeBody,
    comptime place: std.builtin.SourceLocation,
    comptime holder: ?Holder,
) type {
    return struct {
        //
        // The section of the slots, worked out here rather than in the function, so each
        // member's comptime work counts against its own evaluation quota, not that of the
        // function that defines many members.
        //
        const section = member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }), holder);

        //
        // The method's code, or null when the linker left it out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?CompiledFunction linksection(section) = native_code(body);

        //
        // The address of the method's name, or null when the linker left the name out, in the
        // slot's section, so the executable holds the name only when it holds the method, when
        // the method is defined through it (define_member_method). Code that defines the method
        // whether or not it is kept, as the console's do, reads `text` itself.
        //
        // A var, as `slot` is.
        pub var text_slot: ?[*]const u8 linksection(section) = &text;

        //
        // The method's name, in a section of its own rather than among the runtime's strings,
        // since a reference to a string of a method's name keeps the method.
        //
        pub const text: [name.len]u8 linksection(member_text_section(name)) = name[0..name.len].*;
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
    return kept_code_of_names(&.{name}, body, place);
}

//
// kept_code for a function that can be reached by each of `names`, such as one a module exports
// under one name and stores on an object under another: the code of `body` when the linker keeps
// it under any of them, or under listed_functions_name, and otherwise code that throws. Each name
// has a slot of its own, so a lookup by any of them keeps the code.
//
pub inline fn kept_code_of_names(comptime names: []const []const u8, comptime body: NativeBody, comptime place: std.builtin.SourceLocation) CompiledFunction {
    comptime assert(names.len > 0);
    inline for (names) |name| {
        if (member_code(member(name, body, place))) |code| return code;
    }
    return member_code(member(listed_functions_name, body, place)) orelse native_code(left_out_body);
}

//
// The code of each of `bodies`, a tuple of NativeBody functions, kept together as one bundle when the linker keeps it under any
// of `names` or under listed_functions_name, as kept_code_of_names keeps one function, and
// otherwise code that throws for each. For a class whose methods can be reached only through
// an instance, which only its constructor makes, so its constructor and methods are kept
// exactly when something names the class: the bundle's slot holds the address of a table of
// their code, and keeping the table keeps them all.
//
pub inline fn kept_codes_of_names(
    comptime names: []const []const u8,
    comptime bodies: anytype,
    comptime place: std.builtin.SourceLocation,
) [bodies.len]CompiledFunction {
    comptime assert(names.len > 0);
    const Bundle = struct {
        //
        // The code of every body, in an ordinary section, which the slots below point at.
        //
        const table: [bodies.len]CompiledFunction = blk: {
            var made: [bodies.len]CompiledFunction = undefined;
            for (0..bodies.len) |index| made[index] = native_code(bodies[index]);
            break :blk made;
        };
    };
    inline for (names ++ [_][]const u8{listed_functions_name}) |name| {
        const Slot = bundle_slot(name, bodies.len, &Bundle.table, place);
        const slot: *const volatile ?*const [bodies.len]CompiledFunction = &Slot.slot;
        if (slot.*) |codes| return codes.*;
    }
    return [_]CompiledFunction{native_code(left_out_body)} ** bodies.len;
}

//
// The slot of a bundle of `count` functions' code, `table`, under `name`, which `place` tells
// apart from other bundles of that name, for kept_codes_of_names: a member slot, as `member`
// makes, whose target is the table rather than one function's code.
//
fn bundle_slot(
    comptime name: []const u8,
    comptime count: usize,
    comptime table: *const [count]CompiledFunction,
    comptime place: std.builtin.SourceLocation,
) type {
    return struct {
        //
        // The table, or null when the linker left the bundle out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?*const [count]CompiledFunction linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}:bundle", .{ place.file, place.line, place.column }), null)) = table;
    };
}

//
// `value`, a pointer, when the linker keeps it under any of `names` or under
// listed_functions_name, as kept_codes_of_names keeps a bundle, and otherwise null. For runtime
// code that reaches a large library only for some of a module's functions, as node:zlib's ZIP
// archives reach zstd: the slot under each name holds `value`, which points at a table of the
// library's functions, so keeping a slot keeps the table and the functions.
//
pub inline fn kept_value_of_names(
    comptime names: []const []const u8,
    comptime T: type,
    comptime value: T,
    comptime place: std.builtin.SourceLocation,
) ?T {
    comptime assert(names.len > 0);
    comptime assert(@typeInfo(T) == .pointer);
    inline for (names ++ [_][]const u8{listed_functions_name}) |name| {
        const Slot = value_slot(name, T, value, place);
        const slot: *const volatile ?T = &Slot.slot;
        if (slot.*) |found| return found;
    }
    return null;
}

//
// The slot of `value` under `name` for kept_value_of_names, which `place` tells apart from other
// values of that name: a member slot, as bundle_slot makes, whose target is `value`.
//
fn value_slot(
    comptime name: []const u8,
    comptime T: type,
    comptime value: T,
    comptime place: std.builtin.SourceLocation,
) type {
    return struct {
        //
        // The value, or null when the linker left it out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?T linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}:value", .{ place.file, place.line, place.column }), null)) = value;
    };
}

//
// `place` told apart by `index`, for a call of kept_value_of_names or kept_codes_of_names inside
// an inline for, where @src() is the same place for every pass: the column becomes the place's
// own column, then the index, so each pass's slots have sections of their own.
//
pub fn place_at(comptime place: std.builtin.SourceLocation, comptime index: u32) std.builtin.SourceLocation {
    var made = place;
    made.column = place.column * 1000 + index;
    return made;
}

//
// What runtime code does when kept_value_of_names gives null for code the program reached: as a
// call of a function left out (left_out_body), it stops the test version of the runtime, so a
// test run shows the missed reference, and otherwise throws.
//
pub fn throw_left_out(rt: *Runtime) Thrown {
    if (check_left_out) {
        const message = "jsn left out runtime code the program used: tree shaking missed a reference to it.\n";
        _ = platform_module.write_bytes(&rt.platform, .standard_error, message);
        platform_module.exit_process(&rt.platform, 70);
    }
    return errors.throw_type_error(rt, "This function was left out of the executable");
}

//
// The name under which the linker also keeps every Node.js module function that kept_code and
// kept_code_of_names give the code of, for a program that names `values` or `entries`: through
// Object.values and Object.entries a program can call a module's functions without naming any
// of them (linker.zig's listed_functions_name holds the same text).
//
pub const listed_functions_name = "jsn-listed-functions";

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
        // The section of the slots, as held_member's.
        //
        const section = member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }), null);

        //
        // The getter's code and the setter's, each null when the linker left the accessor out
        // or it has no setter.
        //
        // A var, so the compiler cannot read the values it starts with in place of the slot.
        pub var slot: [2]?CompiledFunction linksection(section) = .{
            native_code(getter),
            if (setter) |body| native_code(body) else null,
        };

        //
        // The address of the accessor's name, or null when the linker left it out, as a
        // method's (`held_member`).
        //
        // A var, as `slot` is.
        pub var text_slot: ?[*]const u8 linksection(section) = &text;

        //
        // The accessor's name, apart from the runtime's strings, as a method's is.
        //
        pub const text: [name.len]u8 linksection(member_text_section(name)) = name[0..name.len].*;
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
    if (builtin.is_test) assert_not_held(rt, target);
    const Member = accessor_member(name, getter, setter, place);
    const slot: *const volatile [2]?CompiledFunction = &Member.slot;
    const text_slot: *const volatile ?[*]const u8 = &Member.text_slot;
    const codes = slot.*;
    if (codes[0]) |getter_code| {
        if (text_slot.*) |text| {
            define_accessor_code(rt, target, key_of(rt, text[0..Member.text.len]), getter_code, codes[1]);
            return;
        }
    }
    if (check_left_out) define_left_out(rt, target, key_of(rt, &Member.text));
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
// methods of that name: member_slot_prefix, the name, a colon and a tag, then, for a member of a
// holder's object, `@` and the holder's name.
//
fn member_slot_section(comptime name: []const u8, comptime unique: []const u8, comptime holder: ?Holder) []const u8 {
    if (builtin.os.tag == .freestanding) {
        // Each slot in a section of its own, so the linker keeps it only with its own code.
        const tag = std.fmt.comptimePrint(":{x}", .{std.hash.Wyhash.hash(0, unique)});
        const held = if (holder) |which| "@" ++ @tagName(which) else "";
        return member_slot_prefix ++ name ++ tag ++ held;
    }
    return switch (builtin.object_format) {
        .macho => "__DATA,__const",
        .coff => ".rdata",
        else => ".data.rel.ro",
    };
}

//
// The section of the name `name` of a method or a value: in the runtime package, one for each
// name, so the executable holds the names of the members it holds and no others, where a
// section for every name was 8 KB of every program.
//
fn member_text_section(comptime name: []const u8) []const u8 {
    if (builtin.os.tag == .freestanding) return ".rodata.jsn_member_name." ++ name;
    return switch (builtin.object_format) {
        .macho => "__TEXT,__const",
        .coff => ".rdata",
        else => ".rodata",
    };
}

//
// A node the packer links to every built-in method (src/pack-runtime.zig): keep_all_members
// names it.
//
//
// In a section of its own in the runtime package, so no other constant, such as the marker of a
// well-known symbol, shares its node.
//
export const jsn_members_all: u8 linksection(if (builtin.os.tag == .freestanding) ".rodata.jsn_members_all" else member_text_section("")) = 0;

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
    if (builtin.is_test) assert_not_held(rt, target);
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
        const text: [name.len]u8 linksection(member_text_section(name)) = name[0..name.len].*;
    };
    define_value(rt, target, &Text.text, made, attributes);
}

//
// The pieces of the value property `name`, which `place`, the call of `member_value` that defines it,
// tells apart from other members of that name: its slot, which holds the address of its name's
// text. The slot sits in a member slot section, as a method's does (`member`), so the linker
// keeps the name, and the slot is not zero, when the program or a kept part of the runtime
// names the value, or names properties by keys worked out as it runs (docs/tree-shaking.md). A
// name kept for another member of that name keeps the value too, which defines a value node has.
//
pub fn value_member(comptime name: []const u8, comptime place: std.builtin.SourceLocation) type {
    return struct {
        //
        // The address of the value's name, or null when the linker left the value out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?[*]const u8 linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }), null)) = &text;

        //
        // The value's name, apart from the runtime's strings, as a method's is.
        //
        pub const text: [name.len]u8 linksection(member_text_section(name)) = name[0..name.len].*;
    };
}

//
// The name of the value of `Member`, a type `value_member` returns, when the executable holds
// the value, or null.
//
pub inline fn value_name(comptime Member: type) ?[]const u8 {
    const slot: *const volatile ?[*]const u8 = &Member.slot;
    const text = slot.* orelse return null;
    return text[0..Member.text.len];
}

//
// Defines a data property named by ASCII text on a built-in object, as define_value does, when
// the executable holds it, which it does as it holds a method (`method`): only when the program or
// a kept part of the runtime names it, or names properties by keys worked out as it runs
// (docs/tree-shaking.md). A value left out is not defined, which only a lookup by its name could
// see, so only non-enumerable values on objects other than the global object go through it:
// listing a built-in's enumerable keys, which Object.keys, for...in and printing do without
// naming them, must find every one, and a global stays defined whatever names the program uses.
//
pub inline fn member_value(
    rt: *Runtime,
    target: Value,
    comptime name: []const u8,
    made: Value,
    attributes: u64,
    comptime place: std.builtin.SourceLocation,
) void {
    comptime assert(attributes & attribute.enumerable == 0);
    if (builtin.is_test) assert_not_held(rt, target);
    const Member = value_member(name, place);
    if (value_name(Member)) |text| {
        define_value(rt, target, text, made, attributes);
    } else if (check_left_out) {
        define_left_out(rt, target, key_of(rt, &Member.text));
    }
}

//
// The slot of the value `name` that `make` makes, which `place` tells apart from other members
// of that name. It holds `make`, so the linker keeps the code that makes the value only when it
// keeps the value, as it keeps a method's code (`member`).
// `holder` names the object the value is on, when it is a holder's (`held_method`).
//
pub fn made_value_member(
    comptime name: []const u8,
    comptime make: fn (rt: *Runtime) Value,
    comptime place: std.builtin.SourceLocation,
    comptime holder: ?Holder,
) type {
    return struct {
        //
        // The function that makes the value, or null when the linker left the value out.
        //
        // A var, so the compiler cannot read the value it starts with in place of the slot.
        pub var slot: ?*const fn (rt: *Runtime) Value linksection(member_slot_section(name, std.fmt.comptimePrint("{s}:{d}:{d}", .{ place.file, place.line, place.column }), holder)) = make;
    };
}

//
// Defines a value keyed by the well-known symbol `which` on a built-in object, as `member_value`
// does, when the executable holds it, which it does as it holds a method keyed by the symbol
// (`symbol_method`): only when kept runtime code looks a property up by the symbol, the program
// names the symbol or lists keys. `make` makes the value; its code is in the executable, and
// runs, only when the value is kept (`made_value_member`). `holder` names the object `target`
// is, when it is a holder's (`held_method`).
//
pub inline fn symbol_value(
    rt: *Runtime,
    target: Value,
    comptime holder: ?Holder,
    comptime which: runtime_state.WellKnownSymbol,
    comptime make: fn (rt: *Runtime) Value,
    attributes: u64,
    comptime place: std.builtin.SourceLocation,
) void {
    comptime assert(attributes & attribute.enumerable == 0);
    if (builtin.is_test) {
        if (holder) |which_holder| {
            assert(target == rt.intrinsics[@intFromEnum(holder_intrinsic(which_holder))]);
        } else {
            assert_not_held(rt, target);
        }
    }
    const Member = made_value_member(symbol_member_prefix ++ runtime_state.symbol_name(which), make, place, holder);
    const key = runtime_state.well_known_symbol_value(rt, which);
    const slot: *const volatile ?*const fn (rt: *Runtime) Value = &Member.slot;
    if (slot.*) |made| {
        object.define_property_with_attributes(rt, target, key, made(rt), attributes);
    } else if (check_left_out) {
        define_left_out(rt, target, key);
    }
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

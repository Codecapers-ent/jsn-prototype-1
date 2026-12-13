//
// Built-in area: regexp. RegExp.prototype's matching methods (ECMA-262 22.2.6): exec, test,
// [Symbol.match], [Symbol.search], [Symbol.replace] and [Symbol.split], over the engine in
// regexp-engine.zig. primitive.zig still makes the constructor, the flag getters and toString.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const engine = @import("../regexp-engine.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const intern = @import("../intern.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;

const Allocator = std.mem.Allocator;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Installs this area's built-ins on the realm.
//
pub fn install(rt: *Runtime) void {
    const prototype = runtime_state.intrinsic(rt, .regexp_prototype);
    const configurable_writable = attribute.writable | attribute.configurable;
    _ = define.define_method(rt, prototype, "exec", exec, 1);
    _ = define.define_method(rt, prototype, "test", test_method, 1);
    _ = define.define_symbol_method(rt, prototype, .match, symbol_match, 1, configurable_writable);
    _ = define.define_symbol_method(rt, prototype, .search, symbol_search, 1, configurable_writable);
    _ = define.define_symbol_method(rt, prototype, .replace, symbol_replace, 2, configurable_writable);
    _ = define.define_symbol_method(rt, prototype, .split, symbol_split, 2, configurable_writable);
}

//
// Copies a string's code units into a new UTF-16 buffer the caller frees.
//
pub fn units_copy(rt: *Runtime, gpa: Allocator, text: Value) []u16 {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const copy = gpa.alloc(u16, length) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    for (copy, 0..) |*unit, index| {
        unit.* = string.unit_at(units, index);
    }
    return copy;
}

//
// Compiles a RegExp object's pattern, throwing SyntaxError for an invalid one.
//
pub fn compile_regexp(rt: *Runtime, source: Value, flags: Value) Thrown!engine.Program {
    const gpa = runtime_state.system_allocator(rt);
    const pattern = units_copy(rt, gpa, source);
    defer gpa.free(pattern);
    const letters = units_copy(rt, gpa, flags);
    defer gpa.free(letters);
    var reason: []const u8 = "";
    var message: errors.MessageText = .empty;
    const parsed = engine.parse_flags(letters) orelse {
        errors.append_text(rt, &message, "Invalid flags supplied to RegExp constructor '");
        errors.append_string(rt, &message, flags);
        errors.append_text(rt, &message, "'");
        return errors.throw_built(rt, .syntax_error, &message);
    };
    const program = engine.compile(gpa, pattern, parsed, &reason) catch |failure| switch (failure) {
        error.OutOfMemory => runtime_state.fatal(rt, "Fatal: the runtime ran out of memory."),
        error.Syntax => {
            errors.append_text(rt, &message, "Invalid regular expression: /");
            errors.append_string(rt, &message, source);
            errors.append_text(rt, &message, "/");
            errors.append_string(rt, &message, flags);
            errors.append_text(rt, &message, ": ");
            errors.append_text(rt, &message, reason);
            return errors.throw_built(rt, .syntax_error, &message);
        },
    };
    // The names point into the pattern copy, freed on return: copy them out.
    for (program.names.items) |*entry| {
        entry.name = gpa.dupe(u16, entry.name) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    return program;
}

pub fn free_program(gpa: Allocator, program: *engine.Program) void {
    for (program.names.items) |entry| {
        gpa.free(entry.name);
    }
    program.deinit(gpa);
}

//
// Returns the RegExp object `this` is, or throws TypeError naming the method.
//
pub fn this_regexp(rt: *Runtime, this: Value, name: []const u8) Thrown!*object_layout.RegExpObject {
    if (value_module.is_object(this) and object_layout.class_of(this) == .regexp) {
        return object_layout.layout_of(object_layout.RegExpObject, this);
    }
    var message: errors.MessageText = .empty;
    errors.append_text(rt, &message, "RegExp.prototype.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

//
// AdvanceStringIndex (22.2.7.3).
//
pub fn advance_string_index(input: []const u16, index: usize, unicode: bool) usize {
    if (!unicode or index + 1 >= input.len) {
        return index + 1;
    }
    if (input[index] >= 0xD800 and input[index] <= 0xDBFF and input[index + 1] >= 0xDC00 and input[index + 1] <= 0xDFFF) {
        return index + 2;
    }
    return index + 1;
}

//
// RegExpBuiltinExec (22.2.7.2): the match array, or null.
//
pub fn builtin_exec(rt: *Runtime, regexp: Value, input: Value) Thrown!Value {
    const layout = object_layout.layout_of(object_layout.RegExpObject, regexp);
    const gpa = runtime_state.system_allocator(rt);
    const last_index_key = define.key_of(rt, "lastIndex");
    const length_value = try conversions.to_length(rt, try object.get_property(rt, regexp, last_index_key));
    var program = try compile_regexp(rt, layout.source, layout.flags);
    defer free_program(gpa, &program);
    const flags = program.flags;
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const captures = gpa.alloc(i64, program.capture_count * 2) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(captures);
    const global_or_sticky = flags.global or flags.sticky;
    var last_index: usize = 0;
    if (global_or_sticky) {
        last_index = @intFromFloat(@min(length_value, @as(f64, @floatFromInt(units.len + 1))));
    }
    const unicode = flags.unicode or flags.unicode_sets;
    while (true) {
        if (last_index > units.len) {
            if (global_or_sticky) {
                try object.set_property(rt, regexp, last_index_key, value_module.from_number(0));
            }
            return null_value;
        }
        if (engine.match_at(&program, units, last_index, captures)) {
            break;
        }
        if (flags.sticky) {
            try object.set_property(rt, regexp, last_index_key, value_module.from_number(0));
            return null_value;
        }
        last_index = advance_string_index(units, last_index, unicode);
    }
    if (global_or_sticky) {
        try object.set_property(rt, regexp, last_index_key, value_module.from_number(@floatFromInt(captures[1])));
    }
    return build_match(rt, &program, input, captures);
}

//
// Makes the match array of a successful match: the captures, index, input, groups and, with
// the d flag, indices.
//
pub fn build_match(rt: *Runtime, program: *const engine.Program, input: Value, captures: []const i64) Thrown!Value {
    const result = array.create_array(rt, program.capture_count);
    for (0..program.capture_count) |index| {
        array.append(rt, result, capture_value(rt, input, captures, index));
    }
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "index"), value_module.from_number(@floatFromInt(captures[0])));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "input"), input);
    var groups = undefined_value;
    if (program.names.items.len != 0) {
        groups = object.create_object(rt, null_value);
        for (program.names.items) |entry| {
            const key = name_key(rt, entry.name);
            try object.create_data_property_or_throw(rt, groups, key, capture_value(rt, input, captures, entry.index));
        }
    }
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "groups"), groups);
    if (program.flags.has_indices) {
        const indices = array.create_array(rt, program.capture_count);
        var index_groups = undefined_value;
        if (program.names.items.len != 0) {
            index_groups = object.create_object(rt, null_value);
        }
        for (0..program.capture_count) |index| {
            var pair = undefined_value;
            if (captures[index * 2] >= 0) {
                const bounds = [_]Value{
                    value_module.from_number(@floatFromInt(captures[index * 2])),
                    value_module.from_number(@floatFromInt(captures[index * 2 + 1])),
                };
                pair = array.create_array_from(rt, &bounds);
            }
            array.append(rt, indices, pair);
            for (program.names.items) |entry| {
                if (entry.index == index) {
                    try object.create_data_property_or_throw(rt, index_groups, name_key(rt, entry.name), pair);
                }
            }
        }
        try object.create_data_property_or_throw(rt, indices, define.key_of(rt, "groups"), index_groups);
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, "indices"), indices);
    }
    return result;
}

pub fn capture_value(rt: *Runtime, input: Value, captures: []const i64, index: usize) Value {
    const start = captures[index * 2];
    const end = captures[index * 2 + 1];
    if (start < 0 or end < 0) {
        return undefined_value;
    }
    return string.substring(rt, input, @intCast(start), @intCast(end));
}

//
// RegExpExec (22.2.7.1): calls a user `exec` when there is one, else the built-in.
//
pub fn regexp_exec(rt: *Runtime, regexp: Value, input: Value) Thrown!Value {
    const exec_function = try object.get_property(rt, regexp, define.key_of(rt, "exec"));
    if (object.is_callable(exec_function)) {
        const arguments = [_]Value{input};
        const result = try function.call(rt, exec_function, regexp, &arguments);
        if (!value_module.is_object(result) and result != null_value) {
            return errors.throw_type_error(rt, "exec result must be an object or null");
        }
        return result;
    }
    _ = try this_regexp(rt, regexp, "exec");
    return builtin_exec(rt, regexp, input);
}

//
// RegExp.prototype.exec(string).
//
pub fn exec(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = try this_regexp(rt, call.this, "exec");
    const input = try conversions.to_string(rt, argument(call, 0));
    return builtin_exec(rt, call.this, input);
}

//
// RegExp.prototype.test(string).
//
pub fn test_method(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "test");
    const input = try conversions.to_string(rt, argument(call, 0));
    const result = try regexp_exec(rt, call.this, input);
    return value_module.from_boolean(result != null_value);
}

pub fn require_object(rt: *Runtime, this: Value, name: []const u8) Thrown!void {
    if (value_module.is_object(this)) {
        return;
    }
    var message: errors.MessageText = .empty;
    errors.append_text(rt, &message, "RegExp.prototype.");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, " called on incompatible receiver ");
    errors.append_value(rt, &message, this);
    return errors.throw_built(rt, .type_error, &message);
}

pub fn flags_have(rt: *Runtime, regexp: Value, letter: u8) Thrown!bool {
    const flags = try conversions.to_string(rt, try object.get_property(rt, regexp, define.key_of(rt, "flags")));
    const units = string.units_of(rt, flags);
    for (0..string.units_length(units)) |index| {
        if (string.unit_at(units, index) == letter) {
            return true;
        }
    }
    return false;
}

//
// RegExp.prototype[Symbol.match](string).
//
pub fn symbol_match(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "[Symbol.match]");
    const input = try conversions.to_string(rt, argument(call, 0));
    if (!try flags_have(rt, call.this, 'g')) {
        return regexp_exec(rt, call.this, input);
    }
    const unicode = try flags_have(rt, call.this, 'u') or try flags_have(rt, call.this, 'v');
    const last_index_key = define.key_of(rt, "lastIndex");
    try object.set_property(rt, call.this, last_index_key, value_module.from_number(0));
    const result = array.create_array(rt, 0);
    var found: usize = 0;
    while (true) {
        const match = try regexp_exec(rt, call.this, input);
        if (match == null_value) {
            break;
        }
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        array.append(rt, result, matched);
        found += 1;
        if (string.length_of(matched) == 0) {
            try bump_last_index(rt, call.this, input, unicode);
        }
    }
    if (found == 0) {
        return null_value;
    }
    return result;
}

pub fn bump_last_index(rt: *Runtime, regexp: Value, input: Value, unicode: bool) Thrown!void {
    const last_index_key = define.key_of(rt, "lastIndex");
    const current = try conversions.to_length(rt, try object.get_property(rt, regexp, last_index_key));
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const next = advance_string_index(units, @intFromFloat(current), unicode);
    try object.set_property(rt, regexp, last_index_key, value_module.from_number(@floatFromInt(next)));
}

//
// RegExp.prototype[Symbol.search](string).
//
pub fn symbol_search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "[Symbol.search]");
    const input = try conversions.to_string(rt, argument(call, 0));
    const last_index_key = define.key_of(rt, "lastIndex");
    const previous = try object.get_property(rt, call.this, last_index_key);
    const zero = value_module.from_number(0);
    if (!conversions.same_value(rt, previous, zero)) {
        try object.set_property(rt, call.this, last_index_key, zero);
    }
    const result = try regexp_exec(rt, call.this, input);
    const current = try object.get_property(rt, call.this, last_index_key);
    if (!conversions.same_value(rt, current, previous)) {
        try object.set_property(rt, call.this, last_index_key, previous);
    }
    if (result == null_value) {
        return value_module.from_number(-1);
    }
    return object.get_property(rt, result, define.key_of(rt, "index"));
}

//
// RegExp.prototype[Symbol.replace](string, replaceValue).
//
pub fn symbol_replace(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    try require_object(rt, call.this, "[Symbol.replace]");
    const input = try conversions.to_string(rt, argument(call, 0));
    var replace_value = argument(call, 1);
    const functional = object.is_callable(replace_value);
    if (!functional) {
        replace_value = try conversions.to_string(rt, replace_value);
    }
    const global = try flags_have(rt, call.this, 'g');
    const unicode = try flags_have(rt, call.this, 'u') or try flags_have(rt, call.this, 'v');
    if (global) {
        try object.set_property(rt, call.this, define.key_of(rt, "lastIndex"), value_module.from_number(0));
    }
    var results: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer results.deinit(gpa);
    while (true) {
        const match = try regexp_exec(rt, call.this, input);
        if (match == null_value) {
            break;
        }
        results.append(gpa, match) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        if (!global) {
            break;
        }
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        if (string.length_of(matched) == 0) {
            try bump_last_index(rt, call.this, input, unicode);
        }
    }
    var output = string.string_from_latin1(rt, "");
    var next_source: u32 = 0;
    const input_length = string.length_of(input);
    for (results.items) |match| {
        const count_value = try conversions.to_length(rt, try object.get_property(rt, match, runtime_state.name_value(rt, .length)));
        const capture_count: usize = @intFromFloat(@max(count_value - 1, 0));
        const matched = try conversions.to_string(rt, try object.get_property(rt, match, define.key_of(rt, "0")));
        const position_number = try conversions.to_integer_or_infinity(rt, try object.get_property(rt, match, define.key_of(rt, "index")));
        const position: u32 = @intFromFloat(@max(@min(position_number, @as(f64, @floatFromInt(input_length))), 0));
        var captures: std.ArrayList(Value) = .empty;
        defer captures.deinit(gpa);
        for (1..capture_count + 1) |index| {
            var capture = try object.get_property(rt, match, index_key(rt, index));
            if (capture != undefined_value) {
                capture = try conversions.to_string(rt, capture);
            }
            captures.append(gpa, capture) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        }
        var named = try object.get_property(rt, match, define.key_of(rt, "groups"));
        var replacement: Value = undefined;
        if (functional) {
            var arguments: std.ArrayList(Value) = .empty;
            defer arguments.deinit(gpa);
            arguments.append(gpa, matched) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.appendSlice(gpa, captures.items) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.append(gpa, value_module.from_number(@floatFromInt(position))) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            arguments.append(gpa, input) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            if (named != undefined_value) {
                arguments.append(gpa, named) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            }
            replacement = try conversions.to_string(rt, try function.call(rt, replace_value, undefined_value, arguments.items));
        } else {
            if (named != undefined_value) {
                named = try conversions.to_object(rt, named);
            }
            replacement = try get_substitution(rt, matched, input, position, captures.items, named, replace_value);
        }
        if (position >= next_source) {
            output = try string.concat(rt, output, string.substring(rt, input, next_source, position));
            output = try string.concat(rt, output, replacement);
            next_source = position + string.length_of(matched);
        }
    }
    if (next_source >= input_length) {
        return output;
    }
    return string.concat(rt, output, string.substring(rt, input, next_source, input_length));
}

//
// Returns the property key of a group name (interned, as property lookups need).
//
pub fn name_key(rt: *Runtime, name: []const u16) Value {
    var buffer: [256]u8 = undefined;
    var length: usize = 0;
    var iterator = std.unicode.Utf16LeIterator.init(name);
    while (iterator.nextCodepoint() catch null) |code_point| {
        if (length + 4 > buffer.len) {
            break;
        }
        length += std.unicode.utf8Encode(code_point, buffer[length..]) catch 0;
    }
    return intern.intern_wtf8(rt, buffer[0..length]);
}

pub fn index_key(rt: *Runtime, index: usize) Value {
    var buffer: [24]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{index}) catch unreachable;
    return define.key_of(rt, text);
}

//
// GetSubstitution (22.1.3.19.1): expands $$, $&, $`, $', $n, $nn and $<name>.
//
pub fn get_substitution(
    rt: *Runtime,
    matched: Value,
    input: Value,
    position: u32,
    captures: []const Value,
    named: Value,
    template: Value,
) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = units_copy(rt, gpa, template);
    defer gpa.free(units);
    const input_length = string.length_of(input);
    const tail_start = @min(position + string.length_of(matched), input_length);
    var result = string.string_from_latin1(rt, "");
    var literal_start: usize = 0;
    var index: usize = 0;
    while (index < units.len) {
        if (units[index] != '$' or index + 1 >= units.len) {
            index += 1;
            continue;
        }
        const next = units[index + 1];
        var piece: ?Value = null;
        var consumed: usize = 2;
        switch (next) {
            '$' => piece = string.string_from_latin1(rt, "$"),
            '&' => piece = matched,
            '`' => piece = string.substring(rt, input, 0, position),
            '\'' => piece = string.substring(rt, input, tail_start, input_length),
            '0'...'9' => {
                var number: usize = next - '0';
                if (index + 2 < units.len and units[index + 2] >= '0' and units[index + 2] <= '9') {
                    const two = number * 10 + (units[index + 2] - '0');
                    if (two >= 1 and two <= captures.len) {
                        number = two;
                        consumed = 3;
                    }
                }
                if (number >= 1 and number <= captures.len) {
                    piece = captures[number - 1];
                    if (piece.? == undefined_value) {
                        piece = string.string_from_latin1(rt, "");
                    }
                }
            },
            '<' => {
                if (named != undefined_value) {
                    if (std.mem.indexOfScalarPos(u16, units, index + 2, '>')) |close| {
                        const name = name_key(rt, units[index + 2 .. close]);
                        const capture = try object.get_property(rt, named, name);
                        piece = string.string_from_latin1(rt, "");
                        if (capture != undefined_value) {
                            piece = try conversions.to_string(rt, capture);
                        }
                        consumed = close + 1 - index;
                    }
                }
            },
            else => {},
        }
        if (piece) |text| {
            result = try string.concat(rt, result, string.string_from_utf16(rt, units[literal_start..index]));
            result = try string.concat(rt, result, text);
            index += consumed;
            literal_start = index;
        } else {
            index += 1;
        }
    }
    return string.concat(rt, result, string.string_from_utf16(rt, units[literal_start..]));
}

//
// RegExp.prototype[Symbol.split](string, limit): splits with the engine directly, matching
// sticky at each position as the spec's species splitter does.
//
pub fn symbol_split(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const layout = try this_regexp(rt, call.this, "[Symbol.split]");
    const input = try conversions.to_string(rt, argument(call, 0));
    var limit: u32 = std.math.maxInt(u32);
    if (argument(call, 1) != undefined_value) {
        limit = try conversions.to_uint32(rt, argument(call, 1));
    }
    const result = array.create_array(rt, 0);
    if (limit == 0) {
        return result;
    }
    const gpa = runtime_state.system_allocator(rt);
    var program = try compile_regexp(rt, layout.source, layout.flags);
    defer free_program(gpa, &program);
    const units = units_copy(rt, gpa, input);
    defer gpa.free(units);
    const captures = gpa.alloc(i64, program.capture_count * 2) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(captures);
    const unicode = program.flags.unicode or program.flags.unicode_sets;
    if (units.len == 0) {
        if (!engine.match_at(&program, units, 0, captures)) {
            array.append(rt, result, input);
        }
        return result;
    }
    var last: usize = 0;
    var position: usize = 0;
    var count: u32 = 0;
    while (position < units.len) {
        if (!engine.match_at(&program, units, position, captures) or captures[1] == last or @as(usize, @intCast(captures[1])) > units.len) {
            position = advance_string_index(units, position, unicode);
            continue;
        }
        const end: usize = @intCast(captures[1]);
        if (end == last) {
            position = advance_string_index(units, position, unicode);
            continue;
        }
        array.append(rt, result, string.substring(rt, input, @intCast(last), @intCast(position)));
        count += 1;
        if (count == limit) {
            return result;
        }
        last = end;
        for (1..program.capture_count) |index| {
            array.append(rt, result, capture_value(rt, input, captures, index));
            count += 1;
            if (count == limit) {
                return result;
            }
        }
        position = last;
    }
    array.append(rt, result, string.substring(rt, input, @intCast(last), @intCast(units.len)));
    return result;
}

test {
    _ = @import("regexp.test.zig");
}

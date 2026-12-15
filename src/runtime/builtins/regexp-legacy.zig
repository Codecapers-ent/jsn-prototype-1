//
// The legacy static accessors of RegExp, as V8 and node have them: RegExp.input ($_),
// lastMatch ($&), lastParen ($+), leftContext ($`), rightContext ($') and $1 to $9. They read
// the last successful match of any regular expression in the realm, which builtin_exec and the
// split of a plain RegExp record with record_match.
//
// The last match lives in one internal array, the regexp_legacy_state intrinsic, so recording a
// match allocates nothing: the string matched, the string RegExp.input reads (the same until a
// program assigns RegExp.input), and the start and end of the match, of captures 1 to 9 and of
// the last capture, as numbers, -1 for none. The accessors cut their strings out when read.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// The positions in the state array: RegExp.input, the string matched, then a start and end pair
// for each of the match and captures 1 to 9, then a pair for the last capture.
//
pub const input_slot = 0;
pub const subject_slot = 1;
pub const first_pair_slot = 2;
pub const pair_count = 10;
pub const last_paren_slot = first_pair_slot + pair_count * 2;
pub const state_length = last_paren_slot + 2;

//
// What one accessor reads.
//
pub const Part = enum {
    input,
    last_match,
    last_paren,
    left_context,
    right_context,
    capture_1,
    capture_2,
    capture_3,
    capture_4,
    capture_5,
    capture_6,
    capture_7,
    capture_8,
    capture_9,
};

//
// One accessor: its property name and the part it reads.
//
pub const Accessor = struct {
    name: []const u8,
    part: Part,
};

//
// The accessors in the order node defines them on RegExp.
//
pub const accessors = [_]Accessor{
    .{ .name = "input", .part = .input },
    .{ .name = "$_", .part = .input },
    .{ .name = "lastMatch", .part = .last_match },
    .{ .name = "$&", .part = .last_match },
    .{ .name = "lastParen", .part = .last_paren },
    .{ .name = "$+", .part = .last_paren },
    .{ .name = "leftContext", .part = .left_context },
    .{ .name = "$`", .part = .left_context },
    .{ .name = "rightContext", .part = .right_context },
    .{ .name = "$'", .part = .right_context },
    .{ .name = "$1", .part = .capture_1 },
    .{ .name = "$2", .part = .capture_2 },
    .{ .name = "$3", .part = .capture_3 },
    .{ .name = "$4", .part = .capture_4 },
    .{ .name = "$5", .part = .capture_5 },
    .{ .name = "$6", .part = .capture_6 },
    .{ .name = "$7", .part = .capture_7 },
    .{ .name = "$8", .part = .capture_8 },
    .{ .name = "$9", .part = .capture_9 },
};

//
// Makes the state, with no match yet: every part reads as the empty string. Then defines the
// accessors on the RegExp constructor. Each has a getter and a setter: RegExp.input's setter
// sets what RegExp.input reads, and the others do nothing, as in V8.
//
pub fn install(rt: *Runtime, constructor: Value) void {
    const empty = runtime_state.name_value(rt, .empty);
    var initial: [state_length]Value = @splat(value_module.from_number(-1));
    initial[input_slot] = empty;
    initial[subject_slot] = empty;
    define.set_intrinsic(rt, .regexp_legacy_state, array.create_array_from(rt, &initial));
    inline for (accessors) |entry| {
        const key = define.key_of(rt, entry.name);
        if (entry.part == .input) {
            define.define_getter(rt, constructor, key, getter(entry.part), set_input);
        } else {
            define.define_getter(rt, constructor, key, getter(entry.part), set_nothing);
        }
    }
}

//
// Returns the values of the state array.
//
pub fn state_of(rt: *Runtime) []Value {
    const elements = array.dense_elements_of(runtime_state.intrinsic(rt, .regexp_legacy_state));
    assert(elements.len == state_length);
    return elements;
}

//
// Records a successful match of `input`: `captures` holds a start and end for each of the
// `capture_count` captures, the match first, -1 for a capture that did not take part.
//
pub fn record_match(rt: *Runtime, input: Value, captures: []const i64, capture_count: usize) void {
    assert(capture_count >= 1 and captures.len >= capture_count * 2);
    const state = state_of(rt);
    state[input_slot] = input;
    state[subject_slot] = input;
    for (0..pair_count) |index| {
        var start: i64 = -1;
        var end: i64 = -1;
        if (index < capture_count) {
            start = captures[index * 2];
            end = captures[index * 2 + 1];
        }
        state[first_pair_slot + index * 2] = value_module.from_number(@floatFromInt(start));
        state[first_pair_slot + index * 2 + 1] = value_module.from_number(@floatFromInt(end));
    }
    var last_start: i64 = -1;
    var last_end: i64 = -1;
    if (capture_count > 1) {
        last_start = captures[(capture_count - 1) * 2];
        last_end = captures[(capture_count - 1) * 2 + 1];
    }
    state[last_paren_slot] = value_module.from_number(@floatFromInt(last_start));
    state[last_paren_slot + 1] = value_module.from_number(@floatFromInt(last_end));
}

//
// Returns the text of the last match between two positions of the state, or the empty string
// when either is -1.
//
pub fn slice_of(rt: *Runtime, start_value: Value, end_value: Value) Value {
    const start = value_module.to_number_unchecked(start_value);
    const end = value_module.to_number_unchecked(end_value);
    if (start < 0 or end < 0) {
        return runtime_state.name_value(rt, .empty);
    }
    const subject = state_of(rt)[subject_slot];
    return string.substring(rt, subject, @intFromFloat(start), @intFromFloat(end));
}

//
// Returns the value of one part of the last match.
//
pub fn read_part(rt: *Runtime, part: Part) Value {
    const state = state_of(rt);
    const match_start = state[first_pair_slot];
    const match_end = state[first_pair_slot + 1];
    switch (part) {
        .input => return state[input_slot],
        .last_match => return slice_of(rt, match_start, match_end),
        .last_paren => return slice_of(rt, state[last_paren_slot], state[last_paren_slot + 1]),
        .left_context => return slice_of(rt, value_module.from_number(0), match_start),
        .right_context => {
            const length: f64 = @floatFromInt(string.length_of(state[subject_slot]));
            if (value_module.to_number_unchecked(match_end) < 0) {
                return runtime_state.name_value(rt, .empty);
            }
            return slice_of(rt, match_end, value_module.from_number(length));
        },
        else => {
            const index: usize = @intFromEnum(part) - @intFromEnum(Part.capture_1) + 1;
            return slice_of(rt, state[first_pair_slot + index * 2], state[first_pair_slot + index * 2 + 1]);
        },
    }
}

//
// Returns the getter body of one part.
//
pub fn getter(comptime part: Part) define.NativeBody {
    const Body = struct {
        //
        // get RegExp.<part>: reads the last match, whatever `this` is, as V8 does.
        //
        pub fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            _ = call;
            return read_part(rt, part);
        }
    };
    return Body.body;
}

//
// set RegExp.input (and $_): what RegExp.input reads until the next match.
//
pub fn set_input(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const text = try conversions.to_string(rt, define.argument(call, 0));
    state_of(rt)[input_slot] = text;
    return undefined_value;
}

//
// The setter of the other parts, which ignores the value, as V8's does.
//
pub fn set_nothing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test {
    _ = @import("regexp-legacy.test.zig");
}

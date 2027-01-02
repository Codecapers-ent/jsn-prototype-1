//
// Recognizes ANSI escape sequences in text and strips them, for Bun.stripANSI and the other
// terminal text functions of the Bun global. A port of ANSIHelpers.h and stripANSI.cpp from
// Bun's src/jsc/bindings. Text is a slice of Latin-1 bytes or of UTF-16 units, named by `Unit`.
// Bun's SIMD scans are plain loops here, which find the same units.
//

const std = @import("std");

const Allocator = std.mem.Allocator;

//
// True for a unit that introduces an escape sequence: ESC, or one of the 8-bit C1 introducers
// CSI, OSC, DCS, SOS, PM and APC.
//
pub fn is_escape_character(unit: u16) bool {
    return switch (unit) {
        0x1b, 0x9b, 0x9d, 0x90, 0x98, 0x9e, 0x9f => true,
        else => false,
    };
}

//
// Returns the index of the first unit at or after `start` that introduces an escape sequence or
// is 0x9C, the C1 string terminator, or null when there is none.
//
pub fn find_escape_character(comptime Unit: type, units: []const Unit, start: usize) ?usize {
    for (units[start..], start..) |unit, index| {
        if (is_escape_character(unit) or unit == 0x9c) {
            return index;
        }
    }
    return null;
}

//
// Where consume_ansi is within an escape sequence.
//
pub const ConsumeState = enum {
    start,
    got_esc,
    ignore_next_char,
    in_csi,
    in_osc,
    in_osc_got_esc,
    need_st,
    need_st_got_esc,
};

//
// Consumes the escape sequence at `start`, and each one that follows it directly, and returns
// the index after them: `start` itself when no sequence is there. A sequence in progress is
// aborted as the VT500 state machine aborts it: ESC introduces a new sequence, and CAN (0x18),
// SUB (0x1A) and the C1 ST (0x9C) end it with the unit itself consumed.
//
pub fn consume_ansi(comptime Unit: type, units: []const Unit, start: usize) usize {
    var state = ConsumeState.start;
    for (units[start..], start..) |unit, index| {
        state = consume_step(state, unit) orelse return index;
    }
    return units.len;
}

//
// Returns the state after one unit of an escape sequence, or null when the unit is the first
// one after the sequences.
//
pub fn consume_step(state: ConsumeState, unit: u16) ?ConsumeState {
    switch (state) {
        .start => return switch (unit) {
            0x1b => .got_esc,
            0x9b => .in_csi,
            0x9d => .in_osc,
            0x90, 0x98, 0x9e, 0x9f => .need_st,
            else => null,
        },
        .in_osc_got_esc, .need_st_got_esc => {
            if (unit == '\\') {
                return .start;
            }
            return consume_after_esc(unit);
        },
        .got_esc => return consume_after_esc(unit),
        .ignore_next_char => {
            if (unit == 0x1b) {
                return .got_esc;
            }
            return .start;
        },
        .in_csi => {
            if (unit == 0x1b) {
                return .got_esc;
            }
            if ((unit >= 0x40 and unit <= 0x7e) or is_abort(unit)) {
                return .start;
            }
            return .in_csi;
        },
        .in_osc => {
            if (unit == 0x1b) {
                return .in_osc_got_esc;
            }
            if (unit == 0x07 or is_abort(unit)) {
                return .start;
            }
            return .in_osc;
        },
        .need_st => {
            if (unit == 0x1b) {
                return .need_st_got_esc;
            }
            if (is_abort(unit)) {
                return .start;
            }
            return .need_st;
        },
    }
}

//
// True for a unit that ends a sequence in progress and is consumed: CAN, SUB or the C1 ST.
//
pub fn is_abort(unit: u16) bool {
    return unit == 0x18 or unit == 0x1a or unit == 0x9c;
}

//
// Returns the state after the unit that follows an ESC, or null when that unit cannot continue a
// sequence, so that only the ESC itself is consumed (ECMA-48, 5th edition, section 5.3).
//
pub fn consume_after_esc(unit: u16) ?ConsumeState {
    return switch (unit) {
        0x1b => .got_esc,
        '[' => .in_csi,
        ']' => .in_osc,
        'P', 'X', '^', '_' => .need_st,
        0x20...0x2f => .ignore_next_char,
        0x18, 0x1a, 0x9c => .start,
        '0'...'O', 'Q'...'W', 'Y', 'Z', '\\', 0x60...0x7e => .start,
        else => null,
    };
}

//
// Returns the SGR code that closes the style an SGR code opens, or 0 when none is known.
//
pub fn sgr_close_code(open_code: u32) u32 {
    return switch (open_code) {
        1, 2 => 22,
        3, 20 => 23,
        4, 21 => 24,
        5, 6 => 25,
        7 => 27,
        8 => 28,
        9 => 29,
        30...38, 90...97 => 39,
        40...48, 100...107 => 49,
        51, 52 => 54,
        53 => 55,
        58 => 59,
        73, 74 => 75,
        else => 0,
    };
}

//
// True for an SGR code that closes a style.
//
pub fn is_sgr_end_code(code: u32) bool {
    return switch (code) {
        0, 22, 23, 24, 25, 27, 28, 29, 39, 49, 54, 55, 59, 75 => true,
        else => false,
    };
}

//
// Returns the text without its escape sequences, owned by the caller, or null when it has none,
// so that the caller keeps the text it has.
//
pub fn strip_ansi(
    comptime Unit: type,
    gpa: Allocator,
    input: []const Unit,
) Allocator.Error!?[]Unit {
    var output: std.ArrayList(Unit) = .empty;
    defer output.deinit(gpa);
    var found_ansi = false;
    var start: usize = 0;
    while (start < input.len) {
        const escape = find_escape_character(Unit, input, start) orelse {
            if (!found_ansi) {
                return null;
            }
            try output.appendSlice(gpa, input[start..]);
            break;
        };
        if (output.capacity == 0) {
            try output.ensureTotalCapacityPrecise(gpa, input.len);
        }
        try output.appendSlice(gpa, input[start..escape]);
        const after = consume_ansi(Unit, input, escape);
        if (after == escape) {
            try output.append(gpa, input[escape]);
            start = escape + 1;
            continue;
        }
        found_ansi = true;
        start = after;
    }
    if (!found_ansi) {
        return null;
    }
    return try output.toOwnedSlice(gpa);
}

test {
    _ = @import("bun-ansi.test.zig");
}

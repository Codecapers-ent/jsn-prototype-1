//
// Makes and reads JavaScript strings: sequences of UTF-16 code units. A string cell stores its
// units one byte each when every unit is below 256 (Latin-1) and two bytes each otherwise. A
// concatenation of long strings makes a rope cell that holds the two halves and is flattened
// into one string cell the first time its units are read, so building a string piece by piece
// costs linear time. Strings come in from WTF-8 (compiled string constants) and go out as WTF-8
// or UTF-8 (console output).
//

const std = @import("std");
const errors = @import("errors.zig");
const heap_module = @import("heap.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// The longest string, in code units, as V8 limits it, so a runaway concatenation throws a
// RangeError instead of exhausting memory.
//
pub const length_max: u32 = (1 << 29) - 24;

//
// The kind bit of a string cell whose units are two bytes each.
//
pub const kind_bit_wide: u6 = 1 << 0;

//
// The kind bit of a string cell in the intern table.
//
pub const kind_bit_interned: u6 = 1 << 1;

//
// The shortest concatenation that makes a rope; shorter ones are copied at once.
//
pub const rope_length_min: u32 = 24;

//
// A flat string cell: the header, the length and hash, then the units.
//
pub const StringCell = extern struct {
    header: CellHeader,

    //
    // How many code units the string has.
    //
    length: u32,

    //
    // The hash of the units, or 0 before it is computed.
    //
    hash: u32,
};

//
// A rope cell: two strings joined, flattened on first read.
//
pub const RopeCell = extern struct {
    header: CellHeader,

    //
    // How many code units the joined string has.
    //
    length: u32,

    //
    // Unused, so the halves are at the same words in every rope.
    //
    unused: u32,

    //
    // The first half, or the flat string once flattened.
    //
    left: Value,

    //
    // The second half, or the empty marker once flattened.
    //
    right: Value,
};

//
// The units of a flat string: exactly one of the two slices is used.
//
pub const Units = struct {
    //
    // The units of a Latin-1 string, or null.
    //
    latin1: ?[]const u8,

    //
    // The units of a two-byte string, or null.
    //
    utf16: ?[]const u16,
};

comptime {
    assert(@sizeOf(StringCell) == 16);
    assert(@sizeOf(RopeCell) == 32);
}

//
// Allocates a flat string cell of `length` units, one byte each or two when `wide`, and returns
// it with its units zeroed for the caller to fill.
//
pub fn allocate_string(rt: *Runtime, length: u32, wide: bool) *StringCell {
    assert(length <= length_max);
    var unit_bytes: u64 = length;
    if (wide) {
        unit_bytes = @as(u64, length) * 2;
    }
    const cell = heap_module.allocate_cell(rt, @max(16 + unit_bytes, 16), .string);
    const string: *StringCell = @ptrFromInt(cell);
    string.length = length;
    if (wide) {
        string.header.kind_bits = kind_bit_wide;
    }
    return string;
}

//
// Returns the value of a string cell.
//
pub fn value_of_string(string: *const StringCell) Value {
    return value_module.from_pointer(value_module.tag_string, @intFromPtr(string));
}

//
// Returns the Latin-1 bytes of a narrow string cell, to fill or read.
//
pub fn latin1_units_of(string: *StringCell) []u8 {
    assert(string.header.kind_bits & kind_bit_wide == 0);
    const bytes: [*]u8 = @ptrFromInt(@intFromPtr(string) + @sizeOf(StringCell));
    return bytes[0..string.length];
}

//
// Returns the two-byte units of a wide string cell, to fill or read.
//
pub fn utf16_units_of(string: *StringCell) []u16 {
    assert(string.header.kind_bits & kind_bit_wide != 0);
    const units: [*]u16 = @ptrFromInt(@intFromPtr(string) + @sizeOf(StringCell));
    return units[0..string.length];
}

//
// Makes a string of Latin-1 units.
//
pub fn string_from_latin1(rt: *Runtime, bytes: []const u8) Value {
    const string = allocate_string(rt, @intCast(bytes.len), false);
    @memcpy(latin1_units_of(string), bytes);
    return value_of_string(string);
}

//
// Makes a string of UTF-16 units, stored narrow when every unit fits in a byte.
//
pub fn string_from_utf16(rt: *Runtime, units: []const u16) Value {
    var narrow = true;
    for (units) |unit| {
        if (unit > 0xFF) {
            narrow = false;
            break;
        }
    }
    const string = allocate_string(rt, @intCast(units.len), !narrow);
    if (narrow) {
        const bytes = latin1_units_of(string);
        for (units, 0..) |unit, index| {
            bytes[index] = @intCast(unit);
        }
    } else {
        @memcpy(utf16_units_of(string), units);
    }
    return value_of_string(string);
}

//
// Makes a string from WTF-8 bytes: UTF-8 in which a surrogate code point is encoded like any
// other three-byte code point. A byte that starts no valid sequence becomes U+FFFD.
//
pub fn string_from_wtf8(rt: *Runtime, bytes: []const u8) Value {
    var length: u64 = 0;
    var wide = false;
    var position: usize = 0;
    var all_ascii = true;
    while (position < bytes.len) {
        if (bytes[position] >= 0x80) {
            all_ascii = false;
            break;
        }
        position += 1;
    }
    if (all_ascii) {
        return string_from_latin1(rt, bytes);
    }
    position = 0;
    while (position < bytes.len) {
        const decoded = decode_wtf8(bytes[position..]);
        position += decoded.byte_count;
        if (decoded.code_point > 0xFFFF) {
            length += 2;
            wide = true;
        } else {
            length += 1;
            if (decoded.code_point > 0xFF) {
                wide = true;
            }
        }
    }
    const string = allocate_string(rt, @intCast(length), wide);
    position = 0;
    var index: usize = 0;
    while (position < bytes.len) {
        const decoded = decode_wtf8(bytes[position..]);
        position += decoded.byte_count;
        if (!wide) {
            latin1_units_of(string)[index] = @intCast(decoded.code_point);
            index += 1;
            continue;
        }
        const units = utf16_units_of(string);
        if (decoded.code_point > 0xFFFF) {
            const offset = decoded.code_point - 0x10000;
            units[index] = @intCast(0xD800 + (offset >> 10));
            units[index + 1] = @intCast(0xDC00 + (offset & 0x3FF));
            index += 2;
        } else {
            units[index] = @intCast(decoded.code_point);
            index += 1;
        }
    }
    assert(index == length);
    return value_of_string(string);
}

//
// One code point decoded from WTF-8 and how many bytes it took.
//
pub const DecodedCodePoint = struct {
    code_point: u21,
    byte_count: u32,
};

//
// Decodes the code point at the start of `bytes`, accepting encoded surrogates. Returns U+FFFD
// for one byte when the bytes start no valid sequence.
//
pub fn decode_wtf8(bytes: []const u8) DecodedCodePoint {
    assert(bytes.len > 0);
    const first = bytes[0];
    const replacement: DecodedCodePoint = .{
        .code_point = 0xFFFD,
        .byte_count = 1,
    };
    if (first < 0x80) {
        return .{
            .code_point = first,
            .byte_count = 1,
        };
    }
    var count: u32 = 0;
    var code_point: u21 = 0;
    var minimum: u21 = 0;
    if (first & 0xE0 == 0xC0) {
        count = 2;
        code_point = first & 0x1F;
        minimum = 0x80;
    } else if (first & 0xF0 == 0xE0) {
        count = 3;
        code_point = first & 0x0F;
        minimum = 0x800;
    } else if (first & 0xF8 == 0xF0) {
        count = 4;
        code_point = first & 0x07;
        minimum = 0x10000;
    } else {
        return replacement;
    }
    if (bytes.len < count) {
        return replacement;
    }
    for (bytes[1..count]) |continuation| {
        if (continuation & 0xC0 != 0x80) {
            return replacement;
        }
        code_point = (code_point << 6) | (continuation & 0x3F);
    }
    if (code_point < minimum) {
        return replacement;
    }
    if (code_point > 0x10FFFF) {
        return replacement;
    }
    return .{
        .code_point = code_point,
        .byte_count = count,
    };
}

//
// Returns the length in code units of a string value, flat or rope.
//
pub fn length_of(value: Value) u32 {
    assert(value_module.is_string(value));
    const cell = value_module.pointer_of(value);
    const header: *const CellHeader = @ptrFromInt(cell);
    if (header.kind == .rope) {
        const rope: *const RopeCell = @ptrFromInt(cell);
        return rope.length;
    }
    const string: *const StringCell = @ptrFromInt(cell);
    return string.length;
}

//
// Returns the flat string cell of a string value, flattening a rope the first time.
//
pub fn flat_of(rt: *Runtime, value: Value) *StringCell {
    assert(value_module.is_string(value));
    const cell = value_module.pointer_of(value);
    const header: *const CellHeader = @ptrFromInt(cell);
    if (header.kind == .string) {
        return @ptrFromInt(cell);
    }
    assert(header.kind == .rope);
    const rope: *RopeCell = @ptrFromInt(cell);
    if (rope.right == value_module.empty_value) {
        return @ptrFromInt(value_module.pointer_of(rope.left));
    }
    const flat = __flat_of_flatten(rt, rope);
    rope.left = value_of_string(flat);
    rope.right = value_module.empty_value;
    return flat;
}

//
// Copies a rope's units into one new flat string. The halves are walked with an explicit stack
// of pending right halves, so a deep rope takes no native recursion.
//
pub fn __flat_of_flatten(rt: *Runtime, rope: *RopeCell) *StringCell {
    const wide = is_wide_tree(rt, value_of_rope(rope));
    const flat = allocate_string(rt, rope.length, wide);
    var pending: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer pending.deinit(gpa);

    var position: u32 = 0;
    var current: Value = value_of_rope(rope);
    while (true) {
        const cell = value_module.pointer_of(current);
        const header: *const CellHeader = @ptrFromInt(cell);
        if (header.kind == .rope) {
            const inner: *const RopeCell = @ptrFromInt(cell);
            if (inner.right == value_module.empty_value) {
                current = inner.left;
                continue;
            }
            pending.append(gpa, inner.right) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
            current = inner.left;
            continue;
        }
        const piece: *StringCell = @ptrFromInt(cell);
        copy_units(flat, position, piece);
        position += piece.length;
        current = pending.pop() orelse break;
    }
    assert(position == rope.length);
    return flat;
}

//
// Returns the value of a rope cell.
//
pub fn value_of_rope(rope: *const RopeCell) Value {
    return value_module.from_pointer(value_module.tag_string, @intFromPtr(rope));
}

//
// Returns whether any flat string in a string's tree is wide, so its flattening must be wide.
//
pub fn is_wide_tree(rt: *Runtime, value: Value) bool {
    var pending: std.ArrayList(Value) = .empty;
    const gpa = runtime_state.system_allocator(rt);
    defer pending.deinit(gpa);

    var current = value;
    while (true) {
        const cell = value_module.pointer_of(current);
        const header: *const CellHeader = @ptrFromInt(cell);
        if (header.kind == .rope) {
            const rope: *const RopeCell = @ptrFromInt(cell);
            if (rope.right != value_module.empty_value) {
                pending.append(gpa, rope.right) catch {
                    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                };
            }
            current = rope.left;
            continue;
        }
        if (header.kind_bits & kind_bit_wide != 0) {
            return true;
        }
        current = pending.pop() orelse return false;
    }
}

//
// Copies the units of `source` into `target` from unit `position`, widening as needed.
//
pub fn copy_units(target: *StringCell, position: u32, source: *StringCell) void {
    assert(position + source.length <= target.length);
    const target_wide = target.header.kind_bits & kind_bit_wide != 0;
    const source_wide = source.header.kind_bits & kind_bit_wide != 0;
    if (!target_wide) {
        assert(!source_wide);
        @memcpy(latin1_units_of(target)[position..][0..source.length], latin1_units_of(source));
        return;
    }
    const target_units = utf16_units_of(target)[position..][0..source.length];
    if (source_wide) {
        @memcpy(target_units, utf16_units_of(source));
        return;
    }
    for (latin1_units_of(source), 0..) |byte, index| {
        target_units[index] = byte;
    }
}

//
// Returns the units of a string value.
//
pub fn units_of(rt: *Runtime, value: Value) Units {
    const flat = flat_of(rt, value);
    if (flat.header.kind_bits & kind_bit_wide != 0) {
        return .{
            .latin1 = null,
            .utf16 = utf16_units_of(flat),
        };
    }
    return .{
        .latin1 = latin1_units_of(flat),
        .utf16 = null,
    };
}

//
// Returns the unit at an index of a flat string's units.
//
pub fn unit_at(units: Units, index: usize) u16 {
    if (units.latin1) |bytes| {
        return bytes[index];
    }
    return units.utf16.?[index];
}

//
// Returns how many units a flat string's units has.
//
pub fn units_length(units: Units) usize {
    if (units.latin1) |bytes| {
        return bytes.len;
    }
    return units.utf16.?.len;
}

//
// Joins two strings. Throws a RangeError when the result would be longer than length_max.
//
pub fn concat(rt: *Runtime, left: Value, right: Value) Thrown!Value {
    const left_length = length_of(left);
    const right_length = length_of(right);
    if (left_length == 0) {
        return right;
    }
    if (right_length == 0) {
        return left;
    }
    const total = @as(u64, left_length) + right_length;
    if (total > length_max) {
        return errors.throw_range_error(rt, "Invalid string length");
    }
    if (total < rope_length_min) {
        const left_flat = flat_of(rt, left);
        const right_flat = flat_of(rt, right);
        const wide = (left_flat.header.kind_bits | right_flat.header.kind_bits) & kind_bit_wide != 0;
        const result = allocate_string(rt, @intCast(total), wide);
        copy_units(result, 0, left_flat);
        copy_units(result, left_length, right_flat);
        return value_of_string(result);
    }
    const cell = heap_module.allocate_cell(rt, @sizeOf(RopeCell), .rope);
    const rope: *RopeCell = @ptrFromInt(cell);
    rope.length = @intCast(total);
    rope.left = left;
    rope.right = right;
    return value_of_rope(rope);
}

//
// Returns a string of the units from `start` up to `end`.
//
pub fn substring(rt: *Runtime, value: Value, start: u32, end: u32) Value {
    assert(start <= end);
    assert(end <= length_of(value));
    if (start == 0 and end == length_of(value)) {
        return value;
    }
    const units = units_of(rt, value);
    if (units.latin1) |bytes| {
        return string_from_latin1(rt, bytes[start..end]);
    }
    return string_from_utf16(rt, units.utf16.?[start..end]);
}

//
// Returns whether two strings have the same units.
//
pub fn equals(rt: *Runtime, left: Value, right: Value) bool {
    if (left == right) {
        return true;
    }
    if (length_of(left) != length_of(right)) {
        return false;
    }
    const left_flat = flat_of(rt, left);
    const right_flat = flat_of(rt, right);
    if (left_flat.header.kind_bits & kind_bit_interned != 0) {
        if (right_flat.header.kind_bits & kind_bit_interned != 0) {
            return left_flat == right_flat;
        }
    }
    return compare(rt, left, right) == .eq;
}

//
// Compares two strings unit by unit, as the relational operators and sort do.
//
pub fn compare(rt: *Runtime, left: Value, right: Value) std.math.Order {
    const left_units = units_of(rt, left);
    const right_units = units_of(rt, right);
    if (left_units.latin1) |left_bytes| {
        if (right_units.latin1) |right_bytes| {
            return std.mem.order(u8, left_bytes, right_bytes);
        }
    }
    const left_length = units_length(left_units);
    const right_length = units_length(right_units);
    const shared = @min(left_length, right_length);
    for (0..shared) |index| {
        const left_unit = unit_at(left_units, index);
        const right_unit = unit_at(right_units, index);
        if (left_unit != right_unit) {
            return std.math.order(left_unit, right_unit);
        }
    }
    return std.math.order(left_length, right_length);
}

//
// Returns the hash of a string's units, computed once and kept in its flat cell. The same units
// hash the same whether stored narrow or wide.
//
pub fn hash_of(rt: *Runtime, value: Value) u32 {
    const flat = flat_of(rt, value);
    if (flat.hash != 0) {
        return flat.hash;
    }
    var hash: u32 = 2166136261;
    const units = units_of(rt, value);
    for (0..units_length(units)) |index| {
        const unit = unit_at(units, index);
        hash = (hash ^ (unit & 0xFF)) *% 16777619;
        hash = (hash ^ (unit >> 8)) *% 16777619;
    }
    if (hash == 0) {
        hash = 1;
    }
    flat.hash = hash;
    return hash;
}

//
// Returns the hash the units of `bytes`, taken as Latin-1, have as a string, so the intern
// table can look up a Latin-1 constant without making a string.
//
pub fn hash_of_latin1(bytes: []const u8) u32 {
    var hash: u32 = 2166136261;
    for (bytes) |byte| {
        hash = (hash ^ byte) *% 16777619;
        hash = (hash ^ 0) *% 16777619;
    }
    if (hash == 0) {
        hash = 1;
    }
    return hash;
}

//
// Returns whether a string's units equal Latin-1 bytes.
//
pub fn equals_latin1(rt: *Runtime, value: Value, bytes: []const u8) bool {
    if (length_of(value) != bytes.len) {
        return false;
    }
    const units = units_of(rt, value);
    if (units.latin1) |own| {
        return std.mem.eql(u8, own, bytes);
    }
    for (units.utf16.?, bytes) |unit, byte| {
        if (unit != byte) {
            return false;
        }
    }
    return true;
}

//
// Appends a string's units to `output` as WTF-8, or as UTF-8 with each lone surrogate replaced
// by U+FFFD when `replace_lone_surrogates` is set (console output, which a terminal reads as
// UTF-8). The output is owned by the caller.
//
pub fn append_utf8(
    rt: *Runtime,
    output: *std.ArrayList(u8),
    gpa: Allocator,
    value: Value,
    replace_lone_surrogates: bool,
) Allocator.Error!void {
    const units = units_of(rt, value);
    if (units.latin1) |bytes| {
        for (bytes) |byte| {
            try append_code_point(output, gpa, byte);
        }
        return;
    }
    const wide = units.utf16.?;
    var index: usize = 0;
    while (index < wide.len) {
        const unit = wide[index];
        index += 1;
        if (unit >= 0xD800 and unit <= 0xDBFF and index < wide.len) {
            const next = wide[index];
            if (next >= 0xDC00 and next <= 0xDFFF) {
                index += 1;
                const code_point: u21 = 0x10000 + ((@as(u21, unit) - 0xD800) << 10) + (next - 0xDC00);
                try append_code_point(output, gpa, code_point);
                continue;
            }
        }
        if (replace_lone_surrogates and unit >= 0xD800 and unit <= 0xDFFF) {
            try append_code_point(output, gpa, 0xFFFD);
            continue;
        }
        try append_code_point(output, gpa, unit);
    }
}

//
// Appends one code point to `output` as WTF-8.
//
pub fn append_code_point(output: *std.ArrayList(u8), gpa: Allocator, code_point: u21) Allocator.Error!void {
    if (code_point < 0x80) {
        try output.append(gpa, @intCast(code_point));
        return;
    }
    if (code_point < 0x800) {
        try output.appendSlice(gpa, &.{
            @intCast(0xC0 | (code_point >> 6)),
            @intCast(0x80 | (code_point & 0x3F)),
        });
        return;
    }
    if (code_point < 0x10000) {
        try output.appendSlice(gpa, &.{
            @intCast(0xE0 | (code_point >> 12)),
            @intCast(0x80 | ((code_point >> 6) & 0x3F)),
            @intCast(0x80 | (code_point & 0x3F)),
        });
        return;
    }
    assert(code_point <= 0x10FFFF);
    try output.appendSlice(gpa, &.{
        @intCast(0xF0 | (code_point >> 18)),
        @intCast(0x80 | ((code_point >> 12) & 0x3F)),
        @intCast(0x80 | ((code_point >> 6) & 0x3F)),
        @intCast(0x80 | (code_point & 0x3F)),
    });
}

//
// Returns the array index a string is the canonical form of ("0" to "4294967294", no leading
// zeros), or null, so property keys that are array indexes are stored as numbers.
//
pub fn array_index_of(rt: *Runtime, value: Value) ?u32 {
    const length = length_of(value);
    if (length == 0) {
        return null;
    }
    if (length > 10) {
        return null;
    }
    const units = units_of(rt, value);
    const bytes = units.latin1 orelse return null;
    return array_index_of_bytes(bytes);
}

//
// Returns the array index Latin-1 bytes are the canonical form of, or null.
//
pub fn array_index_of_bytes(bytes: []const u8) ?u32 {
    if (bytes.len == 0) {
        return null;
    }
    if (bytes.len > 10) {
        return null;
    }
    if (bytes[0] == '0') {
        if (bytes.len == 1) {
            return 0;
        }
        return null;
    }
    var number: u64 = 0;
    for (bytes) |byte| {
        if (byte < '0' or byte > '9') {
            return null;
        }
        number = number * 10 + (byte - '0');
    }
    if (number > 4294967294) {
        return null;
    }
    return @intCast(number);
}

test {
    _ = @import("string.test.zig");
}

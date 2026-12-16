//
// Built-in area: Intl.Segmenter (ECMA-402 18). Splits a string into grapheme clusters, words or
// sentences. The boundaries come from unicode-segmentation.zig, which follows ICU's root break
// rules; jsn has English data only (intl.zig), so every locale gets those rules. Three classes
// of object take part: the Segmenter, the Segments of one string that segment() returns, and
// the iterator over them; each keeps its slots in the fields of an IntlObject. docs/intl.md
// describes them.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const generator = @import("../generator.zig");
const intl = @import("intl.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const segmentation = @import("../unicode-segmentation.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The fields of a Segmenter.
//
pub const field = struct {
    pub const locale = 0;
    pub const granularity = 1;
    pub const count = 2;
};

//
// The fields of a Segments object and of its iterator: the Segmenter's granularity, the string
// and, for the iterator, where the next segment starts.
//
pub const segments_field = struct {
    pub const granularity = 0;
    pub const string = 1;
    pub const position = 2;
    pub const count = 3;
};

const granularity_names = [_][]const u8{ "grapheme", "word", "sentence" };

pub fn install(rt: *Runtime) Value {
    const prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const constructor = define.create_constructor(rt, construct, "Segmenter", 0, prototype, 0);
    _ = define.define_method(rt, constructor, "supportedLocalesOf", supported_locales_of, 1);
    _ = define.define_method(rt, prototype, "resolvedOptions", resolved_options, 0);
    _ = define.define_method(rt, prototype, "segment", segment, 1);
    define.define_string_tag(rt, prototype, "Intl.Segmenter");
    define.set_intrinsic(rt, .intl_segmenter_prototype, prototype);

    const writable_configurable = property_table.attribute.writable | property_table.attribute.configurable;
    const segments_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    _ = define.define_method(rt, segments_prototype, "containing", containing, 1);
    _ = define.define_symbol_method(rt, segments_prototype, .iterator, segments_iterator, 0, writable_configurable);
    define.set_intrinsic(rt, .intl_segments_prototype, segments_prototype);

    const iterator_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .iterator_prototype));
    _ = define.define_method(rt, iterator_prototype, "next", iterator_next, 0);
    define.define_string_tag(rt, iterator_prototype, "Segmenter String Iterator");
    define.set_intrinsic(rt, .intl_segment_iterator_prototype, iterator_prototype);
    return constructor;
}

//
// new Intl.Segmenter(locales, options).
//
pub fn construct(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    if (call.new_target == undefined_value) {
        return intl.throw_requires_new(rt, "Segmenter");
    }
    const made = try intl.create_service_object(rt, .intl_segmenter, call.new_target, .intl_segmenter_prototype, field.count);
    const gpa = runtime_state.system_allocator(rt);
    var requested = try intl.canonicalize_locale_list(rt, argument(call, 0));
    defer requested.deinit(gpa);
    const options = try intl.get_options_object(rt, argument(call, 1));
    try intl.read_locale_matcher(rt, options, "Intl.Segmenter");
    const resolved = intl.resolve_locale(&requested, &.{});
    const granularity = try intl.get_string_option(rt, options, "granularity", &granularity_names, "Intl.Segmenter") orelse 0;
    const fields = intl.fields_of(made);
    fields[field.locale] = string.string_from_latin1(rt, resolved.locale());
    fields[field.granularity] = value_module.from_number(@floatFromInt(granularity));
    return made;
}

//
// Intl.Segmenter.supportedLocalesOf(locales, options).
//
pub fn supported_locales_of(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return intl.supported_locales_of(rt, call, "Intl.Segmenter.supportedLocalesOf");
}

fn granularity_of(fields: []const Value, index: usize) segmentation.Granularity {
    return @enumFromInt(@as(u2, @intFromFloat(value_module.to_number_unchecked(fields[index]))));
}

//
// Intl.Segmenter.prototype.resolvedOptions().
//
pub fn resolved_options(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const segmenter = try intl.require_service(rt, call.this, .intl_segmenter, "Intl.Segmenter.prototype.resolvedOptions");
    const fields = intl.fields_of(segmenter);
    const result = object.create_plain_object(rt);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "locale"), fields[field.locale]);
    const granularity = @intFromEnum(granularity_of(fields, field.granularity));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "granularity"), string.string_from_latin1(rt, granularity_names[granularity]));
    return result;
}

//
// Intl.Segmenter.prototype.segment(string): the Segments of the string.
//
pub fn segment(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const segmenter = try intl.require_service(rt, call.this, .intl_segmenter, "Intl.Segmenter.prototype.segment");
    const text = try conversions.to_string(rt, argument(call, 0));
    const made = try intl.create_service_object(rt, .intl_segments, undefined_value, .intl_segments_prototype, segments_field.count);
    const fields = intl.fields_of(made);
    fields[segments_field.granularity] = intl.fields_of(segmenter)[field.granularity];
    fields[segments_field.string] = text;
    fields[segments_field.position] = value_module.from_number(0);
    return made;
}

//
// The code units of a string, as unicode-segmentation.zig reads them.
//
const Text = struct {
    units: string.Units,
    len: usize,

    pub fn at(self: Text, index: usize) u16 {
        return string.unit_at(self.units, index);
    }
};

fn text_of(rt: *Runtime, value: Value) Text {
    return .{ .units = string.units_of(rt, value), .len = string.length_of(value) };
}

//
// CreateSegmentDataObject: { segment, index, input } and, for words, isWordLike.
//
fn segment_data(rt: *Runtime, granularity: segmentation.Granularity, input: Value, start: usize, end: usize) Thrown!Value {
    const result = object.create_plain_object(rt);
    const piece = string.substring(rt, input, @intCast(start), @intCast(end));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "segment"), piece);
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "index"), value_module.from_number(@floatFromInt(start)));
    try object.create_data_property_or_throw(rt, result, define.key_of(rt, "input"), input);
    if (granularity == .word) {
        const status = segmentation.word_status(text_of(rt, input), start, end);
        const word_like = value_module.from_boolean(segmentation.is_word_like(status));
        try object.create_data_property_or_throw(rt, result, define.key_of(rt, "isWordLike"), word_like);
    }
    return result;
}

//
// %IntlSegmentsPrototype%.containing(index): the segment that holds the code unit at `index`.
//
pub fn containing(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const segments = try intl.require_service(rt, call.this, .intl_segments, "%Segments.prototype%.containing");
    const fields = intl.fields_of(segments);
    const input = fields[segments_field.string];
    const granularity = granularity_of(fields, segments_field.granularity);
    const index = try conversions.to_integer_or_infinity(rt, argument(call, 0));
    const length = string.length_of(input);
    if (index < 0 or index >= @as(f64, @floatFromInt(length))) {
        return undefined_value;
    }
    const text = text_of(rt, input);
    const start = segmentation.previous_boundary(text, granularity, @intFromFloat(index));
    const end = segmentation.next_boundary(text, granularity, start);
    return segment_data(rt, granularity, input, start, end);
}

//
// %IntlSegmentsPrototype%[Symbol.iterator](): an iterator over the segments.
//
pub fn segments_iterator(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const segments = try intl.require_service(rt, call.this, .intl_segments, "%SegmentIsPrototype%[@@iterator]");
    const made = try intl.create_service_object(rt, .intl_segment_iterator, undefined_value, .intl_segment_iterator_prototype, segments_field.count);
    const fields = intl.fields_of(made);
    const from = intl.fields_of(segments);
    fields[segments_field.granularity] = from[segments_field.granularity];
    fields[segments_field.string] = from[segments_field.string];
    fields[segments_field.position] = value_module.from_number(0);
    return made;
}

//
// %IntlSegmentIteratorPrototype%.next().
//
pub fn iterator_next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const iterator = try intl.require_service(rt, call.this, .intl_segment_iterator, "%SegmentIterator.prototype%.next");
    const fields = intl.fields_of(iterator);
    const input = fields[segments_field.string];
    const granularity = granularity_of(fields, segments_field.granularity);
    const start: usize = @intFromFloat(value_module.to_number_unchecked(fields[segments_field.position]));
    const length = string.length_of(input);
    if (start >= length) {
        return generator.create_iter_result(rt, undefined_value, true);
    }
    const end = segmentation.next_boundary(text_of(rt, input), granularity, start);
    fields[segments_field.position] = value_module.from_number(@floatFromInt(end));
    return generator.create_iter_result(rt, try segment_data(rt, granularity, input, start, end), false);
}

test {
    _ = @import("intl-segmenter.test.zig");
    _ = @import("../unicode-segmentation.zig");
}

//
// Implements Bun.TOML: parse, which makes JavaScript values of the document that tomlc17, an
// unmodified C library (build.zig's link_tomlc17), reads, and stringify, a port of Bun 1.4.5's
// src/runtime/api/TOMLObject.rs.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const date_module = @import("date.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const temporal_instant = @import("temporal-instant.zig");
const temporal_plain_date = @import("temporal-plain-date.zig");
const temporal_plain_date_time = @import("temporal-plain-date-time.zig");
const temporal_plain_time = @import("temporal-plain-time.zig");
const temporal_zoned_date_time = @import("temporal-zoned-date-time.zig");
const text_format = @import("bun-text-format.zig");
const value_module = @import("../value.zig");

const MessageText = errors.MessageText;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// toml_type_t: what a value of a TOML document is.
//
pub const DatumType = enum(c_int) {
    unknown = 0,
    string,
    int64,
    fp64,
    boolean,
    date,
    time,
    datetime,
    datetimetz,
    array,
    table,
};

//
// toml_datum_t: a value of a TOML document.
//
pub const Datum = extern struct {
    //
    // What the value is, which says the field of `u` that holds it.
    //
    type: DatumType,

    //
    // tomlc17's own flags.
    //
    flag: u32,

    //
    // The line of the value, from 1.
    //
    lineno: c_int,

    //
    // The column of the value, from 1.
    //
    colno: c_int,

    //
    // The document's name, null as none is given.
    //
    source: ?[*:0]const u8,

    //
    // The value.
    //
    u: extern union {
        str: extern struct {
            ptr: [*]const u8,
            len: c_int,
        },
        int64: i64,
        fp64: f64,
        boolean: bool,
        ts: extern struct {
            year: i16,
            month: i16,
            day: i16,
            hour: i16,
            minute: i16,
            second: i16,
            usec: i32,
            tz: i16,
        },
        arr: extern struct {
            size: i32,
            elem: [*]const Datum,
        },
        tab: extern struct {
            size: i32,
            key: [*]const [*]const u8,
            len: [*]const c_int,
            value: [*]const Datum,
        },
    },
};

//
// toml_result_t: what toml_parse gives.
//
pub const ParseResult = extern struct {
    //
    // Whether the document is TOML.
    //
    ok: bool,

    //
    // The document's table.
    //
    toptab: Datum,

    //
    // What is wrong with the document, ended by a zero.
    //
    errmsg: [200]u8,

    //
    // tomlc17's memory.
    //
    internal: ?*anyopaque,
};

//
// tomlc17's parser. The result goes back with toml_free.
//
pub extern fn toml_parse(source: [*]const u8, length: c_int) ParseResult;

//
// Frees a result of toml_parse.
//
pub extern fn toml_free(result: ParseResult) void;

//
// The start of every message of parse's SyntaxErrors.
//
pub const parse_prefix = "TOML Parse error: ";

//
// The largest integer a JavaScript number holds exactly.
//
pub const max_safe_integer: i64 = (1 << 53) - 1;

//
// The message for an object written inside itself.
//
pub const circular_message = "Converting circular structure to TOML";

//
// Defines Bun.TOML, an object with parse and stringify, on `bun`.
//
pub fn define_toml(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const toml = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, toml, "parse", parse, 1, state, true);
    _ = node_shared.define_method_on(rt, toml, "stringify", stringify, 3, state, true);
    node_modules.define_enumerable(rt, bun, "TOML", toml);
}

//
// Bun.TOML.parse(input): the table of a TOML document as a plain object.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const input = try text_format.read_input(rt, argument(call, 0));
    defer allocator.free(input.bytes);
    if (input.bytes.len > std.math.maxInt(c_int)) {
        return text_format.throw_parse_error(rt, parse_prefix, "the document is too large");
    }
    const result = toml_parse(input.bytes.ptr, @intCast(input.bytes.len));
    defer toml_free(result);
    if (!result.ok) {
        const message = std.mem.sliceTo(&result.errmsg, 0);
        return text_format.throw_parse_error(rt, parse_prefix, message);
    }
    return value_of_datum(rt, &result.toptab);
}

//
// Returns the JavaScript value of a TOML value: a date or a time is a Temporal object, and an
// integer a JavaScript number cannot hold exactly is a SyntaxError.
//
pub fn value_of_datum(rt: *Runtime, datum: *const Datum) Thrown!Value {
    try stack_limit.check_stack(rt);
    switch (datum.type) {
        .string => {
            const text = datum.u.str;
            return node_url.value_of_utf8(rt, text.ptr[0..@intCast(text.len)]);
        },
        .int64 => {
            const integer = datum.u.int64;
            if (@abs(integer) > max_safe_integer) {
                return text_format.throw_parse_error(rt, parse_prefix, "Integer cannot be " ++
                    "losslessly represented as a JavaScript number; " ++
                    "it must be within +/-(2^53 - 1)");
            }
            return value_module.from_number(@floatFromInt(integer));
        },
        .fp64 => {
            return value_module.from_number(datum.u.fp64);
        },
        .boolean => {
            return value_module.from_boolean(datum.u.boolean);
        },
        .date, .time, .datetime, .datetimetz => {
            return temporal_of_datum(rt, datum);
        },
        .array => {
            const elements = datum.u.arr;
            const list = node_shared.make_array(rt);
            for (0..@intCast(elements.size)) |index| {
                const element = try value_of_datum(rt, &elements.elem[index]);
                _ = try node_shared.array_push(rt, list, element);
            }
            return list;
        },
        .table => {
            const table = datum.u.tab;
            const made = object.create_plain_object(rt);
            for (0..@intCast(table.size)) |index| {
                const name = table.key[index][0..@intCast(table.len[index])];
                const value = try value_of_datum(rt, &table.value[index]);
                const key = object.key_from_string(rt, node_url.value_of_utf8(rt, name));
                try object.create_data_property_or_throw(rt, made, key, value);
            }
            return made;
        },
        .unknown => {
            return text_format.throw_parse_error(rt, parse_prefix, "Unable to parse TOML");
        },
    }
}

//
// Returns the Temporal object of a TOML date or time: a Temporal.Instant with an offset, and
// without one a PlainDateTime, a PlainDate or a PlainTime, each from its text as Bun makes it.
//
pub fn temporal_of_datum(rt: *Runtime, datum: *const Datum) Thrown!Value {
    const ts = datum.u.ts;
    var buffer: [64]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    if (datum.type != .time) {
        writer.print("{d:0>4}-{d:0>2}-{d:0>2}", .{
            @abs(ts.year),
            @abs(ts.month),
            @abs(ts.day),
        }) catch unreachable;
    }
    if (datum.type != .date) {
        if (datum.type != .time) {
            writer.writeByte('T') catch unreachable;
        }
        writer.print("{d:0>2}:{d:0>2}:{d:0>2}.{d:0>6}", .{
            @abs(ts.hour),
            @abs(ts.minute),
            @abs(ts.second),
            @abs(ts.usec),
        }) catch unreachable;
    }
    if (datum.type == .datetimetz) {
        var sign: u8 = '+';
        if (ts.tz < 0) {
            sign = '-';
        }
        writer.print("{c}{d:0>2}:{d:0>2}", .{
            sign,
            @abs(ts.tz) / 60,
            @abs(ts.tz) % 60,
        }) catch unreachable;
    }
    const text = node_shared.text_value(rt, writer.buffered());
    const call: NativeCall = .{
        .callee = undefined_value,
        .this = undefined_value,
        .arguments = &.{text},
        .new_target = undefined_value,
    };
    return switch (datum.type) {
        .datetimetz => try temporal_instant.from(rt, &call),
        .datetime => try temporal_plain_date_time.from(rt, &call),
        .date => try temporal_plain_date.from(rt, &call),
        else => try temporal_plain_time.from(rt, &call),
    };
}

//
// Bun.TOML.stringify(value, replacer): a TOML document of an object, or undefined for a value
// JSON.stringify leaves out.
//
pub fn stringify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (text_format.is_skipped(value)) {
        return undefined_value;
    }
    if (!value_module.is_nullish(argument(call, 1))) {
        return text_format.throw_plain(
            rt,
            "TOML.stringify does not support the replacer argument",
        );
    }
    const root = try text_format.unwrap_boxed_primitive(rt, value);
    if (!value_module.is_object(root) or object.is_array(root) or date_module.is_date(root) or
        temporal_name(root) != null)
    {
        return text_format.throw_plain(rt, "TOML.stringify expects an object at the top level " ++
            "(a TOML document is a table)");
    }
    const allocator = node_url.allocator_of(rt);
    var stringifier: Stringifier = .{
        .builder = .empty,
        .visiting = .empty,
        .wrote = false,
    };
    defer stringifier.builder.deinit(allocator);
    defer stringifier.visiting.deinit(allocator);
    try mark_visiting(rt, &stringifier, root);
    try stringify_table_body(rt, &stringifier, root, null, false);
    return string.string_from_wtf8(rt, stringifier.builder.items);
}

//
// Stringifier: the document being written.
//
pub const Stringifier = struct {
    //
    // The document so far, in WTF-8.
    //
    builder: MessageText,

    //
    // The objects being written.
    //
    visiting: text_format.Visiting,

    //
    // Whether any line has been written, which puts a blank line before a header.
    //
    wrote: bool,
};

//
// Layout: how a property value is laid out in the document.
//
pub const Layout = enum {
    //
    // `key = value` among the current table's lines.
    //
    keyval,

    //
    // A [path.key] section.
    //
    table,

    //
    // A [[path.key]] section per element.
    //
    array_of_tables,

    //
    // Left out.
    //
    skip,
};

//
// Path: the header path of the table being written, a chain of keys on the stack.
//
pub const Path = struct {
    //
    // The path of the table around this one, null at the top.
    //
    parent: ?*const Path,

    //
    // The table's key, a string.
    //
    key: Value,
};

//
// mark_visiting: adds an object to those being written, or throws for a cycle.
//
pub fn mark_visiting(rt: *Runtime, stringifier: *Stringifier, value: Value) Thrown!void {
    return text_format.mark_visiting(rt, &stringifier.visiting, value, circular_message);
}

//
// Returns whether a value, out of its wrapper, is an object a table can hold.
//
pub fn is_plain_table(value: Value) bool {
    return value_module.is_object(value) and !object.is_array(value) and
        !date_module.is_date(value) and !object.is_callable(value) and
        temporal_name(value) == null;
}

//
// layout_of: decides the layout of a property value, reading an array's elements.
//
pub fn layout_of(rt: *Runtime, value: Value) Thrown!Layout {
    if (text_format.is_skipped(value)) {
        return .skip;
    }
    if (object.is_array(value)) {
        const length = try node_shared.array_length(rt, value);
        if (length == 0) {
            return .keyval;
        }
        for (0..length) |index| {
            const element = try node_shared.array_at(rt, value, index);
            if (!is_plain_table(try text_format.unwrap_boxed_primitive(rt, element))) {
                return .keyval;
            }
        }
        return .array_of_tables;
    }
    if (is_plain_table(value)) {
        return .table;
    }
    return .keyval;
}

//
// stringify_table_body: writes a table's `key = value` lines, then its sections, since a line
// after a header would belong to that header. `own_header` puts off the table's own header: a
// section inside it that comes first implies it.
//
pub fn stringify_table_body(
    rt: *Runtime,
    stringifier: *Stringifier,
    table: Value,
    path: ?*const Path,
    own_header: bool,
) Thrown!void {
    try stack_limit.check_stack(rt);
    var header_pending = own_header;

    // The lines.
    const line_keys = try object.own_property_keys(rt, table);
    var position: u64 = 0;
    while (try text_format.next_key(rt, table, line_keys, &position)) |key| {
        const given = try object.get_property(rt, table, key);
        const value = try text_format.unwrap_boxed_primitive(rt, given);
        const name = object.key_to_value(rt, key);
        if (value == value_module.null_value) {
            return throw_null_value(rt, name);
        }
        if (try layout_of(rt, value) != .keyval) {
            continue;
        }
        if (header_pending) {
            header_pending = false;
            append_header(rt, stringifier, path, false);
        }
        append_key_segment(rt, stringifier, name);
        errors.append_text(rt, &stringifier.builder, " = ");
        try stringify_inline_value(rt, stringifier, value);
        errors.append_text(rt, &stringifier.builder, "\n");
        stringifier.wrote = true;
    }

    // The sections, whose values are read again.
    const section_keys = try object.own_property_keys(rt, table);
    position = 0;
    while (try text_format.next_key(rt, table, section_keys, &position)) |key| {
        const given = try object.get_property(rt, table, key);
        const value = try text_format.unwrap_boxed_primitive(rt, given);
        const child: Path = .{
            .parent = path,
            .key = object.key_to_value(rt, key),
        };
        switch (try layout_of(rt, value)) {
            .keyval, .skip => {},
            .table => {
                header_pending = false;
                try mark_visiting(rt, stringifier, value);
                try stringify_table_body(rt, stringifier, value, &child, true);
                _ = stringifier.visiting.pop();
            },
            .array_of_tables => {
                header_pending = false;
                try mark_visiting(rt, stringifier, value);
                try stringify_array_of_tables(rt, stringifier, value, &child);
                _ = stringifier.visiting.pop();
            },
        }
    }

    // An empty table is only its header.
    if (header_pending) {
        append_header(rt, stringifier, path, false);
    }
}

//
// Writes a [[path]] section for each element of an array of tables, an Error for an element
// that is no longer a table.
//
pub fn stringify_array_of_tables(
    rt: *Runtime,
    stringifier: *Stringifier,
    list: Value,
    path: *const Path,
) Thrown!void {
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) : (index += 1) {
        const element = try node_shared.array_at(rt, list, index);
        const item = try text_format.unwrap_boxed_primitive(rt, element);
        if (!is_plain_table(item)) {
            return text_format.throw_plain(
                rt,
                "TOML.stringify cannot serialize a value that changed during serialization",
            );
        }
        try mark_visiting(rt, stringifier, item);
        append_header(rt, stringifier, path, true);
        try stringify_table_body(rt, stringifier, item, path, false);
        _ = stringifier.visiting.pop();
    }
}

//
// stringify_inline_value: writes a value on the right of `=` or inside an inline array or table.
// The value is out of its wrapper.
//
pub fn stringify_inline_value(
    rt: *Runtime,
    stringifier: *Stringifier,
    value: Value,
) Thrown!void {
    try stack_limit.check_stack(rt);
    const builder = &stringifier.builder;
    if (value_module.is_boolean(value)) {
        if (value == value_module.true_value) {
            errors.append_text(rt, builder, "true");
        } else {
            errors.append_text(rt, builder, "false");
        }
        return;
    }
    if (value_module.is_number(value)) {
        return append_number(rt, stringifier, value);
    }
    if (value_module.is_bigint(value)) {
        return text_format.throw_plain(rt, "TOML.stringify cannot serialize BigInt");
    }
    if (value_module.is_string(value)) {
        append_basic_quoted(rt, builder, value);
        return;
    }
    if (date_module.is_date(value)) {
        return append_datetime(rt, stringifier, value);
    }
    if (temporal_name(value)) |name| {
        return append_temporal(rt, stringifier, value, name);
    }
    try mark_visiting(rt, stringifier, value);
    if (object.is_array(value)) {
        try stringify_inline_array(rt, stringifier, value);
    } else {
        try stringify_inline_table(rt, stringifier, value);
    }
    _ = stringifier.visiting.pop();
}

//
// Writes an array as [a, b], an Error for an element TOML has no form for.
//
pub fn stringify_inline_array(
    rt: *Runtime,
    stringifier: *Stringifier,
    list: Value,
) Thrown!void {
    const builder = &stringifier.builder;
    errors.append_text(rt, builder, "[");
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) : (index += 1) {
        if (index > 0) {
            errors.append_text(rt, builder, ", ");
        }
        const element = try node_shared.array_at(rt, list, index);
        const item = try text_format.unwrap_boxed_primitive(rt, element);
        if (item == value_module.null_value or text_format.is_skipped(item)) {
            return throw_in_array(rt, item);
        }
        try stringify_inline_value(rt, stringifier, item);
    }
    errors.append_text(rt, builder, "]");
}

//
// Writes an object as { key = value }.
//
pub fn stringify_inline_table(
    rt: *Runtime,
    stringifier: *Stringifier,
    table: Value,
) Thrown!void {
    const builder = &stringifier.builder;
    const keys = try object.own_property_keys(rt, table);
    var position: u64 = 0;
    var first = true;
    while (try text_format.next_key(rt, table, keys, &position)) |key| {
        const given = try object.get_property(rt, table, key);
        const value = try text_format.unwrap_boxed_primitive(rt, given);
        if (text_format.is_skipped(value)) {
            continue;
        }
        const name = object.key_to_value(rt, key);
        if (value == value_module.null_value) {
            return throw_null_value(rt, name);
        }
        if (first) {
            errors.append_text(rt, builder, "{ ");
        } else {
            errors.append_text(rt, builder, ", ");
        }
        first = false;
        append_key_segment(rt, stringifier, name);
        errors.append_text(rt, builder, " = ");
        try stringify_inline_value(rt, stringifier, value);
    }
    if (first) {
        errors.append_text(rt, builder, "{}");
    } else {
        errors.append_text(rt, builder, " }");
    }
}

//
// append_header: [a.b.c] or [[a.b.c]], after a blank line when the document has content.
//
pub fn append_header(
    rt: *Runtime,
    stringifier: *Stringifier,
    path: ?*const Path,
    array_of_tables: bool,
) void {
    const builder = &stringifier.builder;
    if (stringifier.wrote) {
        errors.append_text(rt, builder, "\n");
    }
    if (array_of_tables) {
        errors.append_text(rt, builder, "[[");
    } else {
        errors.append_text(rt, builder, "[");
    }
    append_path(rt, stringifier, path);
    if (array_of_tables) {
        errors.append_text(rt, builder, "]]\n");
    } else {
        errors.append_text(rt, builder, "]\n");
    }
    stringifier.wrote = true;
}

//
// append_path: writes a path's keys from the outermost, with dots between them. The chain is
// walked once to count its keys and once for each key, so no key is kept outside the stack.
//
pub fn append_path(rt: *Runtime, stringifier: *Stringifier, path: ?*const Path) void {
    var count: usize = 0;
    var next = path;
    while (next) |link| {
        count += 1;
        next = link.parent;
    }
    for (0..count) |index| {
        var link = path.?;
        for (0..count - 1 - index) |_| {
            link = link.parent.?;
        }
        if (index > 0) {
            errors.append_text(rt, &stringifier.builder, ".");
        }
        append_key_segment(rt, stringifier, link.key);
    }
}

//
// append_key_segment: writes a key bare when TOML allows it, and quoted otherwise.
//
pub fn append_key_segment(rt: *Runtime, stringifier: *Stringifier, name: Value) void {
    if (is_bare_key(rt, name)) {
        errors.append_string(rt, &stringifier.builder, name);
    } else {
        append_basic_quoted(rt, &stringifier.builder, name);
    }
}

//
// append_number: writes a number so that TOML reads the same one: an integer a JavaScript number
// may not hold exactly is written as a float.
//
pub fn append_number(rt: *Runtime, stringifier: *Stringifier, value: Value) Thrown!void {
    const builder = &stringifier.builder;
    const number = value_module.to_number_unchecked(value);
    if (std.math.isNan(number)) {
        errors.append_text(rt, builder, "nan");
        return;
    }
    if (std.math.isInf(number)) {
        if (number < 0) {
            errors.append_text(rt, builder, "-inf");
        } else {
            errors.append_text(rt, builder, "inf");
        }
        return;
    }
    if (number == 0 and std.math.signbit(number)) {
        errors.append_text(rt, builder, "-0.0");
        return;
    }
    errors.append_string(rt, builder, try conversions.to_string(rt, value));
    const magnitude = @abs(number);
    if (@trunc(number) == number and magnitude > @as(f64, @floatFromInt(max_safe_integer)) and
        magnitude < 1e21)
    {
        errors.append_text(rt, builder, ".0");
    }
}

//
// append_datetime: writes a Date as a TOML offset date-time without the zeros that end its
// fraction, an Error for an invalid one or one whose year has not four digits.
//
pub fn append_datetime(rt: *Runtime, stringifier: *Stringifier, value: Value) Thrown!void {
    const time = try date_module.this_time_value(rt, value);
    if (std.math.isNan(time)) {
        return text_format.throw_plain(rt, "TOML.stringify cannot serialize an invalid Date");
    }
    const iso = try date_module.to_iso_string(rt, &method_call(value, &.{}));
    const text = node_url.utf8_of_string(rt, iso);
    defer node_url.allocator_of(rt).free(text);
    if (!std.ascii.isDigit(text[0])) {
        return text_format.throw_plain(
            rt,
            "TOML.stringify cannot serialize a Date outside years 0000-9999",
        );
    }
    var end: usize = 23;
    while (end > 20 and text[end - 1] == '0') {
        end -= 1;
    }
    if (end == 20) {
        end = 19;
    }
    errors.append_text(rt, &stringifier.builder, text[0..end]);
    errors.append_text(rt, &stringifier.builder, "Z");
}

//
// append_temporal: writes a Temporal object as the TOML date or time of its type, an Error for a
// type TOML has none for and for a year without four digits. A zoned date-time keeps its offset,
// or is written in UTC when the offset is not of whole minutes.
//
pub fn append_temporal(
    rt: *Runtime,
    stringifier: *Stringifier,
    value: Value,
    name: []const u8,
) Thrown!void {
    const options = object.create_plain_object(rt);
    const never = node_shared.text_value(rt, "never");
    node_modules.define_enumerable(rt, options, "calendarName", never);
    node_modules.define_enumerable(rt, options, "timeZoneName", never);
    const arguments = [_]Value{options};
    const call = method_call(value, &arguments);
    const written = switch (object_layout.class_of(value)) {
        .temporal_instant => try temporal_instant.to_string(rt, &method_call(value, &.{})),
        .temporal_plain_date_time => try temporal_plain_date_time.to_string(rt, &call),
        .temporal_plain_date => try temporal_plain_date.to_string(rt, &call),
        .temporal_plain_time => try temporal_plain_time.to_string(rt, &call),
        .temporal_zoned_date_time => try zoned_text(rt, value, &call),
        else => {
            var message: MessageText = .empty;
            defer message.deinit(node_url.allocator_of(rt));
            errors.append_text(rt, &message, "TOML.stringify cannot serialize ");
            errors.append_text(rt, &message, name);
            errors.append_text(rt, &message, " (it has no TOML representation)");
            return errors.throw_built(rt, .@"error", &message);
        },
    };
    if (!std.ascii.isDigit(@truncate(string.unit_at(string.units_of(rt, written), 0)))) {
        var message: MessageText = .empty;
        defer message.deinit(node_url.allocator_of(rt));
        errors.append_text(rt, &message, "TOML.stringify cannot serialize a ");
        errors.append_text(rt, &message, name);
        errors.append_text(rt, &message, " outside years 0000-9999");
        return errors.throw_built(rt, .@"error", &message);
    }
    errors.append_string(rt, &stringifier.builder, written);
}

//
// Returns the text of a Temporal.ZonedDateTime with its offset and no time zone, or of its
// instant when the offset is not of whole minutes, which TOML cannot write.
//
pub fn zoned_text(rt: *Runtime, value: Value, call: *const NativeCall) Thrown!Value {
    const offset = value_module.to_number_unchecked(
        try temporal_zoned_date_time.get_offset_nanoseconds(rt, call),
    );
    if (@rem(offset, 60_000_000_000) == 0) {
        return temporal_zoned_date_time.to_string(rt, call);
    }
    const instant = try temporal_zoned_date_time.to_instant(rt, &method_call(value, &.{}));
    return temporal_instant.to_string(rt, &method_call(instant, &.{}));
}

//
// Returns the call of a method on `this` with `arguments`.
//
pub fn method_call(this: Value, arguments: []const Value) NativeCall {
    return .{
        .callee = undefined_value,
        .this = this,
        .arguments = arguments,
        .new_target = undefined_value,
    };
}

//
// err_null_value: throws the Error for a null, naming its key.
//
pub fn throw_null_value(rt: *Runtime, key: Value) Thrown {
    return text_format.throw_named(
        rt,
        "TOML cannot represent null (key '",
        key,
        "'); remove the key or use a sentinel value",
    );
}

//
// err_in_array: throws the Error for an array element TOML cannot write.
//
pub fn throw_in_array(rt: *Runtime, value: Value) Thrown {
    if (value == value_module.null_value) {
        return text_format.throw_plain(rt, "TOML cannot represent null in an array");
    }
    if (value == undefined_value) {
        return text_format.throw_plain(rt, "TOML cannot represent undefined in an array");
    }
    if (value_module.is_symbol(value)) {
        return text_format.throw_plain(rt, "TOML cannot represent a symbol in an array");
    }
    return text_format.throw_plain(rt, "TOML cannot represent a function in an array");
}

//
// temporal_name: the name of a Temporal object's type, or null for any other value.
//
pub fn temporal_name(value: Value) ?[]const u8 {
    if (!value_module.is_object(value)) {
        return null;
    }
    return switch (object_layout.class_of(value)) {
        .temporal_instant => "Temporal.Instant",
        .temporal_plain_date_time => "Temporal.PlainDateTime",
        .temporal_plain_date => "Temporal.PlainDate",
        .temporal_plain_time => "Temporal.PlainTime",
        .temporal_zoned_date_time => "Temporal.ZonedDateTime",
        .temporal_plain_year_month => "Temporal.PlainYearMonth",
        .temporal_plain_month_day => "Temporal.PlainMonthDay",
        .temporal_duration => "Temporal.Duration",
        else => null,
    };
}

//
// is_bare_key: whether a key is made only of ASCII letters, digits, dashes and underscores.
//
pub fn is_bare_key(rt: *Runtime, name: Value) bool {
    const units = string.units_of(rt, name);
    const length = string.units_length(units);
    if (length == 0) {
        return false;
    }
    for (0..length) |index| {
        const unit = string.unit_at(units, index);
        if (unit >= 0x80) {
            return false;
        }
        const byte: u8 = @intCast(unit);
        if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '_') {
            return false;
        }
    }
    return true;
}

//
// append_basic_quoted_to: writes a TOML basic string, with a lone surrogate as U+FFFD.
//
pub fn append_basic_quoted(rt: *Runtime, builder: *MessageText, text: Value) void {
    errors.append_text(rt, builder, "\"");
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) {
        const read = text_format.code_point_at(units, index);
        index += read.width;
        switch (read.value) {
            0x08 => errors.append_text(rt, builder, "\\b"),
            0x09 => errors.append_text(rt, builder, "\\t"),
            0x0a => errors.append_text(rt, builder, "\\n"),
            0x0c => errors.append_text(rt, builder, "\\f"),
            0x0d => errors.append_text(rt, builder, "\\r"),
            '"' => errors.append_text(rt, builder, "\\\""),
            '\\' => errors.append_text(rt, builder, "\\\\"),
            0x00...0x07, 0x0b, 0x0e...0x1f, 0x7f => {
                const digits = std.fmt.hex(@as(u8, @intCast(read.value)));
                errors.append_text(rt, builder, "\\u00");
                errors.append_text(rt, builder, &digits);
            },
            0xd800...0xdfff => errors.append_text(rt, builder, "\u{fffd}"),
            else => {
                var bytes: [4]u8 = undefined;
                const count = std.unicode.utf8Encode(read.value, &bytes) catch unreachable;
                errors.append_text(rt, builder, bytes[0..count]);
            },
        }
    }
    errors.append_text(rt, builder, "\"");
}

test {
    _ = @import("bun-toml.test.zig");
}

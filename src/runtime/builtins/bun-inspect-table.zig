//
// Implements Bun.inspect.table: collects the rows and columns of an iterable or an object, ported
// from TablePrinter in Bun 1.4.5's src/jsc/ConsoleObject.rs and inspect_table in
// src/runtime/api/BunObject.rs. bun-inspect.zig prints each cell and bun-inspect-text.zig lays the
// table out.
//

const std = @import("std");
const bun_ansi_width = @import("bun-ansi-width.zig");
const bun_inspect = @import("bun-inspect.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const inspect_module = @import("../inspect.zig");
const iteration = @import("../iteration.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const text_module = @import("bun-inspect-text.zig");
const value_module = @import("../value.zig");

const Cell = text_module.Cell;
const Formatter = bun_inspect.Formatter;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Table = text_module.Table;
const Text = std.ArrayList(u8);
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const out_of_memory = inspect_module.out_of_memory;
const undefined_value = value_module.undefined_value;

//
// The depth a table's cells print to.
//
pub const table_depth: u32 = 5;

//
// What collecting a table reads: the table, the formatter of its cells, whether its data is a Map
// and the array of the column names given, or undefined.
//
pub const Collector = struct {
    table: *Table,
    formatter: *Formatter,
    is_map: bool,
    names: Value,
};

//
// Bun.inspect.table(data, properties, options): the table's text, empty for no object.
//
pub fn table_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const data = argument(call, 0);
    if (!value_module.is_object(data)) {
        return string.string_from_latin1(rt, "");
    }
    var properties = argument(call, 1);
    var options = argument(call, 2);
    if (!object.is_array(properties)) {
        options = properties;
        properties = undefined_value;
    }
    const gpa = runtime_state.system_allocator(rt);
    var formatter: Formatter = .{ .max_depth = table_depth, .single_line = true };
    defer formatter.visited.deinit(gpa);
    if (value_module.is_object(options)) {
        try bun_inspect.read_options(rt, &formatter, options, undefined_value);
    }
    formatter.depth = @min(formatter.max_depth, table_depth);
    formatter.max_depth = table_depth;
    var table: Table = .{};
    defer text_module.deinit_table(gpa, &table);
    var collector: Collector = .{
        .table = &table,
        .formatter = &formatter,
        .is_map = object_layout.is_class(data, .map) or object_layout.is_class(data, .weak_map),
        .names = undefined_value,
    };
    add_column(rt, &table, string.string_from_latin1(rt, " "));
    if (collector.is_map) {
        add_column(rt, &table, string.string_from_latin1(rt, "Key"));
    }
    if (properties != undefined_value) {
        collector.names = node_shared.make_array(rt);
        const count = try node_shared.array_length(rt, properties);
        for (0..count) |index| {
            const given = try node_shared.array_at(rt, properties, index);
            const name = try conversions.to_string(rt, given);
            _ = try node_shared.array_push(rt, collector.names, name);
            add_column(rt, &table, name);
        }
    }
    try collect_rows(rt, &collector, data);
    var values_column = table.columns.items.len;
    if (table.values_width) |width| {
        add_column(rt, &table, string.string_from_latin1(rt, "Values"));
        table.columns.items[values_column].width = width;
    } else {
        values_column += 1;
    }
    var text: Text = .empty;
    defer text.deinit(gpa);
    if (formatter.colors) {
        text_module.append_table(gpa, &text, &table, values_column, true) catch {
            out_of_memory(rt);
        };
    } else {
        text_module.append_table(gpa, &text, &table, values_column, false) catch {
            out_of_memory(rt);
        };
    }
    return string.string_from_wtf8(rt, text.items);
}

//
// Adds a column with a name.
//
pub fn add_column(rt: *Runtime, table: *Table, name: Value) void {
    const gpa = runtime_state.system_allocator(rt);
    const start = table.cell_text.items.len;
    bun_inspect.append_text(rt, &table.cell_text, name);
    table.columns.append(gpa, .{ .name = cell_from(rt, table, start) }) catch {
        out_of_memory(rt);
    };
}

//
// Returns the cell of the text added to a table from `start` on.
//
pub fn cell_from(rt: *Runtime, table: *const Table, start: usize) Cell {
    const added = table.cell_text.items[start..];
    return .{ .offset = start, .length = added.len, .width = visible_width(rt, added) };
}

//
// Returns the terminal columns a text takes without its escape sequences
// (visible_width_exclude_ansi_colors).
//
pub fn visible_width(rt: *Runtime, text: []const u8) u64 {
    const gpa = runtime_state.system_allocator(rt);
    const units = std.unicode.wtf8ToWtf16LeAlloc(gpa, text) catch |failure| switch (failure) {
        error.OutOfMemory => out_of_memory(rt),
        error.InvalidWtf8 => unreachable,
    };
    defer gpa.free(units);
    return bun_ansi_width.utf16_width(units, true, false);
}

//
// Collects a row for each value of an iterable, keyed by its position, or for each own property
// of another object, keyed by its name.
//
pub fn collect_rows(rt: *Runtime, collector: *Collector, data: Value) Thrown!void {
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    const method = try object.get_property(rt, data, iterator_key);
    if (!object.is_callable(method)) {
        const keys = try inspect_module.own_enumerable_keys(rt, data, .ordinary);
        for (0..keys.count) |position| {
            const key = object.keys_of(keys)[position];
            if (value_module.is_symbol(key)) {
                continue;
            }
            const value = try object.get_property(rt, data, key);
            const start = collector.table.cell_text.items.len;
            bun_inspect.append_text(rt, &collector.table.cell_text, object.key_to_value(rt, key));
            try collect_row(rt, collector, cell_from(rt, collector.table, start), value);
        }
        return;
    }
    const record = try iteration.get_iterator(rt, data, false);
    errdefer iteration.close_on_throw(rt, record);
    var index: u64 = 0;
    while (true) {
        const value = try iteration.step(rt, record);
        if (value == value_module.empty_value) {
            return;
        }
        const start = collector.table.cell_text.items.len;
        inspect_module.append_integer(rt, &collector.table.cell_text, index);
        try collect_row(rt, collector, cell_from(rt, collector.table, start), value);
        index += 1;
    }
}

//
// Prints a value as a cell, a string without quotes (format_cell).
//
pub fn format_cell(rt: *Runtime, collector: *Collector, value: Value) Thrown!Cell {
    const start = collector.table.cell_text.items.len;
    var formatter = collector.formatter.*;
    const result = try bun_inspect.tag_of(rt, value, false, false);
    formatter.quote_strings = result.tag != .string;
    defer collector.formatter.visited = formatter.visited;
    try bun_inspect.format(rt, &formatter, &collector.table.cell_text, result, value);
    return cell_from(rt, collector.table, start);
}

//
// Adds a cell to the row being collected.
//
pub fn add_cell(rt: *Runtime, table: *Table, cell: ?Cell) void {
    table.cells.append(runtime_state.system_allocator(rt), cell) catch {
        out_of_memory(rt);
    };
}

//
// Widens a column to a cell.
//
pub fn widen(column: *text_module.Column, cell: Cell) void {
    column.width = @max(column.width, cell.width);
}

//
// Collects one row (collect_row): a Map entry's key and value, an object's properties, or any
// other value in the Values column.
//
pub fn collect_row(rt: *Runtime, collector: *Collector, key: Cell, value: Value) Thrown!void {
    const table = collector.table;
    widen(&table.columns.items[0], key);
    var row: text_module.Row = .{
        .key = key,
        .first_cell = table.cells.items.len,
        .cell_count = 0,
    };
    if (collector.is_map) {
        const entry_key = try object.get_property(rt, value, object.index_key(0));
        const key_cell = try format_cell(rt, collector, entry_key);
        const entry_value = try object.get_property(rt, value, object.index_key(1));
        const value_cell = try format_cell(rt, collector, entry_value);
        widen(&table.columns.items[1], key_cell);
        table.values_width = @max(table.values_width orelse 0, value_cell.width);
        add_cell(rt, table, key_cell);
        row.values_cell = value_cell;
    } else if (value_module.is_object(value)) {
        if (collector.names != undefined_value) {
            try collect_named(rt, collector, value);
        } else {
            try collect_properties(rt, collector, value, row.first_cell);
        }
    } else if (collector.names == undefined_value) {
        const cell = try format_cell(rt, collector, value);
        table.values_width = @max(table.values_width orelse 1, cell.width);
        row.values_cell = cell;
    }
    row.cell_count = table.cells.items.len - row.first_cell;
    table.rows.append(runtime_state.system_allocator(rt), row) catch {
        out_of_memory(rt);
    };
}

//
// Adds the cells of a row's own properties with the names given, in their order.
//
pub fn collect_named(rt: *Runtime, collector: *Collector, value: Value) Thrown!void {
    const table = collector.table;
    for (1..table.columns.items.len) |column| {
        const name = try node_shared.array_at(rt, collector.names, column - 1);
        const key = object.key_from_string(rt, name);
        var descriptor: object.PropertyDescriptor = .{};
        if (!try object.get_own_property(rt, value, key, &descriptor)) {
            add_cell(rt, table, null);
            continue;
        }
        const cell = try format_cell(rt, collector, try object.get_property(rt, value, key));
        widen(&table.columns.items[column], cell);
        add_cell(rt, table, cell);
    }
}

//
// Adds the cells of a row's own properties, each in the column with its name, which the first row
// to have it adds.
//
pub fn collect_properties(
    rt: *Runtime,
    collector: *Collector,
    value: Value,
    first_cell: usize,
) Thrown!void {
    const table = collector.table;
    const gpa = runtime_state.system_allocator(rt);
    const keys = try inspect_module.own_enumerable_keys(rt, value, .ordinary);
    for (0..keys.count) |position| {
        const key = object.keys_of(keys)[position];
        if (value_module.is_symbol(key)) {
            continue;
        }
        const property = try object.get_property(rt, value, key);
        var name: Text = .empty;
        defer name.deinit(gpa);
        bun_inspect.append_text(rt, &name, object.key_to_value(rt, key));
        const column = find_column(table, name.items) orelse blk: {
            add_column(rt, table, object.key_to_value(rt, key));
            table.columns.items[table.columns.items.len - 1].width = 1;
            break :blk table.columns.items.len - 1;
        };
        const cell = try format_cell(rt, collector, property);
        widen(&table.columns.items[column], cell);
        while (table.cells.items.len - first_cell < column) {
            add_cell(rt, table, null);
        }
        table.cells.items[first_cell + column - 1] = cell;
    }
}

//
// Returns the index of the column with a name, past the index column.
//
pub fn find_column(table: *const Table, name: []const u8) ?usize {
    for (table.columns.items[1..], 1..) |column, index| {
        if (std.mem.eql(u8, text_module.text_of(table, column.name), name)) {
            return index;
        }
    }
    return null;
}

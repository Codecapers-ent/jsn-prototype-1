//
// Behaviour tests for node:zlib's ZIP archive API in node-zip.zig: ZipEntry, ZipBuffer,
// ZipFile, createZipArchive, zipFiles and ZipEntry.createStream, driven through every native
// module evaluated together, with the helpers node-zlib.test.zig owns.
//

const std = @import("std");
const node_zip = @import("node-zip.zig");
const zlib_test = @import("node-zlib.test.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = zlib_test.Runtime;
const Value = zlib_test.Value;
const false_value = zlib_test.false_value;
const null_value = zlib_test.null_value;
const true_value = zlib_test.true_value;
const undefined_value = zlib_test.undefined_value;
const property = zlib_test.property;
const text = zlib_test.text;
const number = zlib_test.number;
const call_value = zlib_test.call_value;
const method = zlib_test.method;
const outcome_of_call = zlib_test.outcome_of_call;
const outcome_of_method = zlib_test.outcome_of_method;
const outcome_of_property = zlib_test.outcome_of_property;
const make_options = zlib_test.make_options;
const make_array_of = zlib_test.make_array_of;
const buffer_of_text = zlib_test.buffer_of_text;
const byte_length = zlib_test.byte_length;
const expect_buffer_bytes = zlib_test.expect_buffer_bytes;
const expect_buffer_text = zlib_test.expect_buffer_text;
const expect_number = zlib_test.expect_number;
const expect_text = zlib_test.expect_text;
const expect_property_number = zlib_test.expect_property_number;
const expect_property_text = zlib_test.expect_property_text;
const expect_thrown_code = zlib_test.expect_thrown_code;
const expect_thrown_name_code = zlib_test.expect_thrown_name_code;
const make_recorder = zlib_test.make_recorder;
const call_count = zlib_test.call_count;
const call_element = zlib_test.call_element;
const drain = zlib_test.drain;
const expect_fulfilled = zlib_test.expect_fulfilled;
const expect_rejected_code = zlib_test.expect_rejected_code;
const iterator_values = zlib_test.iterator_values;
const async_iterator_values = zlib_test.async_iterator_values;
const call_symbol_method = zlib_test.call_symbol_method;
const collect_readable = zlib_test.collect_readable;
const record_zip_warnings = zlib_test.record_zip_warnings;

test "cp437 table covers the high bytes" {
    try testing.expectEqual(@as(usize, 128), node_zip.cp437_high.len);
    try testing.expectEqual(@as(u16, 0x0398), node_zip.cp437_high[0xe9 - 0x80]);
}

//
fn expect_zip_warning(rt: *Runtime, recorder: Value) !void {
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, recorder));
    const warning = try call_element(rt, recorder, 0, 1);
    try expect_property_text(rt, warning, "name", "ExperimentalWarning");
    const message = try property(rt, warning, "message");
    const heard = try method(rt, message, "includes", &.{
        text(rt, "The zlib ZIP archive API is an experimental feature"),
    });
    try testing.expectEqual(true_value, heard);
}

test "ZipEntry creates entries and gives their content in each form" {
    //
    // Entries are created synchronously and through a promise, with
    // a comment, mode, modified date and each method, directories and
    // symlinks hold their kinds, and the content, raw content,
    // iterators and dispose methods give what node gives.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const date_class = test_runtime.lookup(rt, "Date");
    const modified = try function.construct(
        rt,
        date_class,
        &.{number(1700000000000)},
        date_class,
    );
    const entry_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "a greeting") },
        .{ .name = "mode", .value = number(0o644) },
        .{ .name = "modified", .value = modified },
    });
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        entry_options,
    });
    try testing.expect(try operators.instance_of(rt, entry, entry_class));
    try expect_property_text(rt, entry, "name", "hello.txt");
    try expect_property_number(rt, entry, "size", 17);
    try expect_property_number(rt, entry, "method", 8);
    try expect_property_number(rt, entry, "mode", 0o644);
    try expect_property_text(rt, entry, "comment", "a greeting");
    try expect_property_number(rt, entry, "crc32", 3858335872);
    const compressed_size = value_module.to_number_unchecked(
        try property(rt, entry, "compressedSize"),
    );
    try testing.expect(compressed_size > 0 and compressed_size < 17);
    try expect_property_number(rt, entry, "flags", 2048);
    try testing.expectEqual(true_value, try property(rt, entry, "compressed"));
    try testing.expectEqual(true_value, try property(rt, entry, "isFile"));
    try testing.expectEqual(false_value, try property(rt, entry, "isDirectory"));
    try testing.expectEqual(false_value, try property(rt, entry, "isSymlink"));
    const name_buffer = try property(rt, entry, "nameBuffer");
    try expect_buffer_bytes(rt, buffer_class, name_buffer, "hello.txt");
    const entry_modified = try property(rt, entry, "modified");
    const modified_time = try method(rt, entry_modified, "getTime", &.{});
    try expect_number(modified_time, 1700000000000);
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{}),
        "hello hello hello",
    );
    // Compressed bytes can differ from node's encoder (docs/zlib.md), so
    // the raw content is checked by length against compressedSize, and by
    // contentSync above, not byte for byte.
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, try method(rt, entry, "rawContentSync", &.{})),
    );
    const content_promise = try method(rt, entry, "content", &.{});
    try expect_buffer_text(
        rt,
        try expect_fulfilled(rt, content_promise),
        "hello hello hello",
    );
    const raw_promise = try method(rt, entry, "rawContent", &.{});
    const raw_value = try expect_fulfilled(rt, raw_promise);
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, raw_value),
    );
    const content_iterator = try method(rt, entry, "contentIterator", &.{});
    const content_values = try async_iterator_values(rt, content_iterator);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, content_values));
    try expect_buffer_text(
        rt,
        try node_shared.array_at(rt, content_values, 0),
        "hello hello hello",
    );
    const raw_iterator = try method(rt, entry, "rawContentIterator", &.{});
    const raw_values = try async_iterator_values(rt, raw_iterator);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, raw_values));
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, try node_shared.array_at(rt, raw_values, 0)),
    );
    const serialized = try call_symbol_method(rt, entry, .iterator, &.{});
    const serialized_values = try iterator_values(rt, serialized);
    try testing.expectEqual(
        @as(u64, 2),
        try node_shared.array_length(rt, serialized_values),
    );
    const header = try node_shared.array_at(rt, serialized_values, 0);
    try testing.expectEqual(@as(u64, 39), try byte_length(rt, header));
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, header, "subarray", &.{ number(0), number(4) }),
        &.{ 'P', 'K', 3, 4 },
    );
    const serialized_raw = try node_shared.array_at(rt, serialized_values, 1);
    try testing.expectEqual(
        @as(u64, @intFromFloat(compressed_size)),
        try byte_length(rt, serialized_raw),
    );
    const async_serialized = try call_symbol_method(rt, entry, .async_iterator, &.{});
    const async_values = try async_iterator_values(rt, async_serialized);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, async_values));
    const disposed = try call_symbol_method(rt, entry, .dispose, &.{});
    try testing.expectEqual(undefined_value, disposed);
    const async_disposed = try call_symbol_method(rt, entry, .async_dispose, &.{});
    try testing.expectEqual(
        undefined_value,
        try expect_fulfilled(rt, async_disposed),
    );
    const create = try property(rt, entry_class, "create");
    const created = try call_value(rt, create, entry_class, &.{
        text(rt, "async.txt"),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    const async_entry = try expect_fulfilled(rt, created);
    try expect_property_text(rt, async_entry, "name", "async.txt");
    try expect_buffer_text(
        rt,
        try method(rt, async_entry, "contentSync", &.{}),
        "hi",
    );
    const failed_create = try call_value(rt, create, entry_class, &.{
        text(rt, ""),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    _ = try expect_rejected_code(rt, failed_create, "ERR_INVALID_ARG_VALUE");
    const directory = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "folder/"),
        try method(rt, buffer_class, "alloc", &.{number(0)}),
    });
    try testing.expectEqual(true_value, try property(rt, directory, "isDirectory"));
    try testing.expectEqual(false_value, try property(rt, directory, "isFile"));
    try expect_property_number(rt, directory, "mode", 0o755);
    try expect_property_number(rt, directory, "method", 0);
    try expect_property_number(rt, directory, "size", 0);
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, directory, "contentSync", &.{}),
        &.{},
    );
    const create_symlink = try property(rt, entry_class, "createSymlink");
    const link = try call_value(rt, create_symlink, entry_class, &.{
        text(rt, "link.txt"),
        text(rt, "hello.txt"),
    });
    try testing.expectEqual(true_value, try property(rt, link, "isSymlink"));
    try testing.expectEqual(false_value, try property(rt, link, "isFile"));
    try expect_property_number(rt, link, "mode", 0o777);
    try expect_property_number(rt, link, "method", 0);
    try expect_buffer_text(
        rt,
        try method(rt, link, "contentSync", &.{}),
        "hello.txt",
    );
    const store_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "store") },
    });
    const stored = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "stored.txt"),
        try buffer_of_text(rt, buffer_class, "abc"),
        store_options,
    });
    try expect_property_number(rt, stored, "method", 0);
    try testing.expectEqual(false_value, try property(rt, stored, "compressed"));
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, stored, "rawContentSync", &.{}),
        "abc",
    );
    const deflate_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "deflate") },
    });
    const deflated = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "deflated.txt"),
        try buffer_of_text(rt, buffer_class, "abc"),
        deflate_options,
    });
    try expect_property_number(rt, deflated, "method", 8);
    try expect_buffer_text(
        rt,
        try method(rt, deflated, "contentSync", &.{}),
        "abc",
    );
    const zstd_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "zstd") },
    });
    const zstd_entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "zstd.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        zstd_options,
    });
    try expect_property_number(rt, zstd_entry, "method", 93);
    try testing.expectEqual(true_value, try property(rt, zstd_entry, "compressed"));
    try expect_buffer_text(
        rt,
        try method(rt, zstd_entry, "contentSync", &.{}),
        "hello hello hello",
    );
    const small = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "small.txt"),
        try buffer_of_text(rt, buffer_class, "hi"),
    });
    try expect_property_number(rt, small, "method", 0);
    try expect_property_number(rt, small, "mode", 0o644);
    try expect_property_text(rt, small, "comment", "");
    const hollow = try function.construct(rt, entry_class, &.{}, entry_class);
    try testing.expect(try operators.instance_of(rt, hollow, entry_class));
    switch (outcome_of_call(rt, entry_class, undefined_value, &.{})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
            try expect_property_text(
                rt,
                thrown,
                "message",
                "Class constructor ExperimentalZipEntry cannot be invoked without 'new'",
            );
        },
    }
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, ""),
            try buffer_of_text(rt, buffer_class, "hi"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            number(42),
            try buffer_of_text(rt, buffer_class, "hi"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            text(rt, "not bytes"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "folder/"),
            try buffer_of_text(rt, buffer_class, "data"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_method = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "brotli") },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_method,
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    const bad_mode = make_options(rt, &.{.{ .name = "mode", .value = text(rt, "644") }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_mode,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const negative_mode = make_options(rt, &.{.{ .name = "mode", .value = number(-1) }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            negative_mode,
        }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
    );
    const bad_comment = make_options(rt, &.{.{ .name = "comment", .value = number(42) }});
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_comment,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_modified = make_options(rt, &.{
        .{ .name = "modified", .value = number(1700000000000) },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_sync, entry_class, &.{
            text(rt, "a.txt"),
            try buffer_of_text(rt, buffer_class, "hi"),
            bad_modified,
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_symlink, entry_class, &.{
            text(rt, "link.txt"),
            number(42),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const max_size_options = make_options(rt, &.{
        .{ .name = "maxSize", .value = number(5) },
    });
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{max_size_options}),
        "RangeError",
        "ERR_ZIP_ENTRY_TOO_LARGE",
    );
    const large_max = make_options(rt, &.{
        .{ .name = "maxSize", .value = number(100) },
    });
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{large_max}),
        "hello hello hello",
    );
    const content_too_large = try method(rt, entry, "content", &.{max_size_options});
    _ = try expect_rejected_code(rt, content_too_large, "ERR_ZIP_ENTRY_TOO_LARGE");
    try expect_zip_warning(rt, warnings);
}

test "ZipBuffer reads, changes and rewrites an archive" {
    //
    // An archive written from entries reads back through ZipBuffer
    // and ZipEntry.read with its comment, entries are added, replaced,
    // deleted and cleared, the iteration forms give names, entries
    // and pairs, and the content size limit bounds entry content.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const directory = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "folder/"),
        try method(rt, buffer_class, "alloc", &.{number(0)}),
    });
    const entry_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "a greeting") },
        .{ .name = "mode", .value = number(0o644) },
    });
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
        entry_options,
    });
    const create_symlink = try property(rt, entry_class, "createSymlink");
    const link = try call_value(rt, create_symlink, entry_class, &.{
        text(rt, "link.txt"),
        text(rt, "hello.txt"),
    });
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const archive_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "archive comment") },
    });
    const entries = make_array_of(rt, &.{ directory, entry, link });
    const chunks_iterator = try call_value(
        rt,
        create_archive_sync,
        undefined_value,
        &.{ entries, archive_options },
    );
    const chunks = try iterator_values(rt, chunks_iterator);
    try testing.expect(try node_shared.array_length(rt, chunks) >= 2);
    const archive = try method(rt, buffer_class, "concat", &.{chunks});
    try expect_buffer_bytes(
        rt,
        buffer_class,
        try method(rt, archive, "subarray", &.{ number(0), number(4) }),
        &.{ 'P', 'K', 3, 4 },
    );
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try testing.expect(
        try operators.instance_of(rt, archive_buffer, buffer_archive_class),
    );
    try expect_property_number(rt, archive_buffer, "size", 3);
    try expect_property_text(rt, archive_buffer, "comment", "archive comment");
    try testing.expectEqual(true_value, try property(rt, archive_buffer, "writable"));
    const keys_iterator = try method(rt, archive_buffer, "keys", &.{});
    const keys = try iterator_values(rt, keys_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, keys));
    try expect_text(rt, try node_shared.array_at(rt, keys, 0), "folder/");
    try expect_text(rt, try node_shared.array_at(rt, keys, 1), "hello.txt");
    try expect_text(rt, try node_shared.array_at(rt, keys, 2), "link.txt");
    const values_iterator = try method(rt, archive_buffer, "values", &.{});
    const values = try iterator_values(rt, values_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, values));
    try expect_property_text(rt, try node_shared.array_at(rt, values, 1), "name", "hello.txt");
    const pairs_iterator = try method(rt, archive_buffer, "entries", &.{});
    const pairs = try iterator_values(rt, pairs_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, pairs));
    const first_pair = try node_shared.array_at(rt, pairs, 0);
    try expect_text(rt, try node_shared.array_at(rt, first_pair, 0), "folder/");
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, first_pair, 1),
        "name",
        "folder/",
    );
    const symbol_iterator = try call_symbol_method(rt, archive_buffer, .iterator, &.{});
    const symbol_pairs = try iterator_values(rt, symbol_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, symbol_pairs));
    const for_each_recorder = make_recorder(rt, "forEachEntry");
    _ = try method(rt, archive_buffer, "forEach", &.{for_each_recorder});
    try testing.expectEqual(@as(u64, 3), try call_count(rt, for_each_recorder));
    try expect_property_text(
        rt,
        try call_element(rt, for_each_recorder, 1, 1),
        "name",
        "hello.txt",
    );
    try expect_text(rt, try call_element(rt, for_each_recorder, 1, 2), "hello.txt");
    try testing.expectEqual(
        archive_buffer,
        try call_element(rt, for_each_recorder, 1, 3),
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "forEach", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    try testing.expectEqual(
        true_value,
        try method(rt, archive_buffer, "has", &.{text(rt, "hello.txt")}),
    );
    try testing.expectEqual(
        false_value,
        try method(rt, archive_buffer, "has", &.{text(rt, "missing.txt")}),
    );
    const held_entry = try method(rt, archive_buffer, "get", &.{text(rt, "hello.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held_entry, "contentSync", &.{}),
        "hello hello hello",
    );
    try expect_property_text(rt, held_entry, "comment", "a greeting");
    const missing = try expect_thrown_code(
        rt,
        outcome_of_method(rt, archive_buffer, "get", &.{text(rt, "missing.txt")}),
        "ERR_ZIP_ENTRY_NOT_FOUND",
    );
    try expect_property_text(
        rt,
        missing,
        "message",
        "no such entry \"missing.txt\" in the archive",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "get", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "has", &.{null_value}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const read = try property(rt, entry_class, "read");
    const read_iterator = try call_value(rt, read, entry_class, &.{archive});
    const read_entries = try iterator_values(rt, read_iterator);
    try testing.expectEqual(@as(u64, 3), try node_shared.array_length(rt, read_entries));
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, read_entries, 0),
        "name",
        "folder/",
    );
    try expect_buffer_text(
        rt,
        try method(
            rt,
            try node_shared.array_at(rt, read_entries, 1),
            "contentSync",
            &.{},
        ),
        "hello hello hello",
    );
    try expect_buffer_text(
        rt,
        try method(
            rt,
            try node_shared.array_at(rt, read_entries, 2),
            "contentSync",
            &.{},
        ),
        "hello.txt",
    );
    const added = try method(rt, archive_buffer, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added later"),
    });
    try expect_property_text(rt, added, "name", "added.txt");
    try expect_property_number(rt, archive_buffer, "size", 4);
    const replaced = try method(rt, archive_buffer, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "replaced content"),
    });
    try expect_property_number(rt, archive_buffer, "size", 4);
    try expect_buffer_text(
        rt,
        try method(rt, replaced, "contentSync", &.{}),
        "replaced content",
    );
    const add_promise = try method(rt, archive_buffer, "add", &.{
        text(rt, "async.txt"),
        try buffer_of_text(rt, buffer_class, "async data"),
    });
    const async_added = try expect_fulfilled(rt, add_promise);
    try expect_property_text(rt, async_added, "name", "async.txt");
    try expect_property_number(rt, archive_buffer, "size", 5);
    const extra = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "entry2.txt"),
        try buffer_of_text(rt, buffer_class, "two"),
    });
    const entry_added = try method(rt, archive_buffer, "addEntry", &.{extra});
    try testing.expectEqual(extra, entry_added);
    try expect_property_number(rt, archive_buffer, "size", 6);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, archive_buffer, "addSync", &.{
            text(rt, "bad.txt"),
            text(rt, "not bytes"),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_add = try method(rt, archive_buffer, "add", &.{
        text(rt, "bad.txt"),
        text(rt, "not bytes"),
    });
    _ = try expect_rejected_code(rt, bad_add, "ERR_INVALID_ARG_TYPE");
    try testing.expectEqual(
        true_value,
        try method(rt, archive_buffer, "delete", &.{text(rt, "added.txt")}),
    );
    try testing.expectEqual(
        false_value,
        try method(rt, archive_buffer, "delete", &.{text(rt, "added.txt")}),
    );
    try expect_property_number(rt, archive_buffer, "size", 5);
    const rewritten = try method(rt, archive_buffer, "toBufferSync", &.{});
    const rewritten_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{rewritten},
        buffer_archive_class,
    );
    try expect_property_number(rt, rewritten_buffer, "size", 5);
    try expect_property_text(rt, rewritten_buffer, "comment", "archive comment");
    try testing.expectEqual(
        true_value,
        try method(rt, rewritten_buffer, "has", &.{text(rt, "async.txt")}),
    );
    const commented = try method(
        rt,
        archive_buffer,
        "toBufferSync",
        &.{text(rt, "new comment")},
    );
    const commented_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{commented},
        buffer_archive_class,
    );
    try expect_property_text(rt, commented_buffer, "comment", "new comment");
    const to_buffer_promise = try method(rt, archive_buffer, "toBuffer", &.{});
    const to_buffer_value = try expect_fulfilled(rt, to_buffer_promise);
    const is_buffer = try method(rt, buffer_class, "isBuffer", &.{to_buffer_value});
    try testing.expectEqual(true_value, is_buffer);
    const object_global = test_runtime.lookup(rt, "Object");
    const object_prototype = try property(rt, object_global, "prototype");
    const to_string = try property(rt, object_prototype, "toString");
    const tag_text = try call_value(rt, to_string, archive_buffer, &.{});
    try expect_text(rt, tag_text, "[object ZipBuffer]");
    const get_max = try property(rt, zlib, "getMaxZipContentSize");
    const set_max = try property(rt, zlib, "setMaxZipContentSize");
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    _ = try call_value(rt, set_max, undefined_value, &.{number(5)});
    try expect_number(try call_value(rt, get_max, undefined_value, &.{}), 5);
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "RangeError",
        "ERR_ZIP_ENTRY_TOO_LARGE",
    );
    const raw_under_limit = try method(rt, entry, "rawContentSync", &.{
        make_options(rt, &.{.{ .name = "maxSize", .value = number(100) }}),
    });
    try testing.expectEqual(
        @as(u64, @intFromFloat(value_module.to_number_unchecked(
            try property(rt, entry, "compressedSize"),
        ))),
        try byte_length(rt, raw_under_limit),
    );
    _ = try call_value(rt, set_max, undefined_value, &.{number(268435456)});
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    try expect_buffer_text(
        rt,
        try method(rt, entry, "contentSync", &.{}),
        "hello hello hello",
    );
    const bad_sizes = [_]struct { value: Value, name: []const u8, code: []const u8 }{
        .{ .value = text(rt, "5"), .name = "TypeError", .code = "ERR_INVALID_ARG_TYPE" },
        .{ .value = number(-1), .name = "RangeError", .code = "ERR_OUT_OF_RANGE" },
        .{ .value = number(1.5), .name = "RangeError", .code = "ERR_OUT_OF_RANGE" },
        .{
            .value = number(std.math.nan(f64)),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
        .{
            .value = number(std.math.inf(f64)),
            .name = "RangeError",
            .code = "ERR_OUT_OF_RANGE",
        },
    };
    for (bad_sizes) |case| {
        _ = try expect_thrown_name_code(
            rt,
            outcome_of_call(rt, set_max, undefined_value, &.{case.value}),
            case.name,
            case.code,
        );
    }
    try expect_number(
        try call_value(rt, get_max, undefined_value, &.{}),
        268435456,
    );
    _ = try method(rt, archive_buffer, "clear", &.{});
    try expect_property_number(rt, archive_buffer, "size", 0);
    const cleared_archive = try method(rt, archive_buffer, "toBufferSync", &.{});
    const cleared_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{cleared_archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, cleared_buffer, "size", 0);
    const disposable = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, disposable, "size", 3);
    _ = try call_symbol_method(rt, disposable, .dispose, &.{});
    try expect_property_number(rt, disposable, "size", 0);
    const invalid = test_runtime.outcome_of(
        rt,
        function.construct(
            rt,
            buffer_archive_class,
            &.{try buffer_of_text(rt, buffer_class, "junk data")},
            buffer_archive_class,
        ),
    );
    _ = try expect_thrown_code(rt, invalid, "ERR_ZIP_INVALID_ARCHIVE");
    const wrong_type = test_runtime.outcome_of(
        rt,
        function.construct(
            rt,
            buffer_archive_class,
            &.{text(rt, "archive")},
            buffer_archive_class,
        ),
    );
    _ = try expect_thrown_name_code(
        rt,
        wrong_type,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, buffer_archive_class, undefined_value, &.{archive})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const bad_read_iterator = try call_value(rt, read, entry_class, &.{
        try buffer_of_text(rt, buffer_class, "junk"),
    });
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, bad_read_iterator, "next", &.{}),
        "ERR_ZIP_INVALID_ARCHIVE",
    );
    try expect_zip_warning(rt, warnings);
}

test "createZipArchive gives a readable archive and refuses bad entries" {
    //
    // The asynchronous archive form gives a Readable holding the
    // archive bytes with its comment, an empty entry list gives an
    // empty archive, and a value that is not an entry errors the
    // readable or throws in the synchronous form.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const entry = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "hello.txt"),
        try buffer_of_text(rt, buffer_class, "hello hello hello"),
    });
    const create_archive = try property(rt, zlib, "createZipArchive");
    const archive_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "async comment") },
    });
    const readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
        archive_options,
    });
    const readable_class = modules.export_of("node:stream", "Readable");
    try testing.expect(try operators.instance_of(rt, readable, readable_class));
    const archive = try collect_readable(rt, buffer_class, readable);
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, archive_buffer, "size", 1);
    try expect_property_text(rt, archive_buffer, "comment", "async comment");
    const held = try method(rt, archive_buffer, "get", &.{text(rt, "hello.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held, "contentSync", &.{}),
        "hello hello hello",
    );
    const string_comment = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
        text(rt, "string comment"),
    });
    const string_archive = try collect_readable(rt, buffer_class, string_comment);
    const string_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{string_archive},
        buffer_archive_class,
    );
    try expect_property_text(rt, string_buffer, "comment", "string comment");
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const empty_iterator = try call_value(
        rt,
        create_archive_sync,
        undefined_value,
        &.{make_array_of(rt, &.{})},
    );
    const empty_chunks = try iterator_values(rt, empty_iterator);
    const empty_archive = try method(rt, buffer_class, "concat", &.{empty_chunks});
    try testing.expectEqual(@as(u64, 22), try byte_length(rt, empty_archive));
    const empty_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{empty_archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, empty_buffer, "size", 0);
    try expect_property_text(rt, empty_buffer, "comment", "");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_archive_sync, undefined_value, &.{
            make_array_of(rt, &.{number(42)}),
        }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, create_archive_sync, undefined_value, &.{number(42)})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
            try expect_property_text(rt, thrown, "message", "entries is not iterable");
        },
    }
    const bad_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{number(42)}),
    });
    const on_error = make_recorder(rt, "onArchiveError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_error });
    const on_data = make_recorder(rt, "onArchiveData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const failure = try call_element(rt, on_error, 0, 1);
    try expect_property_text(rt, failure, "code", "ERR_INVALID_ARG_TYPE");
    try expect_zip_warning(rt, warnings);
}

test "ZipFile opens an archive file and zipFiles archives named files" {
    //
    // zipFiles archives files from disk, ZipFile opens the archive
    // read-only and writable, its asynchronous forms give promises of
    // entries, mutations write through when writable, and compact,
    // stream, close and the dispose methods run.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var directory_buffer: [256]u8 = undefined;
    const directory = try std.fmt.bufPrint(
        &directory_buffer,
        ".zig-cache/tmp/{s}",
        .{temporary.sub_path},
    );
    var source_buffer: [192]u8 = undefined;
    const source_path = try std.fmt.bufPrint(
        &source_buffer,
        "{s}/source.txt",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{
        text(rt, source_path),
        text(rt, "file content file content"),
    });
    var second_buffer: [192]u8 = undefined;
    const second_path = try std.fmt.bufPrint(
        &second_buffer,
        "{s}/second.txt",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{
        text(rt, second_path),
        text(rt, "second file"),
    });
    const zip_files = try property(rt, zlib, "zipFiles");
    const pairs = make_array_of(rt, &.{
        make_array_of(rt, &.{ text(rt, source_path), text(rt, "source.txt") }),
        make_array_of(rt, &.{ text(rt, second_path), text(rt, "nested/second.txt") }),
    });
    const zip_options = make_options(rt, &.{
        .{ .name = "comment", .value = text(rt, "from files") },
    });
    const readable = try call_value(rt, zip_files, undefined_value, &.{ pairs, zip_options });
    const archive = try collect_readable(rt, buffer_class, readable);
    var archive_buffer_path: [192]u8 = undefined;
    const archive_path = try std.fmt.bufPrint(
        &archive_buffer_path,
        "{s}/archive.zip",
        .{directory},
    );
    _ = try method(rt, fs, "writeFileSync", &.{ text(rt, archive_path), archive });
    const file_class = try property(rt, zlib, "ZipFile");
    const open_sync = try property(rt, file_class, "openSync");
    const file = try call_value(rt, open_sync, file_class, &.{text(rt, archive_path)});
    try testing.expect(try operators.instance_of(rt, file, file_class));
    try expect_property_number(rt, file, "size", 2);
    try expect_property_text(rt, file, "comment", "from files");
    try testing.expectEqual(false_value, try property(rt, file, "writable"));
    try testing.expectEqual(
        true_value,
        try method(rt, file, "has", &.{text(rt, "source.txt")}),
    );
    const held_sync = try method(rt, file, "getSync", &.{text(rt, "source.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held_sync, "contentSync", &.{}),
        "file content file content",
    );
    const get_promise = try method(rt, file, "get", &.{text(rt, "nested/second.txt")});
    const held_async = try expect_fulfilled(rt, get_promise);
    try expect_buffer_text(
        rt,
        try method(rt, held_async, "contentSync", &.{}),
        "second file",
    );
    const missing_promise = try method(rt, file, "get", &.{text(rt, "missing.txt")});
    _ = try expect_rejected_code(rt, missing_promise, "ERR_ZIP_ENTRY_NOT_FOUND");
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, file, "getSync", &.{text(rt, "missing.txt")}),
        "ERR_ZIP_ENTRY_NOT_FOUND",
    );
    const keys = try iterator_values(rt, try method(rt, file, "keys", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, keys));
    try expect_text(rt, try node_shared.array_at(rt, keys, 0), "source.txt");
    try expect_text(rt, try node_shared.array_at(rt, keys, 1), "nested/second.txt");
    const values_sync = try iterator_values(rt, try method(rt, file, "valuesSync", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, values_sync));
    const values_async = try iterator_values(rt, try method(rt, file, "values", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, values_async));
    const first_value = try expect_fulfilled(
        rt,
        try node_shared.array_at(rt, values_async, 0),
    );
    try expect_property_text(rt, first_value, "name", "source.txt");
    const entries_sync = try iterator_values(rt, try method(rt, file, "entriesSync", &.{}));
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, entries_sync));
    const entries_async = try iterator_values(rt, try method(rt, file, "entries", &.{}));
    const first_async_pair = try node_shared.array_at(rt, entries_async, 0);
    try expect_text(rt, try node_shared.array_at(rt, first_async_pair, 0), "source.txt");
    const first_async_entry = try expect_fulfilled(
        rt,
        try node_shared.array_at(rt, first_async_pair, 1),
    );
    try expect_property_text(rt, first_async_entry, "name", "source.txt");
    const symbol_pairs = try iterator_values(
        rt,
        try call_symbol_method(rt, file, .iterator, &.{}),
    );
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, symbol_pairs));
    const async_iterator = try call_symbol_method(rt, file, .async_iterator, &.{});
    const async_entries = try async_iterator_values(rt, async_iterator);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, async_entries));
    try expect_property_text(
        rt,
        try node_shared.array_at(rt, async_entries, 1),
        "name",
        "nested/second.txt",
    );
    const for_each_sync = make_recorder(rt, "forEachSyncEntry");
    _ = try method(rt, file, "forEachSync", &.{for_each_sync});
    try testing.expectEqual(@as(u64, 2), try call_count(rt, for_each_sync));
    try expect_text(rt, try call_element(rt, for_each_sync, 0, 2), "source.txt");
    const for_each_async = make_recorder(rt, "forEachEntry");
    _ = try method(rt, file, "forEach", &.{for_each_async});
    try testing.expectEqual(@as(u64, 2), try call_count(rt, for_each_async));
    const for_each_entry = try expect_fulfilled(
        rt,
        try call_element(rt, for_each_async, 0, 1),
    );
    try expect_property_text(rt, for_each_entry, "name", "source.txt");
    const stream_promise = try method(rt, file, "stream", &.{text(rt, "source.txt")});
    const entry_stream = try expect_fulfilled(rt, stream_promise);
    const streamed = try collect_readable(rt, buffer_class, entry_stream);
    try expect_buffer_text(rt, streamed, "file content file content");
    const missing_stream = try method(rt, file, "stream", &.{text(rt, "missing.txt")});
    _ = try expect_rejected_code(rt, missing_stream, "ERR_ZIP_ENTRY_NOT_FOUND");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "addSync", &.{
            text(rt, "added.txt"),
            try buffer_of_text(rt, buffer_class, "added"),
        }),
        "TypeError",
        "ERR_ZIP_NOT_WRITABLE",
    );
    const bad_add = try method(rt, file, "add", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added"),
    });
    _ = try expect_rejected_code(rt, bad_add, "ERR_ZIP_NOT_WRITABLE");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "deleteSync", &.{text(rt, "source.txt")}),
        "TypeError",
        "ERR_ZIP_NOT_WRITABLE",
    );
    const compacted = try method(rt, file, "compactSync", &.{});
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const compacted_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{compacted},
        buffer_archive_class,
    );
    try expect_property_number(rt, compacted_buffer, "size", 2);
    try expect_property_text(rt, compacted_buffer, "comment", "from files");
    const compact_readable = try method(
        rt,
        file,
        "compact",
        &.{text(rt, "compacted comment")},
    );
    const compact_archive = try collect_readable(rt, buffer_class, compact_readable);
    const compact_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{compact_archive},
        buffer_archive_class,
    );
    try expect_property_text(rt, compact_buffer, "comment", "compacted comment");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_method(rt, file, "compactSync", &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    const object_global = test_runtime.lookup(rt, "Object");
    const object_prototype = try property(rt, object_global, "prototype");
    const to_string = try property(rt, object_prototype, "toString");
    try expect_text(rt, try call_value(rt, to_string, file, &.{}), "[object ZipFile]");
    _ = try method(rt, file, "closeSync", &.{});
    const close_promise = try method(rt, file, "close", &.{});
    try testing.expectEqual(undefined_value, try expect_fulfilled(rt, close_promise));
    const open = try property(rt, file_class, "open");
    const writable_options = make_options(rt, &.{
        .{ .name = "writable", .value = true_value },
    });
    const opened = try call_value(rt, open, file_class, &.{
        text(rt, archive_path),
        writable_options,
    });
    const writable_file = try expect_fulfilled(rt, opened);
    try testing.expectEqual(true_value, try property(rt, writable_file, "writable"));
    const added = try method(rt, writable_file, "addSync", &.{
        text(rt, "added.txt"),
        try buffer_of_text(rt, buffer_class, "added later"),
    });
    try expect_property_text(rt, added, "name", "added.txt");
    try expect_property_number(rt, writable_file, "size", 3);
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_sync = try property(rt, entry_class, "createSync");
    const extra = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "extra.txt"),
        try buffer_of_text(rt, buffer_class, "extra"),
    });
    const added_entry = try method(rt, writable_file, "addEntrySync", &.{extra});
    try testing.expectEqual(extra, added_entry);
    const another = try call_value(rt, create_sync, entry_class, &.{
        text(rt, "another.txt"),
        try buffer_of_text(rt, buffer_class, "another"),
    });
    const add_entry_promise = try method(rt, writable_file, "addEntry", &.{another});
    const another_added = try expect_fulfilled(rt, add_entry_promise);
    try testing.expectEqual(another, another_added);
    try expect_property_number(rt, writable_file, "size", 5);
    const delete_promise = try method(
        rt,
        writable_file,
        "delete",
        &.{text(rt, "another.txt")},
    );
    try testing.expectEqual(true_value, try expect_fulfilled(rt, delete_promise));
    try testing.expectEqual(
        true_value,
        try method(rt, writable_file, "deleteSync", &.{text(rt, "extra.txt")}),
    );
    try expect_property_number(rt, writable_file, "size", 3);
    const reopened = try call_value(rt, open_sync, file_class, &.{text(rt, archive_path)});
    try expect_property_number(rt, reopened, "size", 3);
    try testing.expectEqual(
        true_value,
        try method(rt, reopened, "has", &.{text(rt, "added.txt")}),
    );
    const disposed = try call_symbol_method(rt, reopened, .dispose, &.{});
    try testing.expectEqual(undefined_value, disposed);
    const async_disposed = try call_symbol_method(rt, writable_file, .async_dispose, &.{});
    try testing.expectEqual(undefined_value, try expect_fulfilled(rt, async_disposed));
    var missing_buffer: [192]u8 = undefined;
    const missing_path = try std.fmt.bufPrint(
        &missing_buffer,
        "{s}/missing.zip",
        .{directory},
    );
    const missing_outcome = outcome_of_call(rt, open_sync, file_class, &.{
        text(rt, missing_path),
    });
    switch (missing_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "code", "ENOENT");
        },
    }
    const missing_open = try call_value(rt, open, file_class, &.{text(rt, missing_path)});
    _ = try expect_rejected_code(rt, missing_open, "ENOENT");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, open_sync, file_class, &.{number(42)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
    );
    switch (outcome_of_call(rt, file_class, undefined_value, &.{})) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const hollow_outcome = test_runtime.outcome_of(
        rt,
        function.construct(rt, file_class, &.{}, file_class),
    );
    switch (hollow_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_property_text(rt, thrown, "name", "TypeError");
        },
    }
    const bad_pairs = make_array_of(rt, &.{
        make_array_of(rt, &.{ text(rt, missing_path), text(rt, "missing.txt") }),
    });
    const bad_readable = try call_value(rt, zip_files, undefined_value, &.{bad_pairs});
    const on_error = make_recorder(rt, "onZipFilesError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_error });
    const on_data = make_recorder(rt, "onZipFilesData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_error));
    const failure = try call_element(rt, on_error, 0, 1);
    try expect_property_text(rt, failure, "code", "ENOENT");
    const not_iterable = try call_value(rt, zip_files, undefined_value, &.{number(42)});
    const on_type_error = make_recorder(rt, "onZipFilesTypeError");
    _ = try method(rt, not_iterable, "on", &.{ text(rt, "error"), on_type_error });
    _ = try method(rt, not_iterable, "on", &.{ text(rt, "data"), on_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_type_error));
    const type_failure = try call_element(rt, on_type_error, 0, 1);
    try expect_property_text(rt, type_failure, "name", "TypeError");
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, archive_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, source_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "unlinkSync", &.{text(rt, second_path)}),
    );
    _ = test_runtime.outcome_of(
        rt,
        method(rt, fs, "rmdirSync", &.{text(rt, directory)}),
    );
    try expect_zip_warning(rt, warnings);
}

//
// An async iterator next body: gives a promise of the next held value,
// or of a done result at the end of the held values.
//
fn async_source_next_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const values = try node_shared.state_get(rt, held, "values");
    const index = try node_shared.state_get(rt, held, "index");
    const at = value_module.to_number_unchecked(index);
    const count = try node_shared.array_length(rt, values);
    const result = object.create_plain_object(rt);
    if (at >= @as(f64, @floatFromInt(count))) {
        node_shared.define_data(rt, result, "value", undefined_value, 7);
        node_shared.define_data(rt, result, "done", true_value, 7);
    } else {
        const value = try node_shared.array_at(rt, values, @intFromFloat(at));
        node_shared.define_data(rt, result, "value", value, 7);
        node_shared.define_data(rt, result, "done", false_value, 7);
        node_shared.state_set(rt, held, "index", number(at + 1));
    }
    const promise_global = test_runtime.lookup(rt, "Promise");
    return method(rt, promise_global, "resolve", &.{result});
}

//
// A Symbol.asyncIterator body: gives an iterator over the held values
// of the source it was made for.
//
fn async_source_iterator_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const held = define.slots_of(call.callee)[0];
    const iterator = object.create_plain_object(rt);
    const next = node_shared.make_plain_function(
        rt,
        async_source_next_body,
        "next",
        0,
        held,
    );
    node_shared.define_data(rt, iterator, "next", next, 7);
    return iterator;
}

//
// Makes an async iterable giving `values` in order, as a streaming
// zip entry source takes.
//
fn make_async_source(rt: *Runtime, values: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "values", values);
    node_shared.state_set(rt, held, "index", number(0));
    const source = object.create_plain_object(rt);
    const iterator_method = node_shared.make_plain_function(
        rt,
        async_source_iterator_body,
        "[Symbol.asyncIterator]",
        0,
        held,
    );
    const key = runtime_state.well_known_symbol(rt, .async_iterator);
    object.define_property_with_attributes(rt, source, key, iterator_method, 7);
    return source;
}

test "ZipEntry.createStream gathers its source into an archive" {
    //
    // A streaming entry gathers chunks from an iterable source, its
    // sizes refuse to read before serialisation, the asynchronous
    // and synchronous archive forms serialise it once, and a source
    // that is not iterable or gives a chunk of the wrong kind errors
    // the archive readable.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const warnings = try record_zip_warnings(rt, &modules);
    const zlib = modules.export_of("node:zlib", "default");
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const entry_class = try property(rt, zlib, "ZipEntry");
    const create_stream = try property(rt, entry_class, "createStream");
    const chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "streamed "),
        try buffer_of_text(rt, buffer_class, "content "),
        try buffer_of_text(rt, buffer_class, "streamed content"),
    });
    const entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "streamed.txt"),
        make_async_source(rt, chunks),
    });
    try testing.expect(try operators.instance_of(rt, entry, entry_class));
    try expect_property_text(rt, entry, "name", "streamed.txt");
    try expect_property_number(rt, entry, "method", 8);
    try expect_property_number(rt, entry, "flags", 2056);
    try testing.expectEqual(true_value, try property(rt, entry, "isFile"));
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "size"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "crc32"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_property(rt, entry, "compressedSize"),
        "ERR_INVALID_STATE",
    );
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "ERR_INVALID_STATE",
    );
    try drain(rt);
    const create_archive = try property(rt, zlib, "createZipArchive");
    const readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
    });
    const archive = try collect_readable(rt, buffer_class, readable);
    const buffer_archive_class = try property(rt, zlib, "ZipBuffer");
    const archive_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{archive},
        buffer_archive_class,
    );
    try expect_property_number(rt, archive_buffer, "size", 1);
    const held = try method(rt, archive_buffer, "get", &.{text(rt, "streamed.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, held, "contentSync", &.{}),
        "streamed content streamed content",
    );
    try expect_property_number(rt, entry, "size", 33);
    try expect_property_number(rt, entry, "flags", 2056);
    _ = try expect_thrown_code(
        rt,
        outcome_of_method(rt, entry, "contentSync", &.{}),
        "ERR_INVALID_STATE",
    );
    const second_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{entry}),
    });
    const on_second_error = make_recorder(rt, "onSecondError");
    _ = try method(rt, second_readable, "on", &.{ text(rt, "error"), on_second_error });
    const on_second_data = make_recorder(rt, "onSecondData");
    _ = try method(rt, second_readable, "on", &.{ text(rt, "data"), on_second_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_second_error));
    const second_failure = try call_element(rt, on_second_error, 0, 1);
    try expect_property_text(rt, second_failure, "code", "ERR_INVALID_STATE");
    const sync_chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "sync streamed"),
    });
    const sync_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "sync.txt"),
        make_async_source(rt, sync_chunks),
    });
    try drain(rt);
    const create_archive_sync = try property(rt, zlib, "createZipArchiveSync");
    const sync_iterator = try call_value(rt, create_archive_sync, undefined_value, &.{
        make_array_of(rt, &.{sync_entry}),
    });
    const sync_archive_chunks = try iterator_values(rt, sync_iterator);
    const sync_archive = try method(rt, buffer_class, "concat", &.{sync_archive_chunks});
    const sync_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{sync_archive},
        buffer_archive_class,
    );
    const sync_held = try method(rt, sync_buffer, "get", &.{text(rt, "sync.txt")});
    try expect_buffer_text(
        rt,
        try method(rt, sync_held, "contentSync", &.{}),
        "sync streamed",
    );
    const store_options = make_options(rt, &.{
        .{ .name = "method", .value = text(rt, "store") },
        .{ .name = "comment", .value = text(rt, "streamed comment") },
    });
    const store_chunks = make_array_of(rt, &.{
        try buffer_of_text(rt, buffer_class, "stored stream"),
    });
    const store_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "stored-stream.txt"),
        make_async_source(rt, store_chunks),
        store_options,
    });
    try expect_property_number(rt, store_entry, "method", 0);
    try expect_property_text(rt, store_entry, "comment", "streamed comment");
    try drain(rt);
    const store_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{store_entry}),
    });
    const store_archive = try collect_readable(rt, buffer_class, store_readable);
    const store_buffer = try function.construct(
        rt,
        buffer_archive_class,
        &.{store_archive},
        buffer_archive_class,
    );
    const store_held = try method(
        rt,
        store_buffer,
        "get",
        &.{text(rt, "stored-stream.txt")},
    );
    try expect_buffer_text(
        rt,
        try method(rt, store_held, "contentSync", &.{}),
        "stored stream",
    );
    const bad_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "bad.txt"),
        number(42),
    });
    try drain(rt);
    const bad_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{bad_entry}),
    });
    const on_bad_error = make_recorder(rt, "onBadSourceError");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "error"), on_bad_error });
    const on_bad_data = make_recorder(rt, "onBadSourceData");
    _ = try method(rt, bad_readable, "on", &.{ text(rt, "data"), on_bad_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_bad_error));
    const bad_failure = try call_element(rt, on_bad_error, 0, 1);
    try expect_property_text(rt, bad_failure, "name", "TypeError");
    const wrong_chunks = make_array_of(rt, &.{text(rt, "text chunk")});
    const wrong_entry = try call_value(rt, create_stream, entry_class, &.{
        text(rt, "wrong.txt"),
        make_async_source(rt, wrong_chunks),
    });
    try drain(rt);
    const wrong_readable = try call_value(rt, create_archive, undefined_value, &.{
        make_array_of(rt, &.{wrong_entry}),
    });
    const on_wrong_error = make_recorder(rt, "onWrongChunkError");
    _ = try method(rt, wrong_readable, "on", &.{ text(rt, "error"), on_wrong_error });
    const on_wrong_data = make_recorder(rt, "onWrongChunkData");
    _ = try method(rt, wrong_readable, "on", &.{ text(rt, "data"), on_wrong_data });
    try drain(rt);
    try testing.expectEqual(@as(u64, 1), try call_count(rt, on_wrong_error));
    const wrong_failure = try call_element(rt, on_wrong_error, 0, 1);
    try expect_property_text(rt, wrong_failure, "code", "ERR_INVALID_ARG_TYPE");
    _ = try expect_thrown_name_code(
        rt,
        outcome_of_call(rt, create_stream, entry_class, &.{
            text(rt, ""),
            make_async_source(rt, chunks),
        }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
    );
    try expect_zip_warning(rt, warnings);
}

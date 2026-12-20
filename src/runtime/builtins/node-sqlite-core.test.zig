
//
// Tests for the SQLite core: values and records, expressions and functions, schema and data
// statements, transactions, pragmas, registered functions and file images, including an
// image Node produced and embedded below as bytes.
//

const std = @import("std");
const core = @import("node-sqlite-core.zig");
const platform_module = @import("../platform.zig");
const test_runtime = @import("../test-runtime.zig");

const allocator = std.testing.allocator;

//
// The host platform the date functions read the wall clock through, as the runtime's is.
//
var host_platform: platform_module.Platform = undefined;

//
// Opens an empty database on the testing allocator, with the date functions reading the
// host's wall clock.
//
pub fn open_database() !*core.Database {
    test_runtime.init_host_platform(&host_platform);
    core.clock_platform = host_platform;
    return core.Database.create(allocator);
}

//
// Renders one borrowed value as the text the row expectations compare against.
//
pub fn render_value(value: core.Value) ![]u8 {
    switch (value) {
        .null => return allocator.dupe(u8, "NULL"),
        .integer => |number| return std.fmt.allocPrint(allocator, "{d}", .{number}),
        .real => |number| return core.real_to_text(allocator, number),
        .text => |text| return allocator.dupe(u8, text),
        .blob => |blob| {
            const hex = try core.hex_encode(allocator, blob);
            defer allocator.free(hex);
            return std.fmt.allocPrint(allocator, "blob:{s}", .{hex});
        },
    }
}

//
// Runs a query and compares every row, cells joined by a bar, against the expected rows.
//
pub fn expect_rows(
    database: *core.Database,
    sql: []const u8,
    expected: []const []const u8,
) !void {
    const statement = try database.prepare(sql);
    defer statement.destroy();
    var index: usize = 0;
    while (try statement.step()) {
        try std.testing.expect(index < expected.len);
        var rendered: std.ArrayList(u8) = .empty;
        defer rendered.deinit(allocator);
        for (0..statement.column_count()) |column| {
            if (column > 0) {
                try rendered.append(allocator, '|');
            }
            const cell = try render_value(statement.column_value(column));
            defer allocator.free(cell);
            try rendered.appendSlice(allocator, cell);
        }
        try std.testing.expectEqualStrings(expected[index], rendered.items);
        index += 1;
    }
    try std.testing.expectEqual(expected.len, index);
}

//
// Runs a query and compares its first cell against the expected text.
//
pub fn expect_scalar(database: *core.Database, sql: []const u8, expected: []const u8) !void {
    try expect_rows(database, sql, &.{expected});
}

//
// Runs a statement through exec and compares the recorded error code and message.
//
pub fn expect_exec_error(
    database: *core.Database,
    sql: []const u8,
    code: i32,
    message: []const u8,
) !void {
    if (database.exec(sql)) {
        return error.TestExpectedError;
    } else |err| {
        try std.testing.expectEqual(error.SqliteError, err);
    }
    const info = database.take_error() orelse return error.TestExpectedErrorInfo;
    defer allocator.free(info.message);
    try std.testing.expectEqual(code, info.code);
    try std.testing.expectEqualStrings(message, info.message);
}

//
// Prepares a statement and compares the recorded error code and message.
//
pub fn expect_prepare_error(
    database: *core.Database,
    sql: []const u8,
    code: i32,
    message: []const u8,
) !void {
    if (database.prepare(sql)) |statement| {
        statement.destroy();
        return error.TestExpectedError;
    } else |err| {
        try std.testing.expectEqual(error.SqliteError, err);
    }
    const info = database.take_error() orelse return error.TestExpectedErrorInfo;
    defer allocator.free(info.message);
    try std.testing.expectEqual(code, info.code);
    try std.testing.expectEqualStrings(message, info.message);
}


test "value clone and deinit copy owned slices" {
    const text = try allocator.dupe(u8, "hello");
    const original = core.Value{ .text = text };
    const copy = try core.value_clone(allocator, original);
    try std.testing.expectEqualStrings("hello", copy.text);
    try std.testing.expect(copy.text.ptr != original.text.ptr);
    core.value_deinit(allocator, copy);
    core.value_deinit(allocator, original);
    const blob = core.Value{ .blob = try allocator.dupe(u8, "\x00\xff") };
    const blob_copy = try core.value_clone(allocator, blob);
    try std.testing.expectEqualSlices(u8, "\x00\xff", blob_copy.blob);
    core.value_deinit(allocator, blob_copy);
    core.value_deinit(allocator, blob);
    const number = try core.value_clone(allocator, .{ .integer = -7 });
    try std.testing.expectEqual(@as(i64, -7), number.integer);
    core.value_deinit(allocator, number);
}

test "varint and record encoding round trip" {
    const values = [_]u64{ 0, 1, 127, 128, 16383, 16384, 4294967295, 18446744073709551615 };
    for (values) |value| {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        try core.append_varint(allocator, &bytes, value);
        try std.testing.expectEqual(core.varint_len(value), bytes.items.len);
        const read = core.read_varint(bytes.items, 0).?;
        try std.testing.expectEqual(value, read.value);
        try std.testing.expectEqual(bytes.items.len, read.length);
    }
    try std.testing.expect(core.read_varint(&.{0x80}, 0) == null);
    const database = try open_database();
    defer database.destroy();
    const record_values = [_]core.Value{
        .null,
        .{ .integer = 0 },
        .{ .integer = 1 },
        .{ .integer = -123456 },
        .{ .real = 2.5 },
        .{ .text = @constCast("héllo") },
        .{ .blob = @constCast("\x01\x02") },
    };
    const payload = try core.encode_record(allocator, &record_values);
    defer allocator.free(payload);
    const image = core.FileImage{
        .database = database,
        .image = "",
        .page_size = 4096,
        .page_count = 1,
        .reserved = 0,
    };
    const decoded = try core.decode_record(&image, payload);
    defer core.values_deinit(allocator, decoded);
    try std.testing.expectEqual(@as(usize, 7), decoded.len);
    try std.testing.expect(decoded[0] == .null);
    try std.testing.expectEqual(@as(i64, -123456), decoded[3].integer);
    try std.testing.expectEqual(@as(f64, 2.5), decoded[4].real);
    try std.testing.expectEqualStrings("héllo", decoded[5].text);
    try std.testing.expectEqualSlices(u8, "\x01\x02", decoded[6].blob);
}

test "real text rendering matches SQLite" {
    const cases = [_]struct { value: f64, text: []const u8 }{
        .{ .value = 1.0, .text = "1.0" },
        .{ .value = 0.30000000000000004, .text = "0.30000000000000004" },
        .{ .value = 1e20, .text = "1.0e+20" },
        .{ .value = 1e-5, .text = "1.0e-05" },
        .{ .value = 123456789.123456789, .text = "123456789.12345679" },
        .{ .value = 0.33333333333333332, .text = "0.3333333333333333" },
        .{ .value = -0.0, .text = "0.0" },
        .{ .value = std.math.inf(f64), .text = "Inf" },
        .{ .value = -std.math.inf(f64), .text = "-Inf" },
    };
    for (cases) |case| {
        const text = try core.real_to_text(allocator, case.value);
        defer allocator.free(text);
        try std.testing.expectEqualStrings(case.text, text);
    }
}

test "affinity cast compare and number prefix helpers" {
    try std.testing.expectEqual(core.Affinity.integer, core.affinity_of_type("INT"));
    try std.testing.expectEqual(core.Affinity.integer, core.affinity_of_type("BIGINT"));
    try std.testing.expectEqual(core.Affinity.text, core.affinity_of_type("VARCHAR(9)"));
    try std.testing.expectEqual(core.Affinity.text, core.affinity_of_type("CLOB"));
    try std.testing.expectEqual(core.Affinity.blob, core.affinity_of_type("BLOB"));
    try std.testing.expectEqual(core.Affinity.blob, core.affinity_of_type(null));
    try std.testing.expectEqual(core.Affinity.real, core.affinity_of_type("DOUBLE"));
    try std.testing.expectEqual(core.Affinity.numeric, core.affinity_of_type("DECIMAL"));
    const casted = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "1e3") },
        "INTEGER",
    );
    defer core.value_deinit(allocator, casted);
    try std.testing.expectEqual(@as(i64, 1), casted.integer);
    const applied = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42") },
        .integer,
    );
    defer core.value_deinit(allocator, applied);
    try std.testing.expectEqual(@as(i64, 42), applied.integer);
    try std.testing.expect(core.compare_values(.null, .{ .integer = -1 }, "BINARY") < 0);
    try std.testing.expect(core.compare_values(.{ .integer = 1 }, .{ .real = 1.5 }, "B") < 0);
    const word = core.Value{ .text = @constCast("a") };
    const bytes = core.Value{ .blob = @constCast("a") };
    try std.testing.expect(core.compare_values(word, bytes, "BINARY") < 0);
    const upper = core.Value{ .text = @constCast("A") };
    try std.testing.expectEqual(@as(i32, 0), core.compare_values(word, upper, "NOCASE"));
    const parsed = core.parse_number_prefix("  -12.5x").?;
    try std.testing.expectEqual(@as(f64, -12.5), parsed.real);
    try std.testing.expect(core.parse_number_prefix("abc") == null);
    try std.testing.expectEqual(@as(?i64, 7), core.value_to_integer(.{ .real = 7.9 }));
    try std.testing.expectEqual(@as(?f64, 3.0), core.value_to_real(.{ .integer = 3 }));
}

test "tokenizer and pattern matching helpers" {
    const database = try open_database();
    defer database.destroy();
    const tokens = try core.tokenize(database, "SELECT 'it''s', x'00ff', :name, ?12, 1.5e3");
    defer core.tokens_deinit(allocator, tokens);
    try std.testing.expectEqual(core.TokenKind.ident, tokens[0].kind);
    try std.testing.expectEqualStrings("it's", tokens[1].text);
    try std.testing.expectEqual(core.TokenKind.blob, tokens[3].kind);
    try std.testing.expectEqual(core.TokenKind.parameter, tokens[5].kind);
    try std.testing.expectEqualStrings(":name", tokens[5].text);
    try std.testing.expectEqualStrings("?12", tokens[7].text);
    try std.testing.expectEqual(core.TokenKind.number, tokens[9].kind);
    try std.testing.expect(core.like_match("a_c%", "abcxyz", null));
    try std.testing.expect(core.like_match("A%", "abc", null));
    try std.testing.expect(!core.like_match("a\\_c", "abc", '\\'));
    try std.testing.expect(core.like_match("a\\_c", "a_c", '\\'));
    try std.testing.expect(core.glob_match("a[bc]d", "abd"));
    try std.testing.expect(core.glob_match("a*d", "abcd"));
    try std.testing.expect(!core.glob_match("A*", "abc"));
}

test "error info carries code and message once" {
    const database = try open_database();
    defer database.destroy();
    try std.testing.expect(database.take_error() == null);
    try std.testing.expectError(
        error.SqliteError,
        database.exec("SELECT * FROM nope"),
    );
    const info = database.take_error().?;
    defer allocator.free(info.message);
    try std.testing.expectEqual(@as(i32, 1), info.code);
    try std.testing.expectEqualStrings("no such table: nope", info.message);
    try std.testing.expect(database.take_error() == null);
    try std.testing.expect(!database.is_transaction());
    try std.testing.expectEqual(@as(i64, 0), database.changes());
    try std.testing.expectEqual(@as(i64, 0), database.total_changes());
}

test "basic table insert select and column metadata" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT, score INT)");
    try database.exec("INSERT INTO t (name, score) VALUES ('one', 10), ('two', 20)");
    try expect_rows(database, "SELECT id, name FROM t ORDER BY id", &.{ "1|one", "2|two" });
    const statement = try database.prepare(
        "SELECT id, name AS label, count(*), 1 + 1 FROM t",
    );
    defer statement.destroy();
    const columns = statement.columns();
    try std.testing.expectEqual(@as(usize, 4), columns.len);
    try std.testing.expectEqualStrings("id", columns[0].name);
    try std.testing.expectEqualStrings("id", columns[0].column.?);
    try std.testing.expectEqualStrings("t", columns[0].table.?);
    try std.testing.expectEqualStrings("main", columns[0].database.?);
    try std.testing.expectEqualStrings("INTEGER", columns[0].type.?);
    try std.testing.expectEqualStrings("label", columns[1].name);
    try std.testing.expectEqualStrings("name", columns[1].column.?);
    try std.testing.expect(columns[2].column == null);
    try std.testing.expect(columns[3].table == null);
    try std.testing.expect(statement.is_readonly());
    try std.testing.expectEqual(@as(i64, 2), database.last_insert_rowid());
    try std.testing.expect(database.is_dirty());
    database.clear_dirty();
    try std.testing.expect(!database.is_dirty());
}

test "prepare reads the first statement and exec runs every statement" {
    const database = try open_database();
    defer database.destroy();
    const statement = try database.prepare("SELECT 1; SELECT 2");
    defer statement.destroy();
    try std.testing.expectEqualStrings("SELECT 1;", statement.source_sql());
    try std.testing.expect(try statement.step());
    try std.testing.expectEqual(@as(i64, 1), statement.column_value(0).integer);
    try std.testing.expect(!try statement.step());
    try database.exec("");
    try database.exec(" ; -- nothing\n");
    try database.exec("CREATE TABLE a (x); INSERT INTO a VALUES (1); INSERT INTO a VALUES (2)");
    try expect_scalar(database, "SELECT count(*) FROM a", "2");
    try expect_prepare_error(
        database,
        "  -- empty\n",
        1,
        "The SQL query contains no statements.",
    );
    try expect_prepare_error(database, "SELEC 1", 1, "near \"SELEC\": syntax error");
    try expect_prepare_error(database, "SELECT * FROM nope", 1, "no such table: nope");
}

test "parameters bind by index and name and expand" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (a TEXT, b INT)");
    const insert = try database.prepare("INSERT INTO t VALUES (:name, @count)");
    defer insert.destroy();
    try std.testing.expectEqual(@as(usize, 2), insert.parameter_count());
    try std.testing.expectEqualStrings(":name", insert.parameter_name(1).?);
    try std.testing.expectEqualStrings("@count", insert.parameter_name(2).?);
    try std.testing.expect(insert.parameter_name(3) == null);
    try insert.bind(1, .{ .text = try allocator.dupe(u8, "it's") });
    try insert.bind(2, .{ .integer = 3 });
    const expanded = try insert.expanded_sql(allocator);
    defer allocator.free(expanded);
    try std.testing.expectEqualStrings(
        "INSERT INTO t VALUES ('it''s', 3)",
        expanded,
    );
    try std.testing.expect(!insert.is_readonly());
    try std.testing.expect(!try insert.step());
    try expect_rows(database, "SELECT a, b FROM t", &.{"it's|3"});
    const query = try database.prepare("SELECT ?2, ?1, $named, ?");
    defer query.destroy();
    try std.testing.expectEqual(@as(usize, 4), query.parameter_count());
    try std.testing.expectEqualStrings("?2", query.parameter_name(2).?);
    try std.testing.expectEqualStrings("$named", query.parameter_name(3).?);
    try query.bind(1, .{ .integer = 10 });
    try query.bind(2, .{ .integer = 20 });
    try std.testing.expect(try query.step());
    try std.testing.expectEqual(@as(i64, 20), query.column_value(0).integer);
    try std.testing.expectEqual(@as(i64, 10), query.column_value(1).integer);
    try std.testing.expect(query.column_value(2) == .null);
    query.reset();
    query.clear_bindings();
    try std.testing.expect(try query.step());
    try std.testing.expect(query.column_value(0) == .null);
    if (query.bind(9, .{ .integer = 1 })) {
        return error.TestExpectedError;
    } else |err| {
        try std.testing.expectEqual(error.SqliteError, err);
    }
    const info = database.take_error().?;
    defer allocator.free(info.message);
    try std.testing.expectEqual(@as(i32, 25), info.code);
}

test "expressions arithmetic comparison and logic" {
    const database = try open_database();
    defer database.destroy();
    try expect_scalar(database, "SELECT 1 + 2 * 3", "7");
    try expect_scalar(database, "SELECT 1 || 2 * 3", "36");
    try expect_scalar(database, "SELECT 5 / 2", "2");
    try expect_scalar(database, "SELECT 5.0 / 2", "2.5");
    try expect_scalar(database, "SELECT 5 % 3", "2");
    try expect_scalar(database, "SELECT -5 % 3", "-2");
    try expect_scalar(database, "SELECT 1 / 0", "NULL");
    try expect_scalar(database, "SELECT 1.0 / 0", "NULL");
    try expect_scalar(database, "SELECT 9223372036854775807 + 1", "9.223372036854776e+18");
    try expect_scalar(database, "SELECT typeof(9223372036854775807 + 1)", "real");
    try expect_scalar(database, "SELECT 6 & 3", "2");
    try expect_scalar(database, "SELECT 6 | 3", "7");
    try expect_scalar(database, "SELECT 1 << 4", "16");
    try expect_scalar(database, "SELECT 256 >> 4", "16");
    try expect_scalar(database, "SELECT ~0", "-1");
    try expect_scalar(database, "SELECT NOT 0", "1");
    try expect_scalar(database, "SELECT 1 AND 0", "0");
    try expect_scalar(database, "SELECT 1 OR 0", "1");
    try expect_scalar(database, "SELECT NULL AND 0", "0");
    try expect_scalar(database, "SELECT NULL OR 1", "1");
    try expect_scalar(database, "SELECT 'a' || 'b' || 1", "ab1");
    try expect_scalar(database, "SELECT NULL || 'a'", "NULL");
    try expect_scalar(database, "SELECT 1 = 1.0", "1");
    try expect_scalar(database, "SELECT 1 <> 2", "1");
    try expect_scalar(database, "SELECT 'a' < 'b'", "1");
    try expect_scalar(database, "SELECT NULL < 1", "NULL");
    try expect_scalar(database, "SELECT NULL IS NULL", "1");
    try expect_scalar(database, "SELECT 1 IS NOT NULL", "1");
    try expect_scalar(database, "SELECT NULL IS DISTINCT FROM 1", "1");
    try expect_scalar(database, "SELECT 1 IS NOT DISTINCT FROM 1.0", "1");
    try expect_scalar(database, "SELECT 5 BETWEEN 1 AND 10", "1");
    try expect_scalar(database, "SELECT 5 NOT BETWEEN 6 AND 10", "1");
    try expect_scalar(database, "SELECT 2 IN (1, 2, 3)", "1");
    try expect_scalar(database, "SELECT 4 NOT IN (1, 2, 3)", "1");
    try expect_scalar(database, "SELECT CASE WHEN 1 > 2 THEN 'a' ELSE 'b' END", "b");
    try expect_scalar(database, "SELECT CASE 2 WHEN 1 THEN 'a' WHEN 2 THEN 'b' END", "b");
    try expect_scalar(database, "SELECT CAST('123abc' AS INTEGER)", "123");
    try expect_scalar(database, "SELECT CAST('1e3' AS INTEGER)", "1");
    try expect_scalar(database, "SELECT CAST(1.9 AS INTEGER)", "1");
    try expect_scalar(database, "SELECT CAST(1 AS TEXT)", "1");
    try expect_scalar(database, "SELECT CAST('2.5' AS REAL)", "2.5");
    try expect_scalar(database, "SELECT typeof(CAST('x' AS BLOB))", "blob");
    try expect_scalar(database, "SELECT 'abc' LIKE 'a%'", "1");
    try expect_scalar(database, "SELECT 'ABC' LIKE 'a%'", "1");
    try expect_scalar(database, "SELECT 'a%c' LIKE 'a\\%c' ESCAPE '\\'", "1");
    try expect_scalar(database, "SELECT 'abc' GLOB 'a*'", "1");
    try expect_scalar(database, "SELECT 'ABC' GLOB 'a*'", "0");
    try expect_scalar(database, "SELECT TRUE", "1");
    try expect_scalar(database, "SELECT FALSE", "0");
    try expect_scalar(database, "SELECT x'00ff'", "blob:00ff");
    try expect_scalar(database, "SELECT 'it''s'", "it's");
    try expect_scalar(database, "SELECT 0x10", "16");
}

test "affinity and comparison ordering" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t (a TEXT, b INT, c REAL, d BLOB, e NUMERIC, f)",
    );
    try database.exec("INSERT INTO t VALUES (1, '2', 3, 'x', '4.0', 5)");
    try expect_rows(
        database,
        "SELECT typeof(a), typeof(b), typeof(c), typeof(d), typeof(e), typeof(f) FROM t",
        &.{"text|integer|real|text|integer|integer"},
    );
    try expect_scalar(database, "SELECT count(*) FROM t WHERE b = '2'", "1");
    try expect_scalar(database, "SELECT count(*) FROM t WHERE a = 1", "1");
    try database.exec("CREATE TABLE o (v)");
    try database.exec("INSERT INTO o VALUES (x'00'), ('a'), (2), (NULL), (1.5)");
    try expect_rows(
        database,
        "SELECT typeof(v) FROM o ORDER BY v",
        &.{ "null", "real", "integer", "text", "blob" },
    );
    try expect_scalar(database, "SELECT '10' < 2", "0");
    try expect_scalar(database, "SELECT CAST('10' AS INTEGER) < 2", "0");
}

test "scalar functions" {
    const database = try open_database();
    defer database.destroy();
    try expect_scalar(database, "SELECT abs(-3)", "3");
    try expect_scalar(database, "SELECT abs(-3.5)", "3.5");
    try expect_scalar(database, "SELECT coalesce(NULL, NULL, 4)", "4");
    try expect_scalar(database, "SELECT ifnull(NULL, 'x')", "x");
    try expect_scalar(database, "SELECT nullif(1, 1)", "NULL");
    try expect_scalar(database, "SELECT iif(1, 'a', 'b')", "a");
    try expect_scalar(database, "SELECT length('héllo')", "5");
    try expect_scalar(database, "SELECT length(x'00ff')", "2");
    try expect_scalar(database, "SELECT octet_length('héllo')", "6");
    try expect_scalar(database, "SELECT lower('AbC')", "abc");
    try expect_scalar(database, "SELECT upper('aBc')", "ABC");
    try expect_scalar(database, "SELECT trim('  x  ')", "x");
    try expect_scalar(database, "SELECT ltrim('xxaxx', 'x')", "axx");
    try expect_scalar(database, "SELECT rtrim('xxaxx', 'x')", "xxa");
    try expect_scalar(database, "SELECT substr('héllo', 2, 2)", "él");
    try expect_scalar(database, "SELECT substr('hello', -2)", "lo");
    try expect_scalar(database, "SELECT replace('aaa', 'a', 'b')", "bbb");
    try expect_scalar(database, "SELECT instr('hello', 'll')", "3");
    try expect_scalar(database, "SELECT round(2.567, 2)", "2.57");
    try expect_scalar(database, "SELECT round(2.5)", "3.0");
    try expect_scalar(database, "SELECT typeof(NULL)", "null");
    try expect_scalar(database, "SELECT hex('ab')", "6162");
    try expect_scalar(database, "SELECT unhex('6162')", "blob:6162");
    try expect_scalar(database, "SELECT quote('it''s')", "'it''s'");
    try expect_scalar(database, "SELECT quote(NULL)", "NULL");
    try expect_scalar(database, "SELECT length(randomblob(8))", "8");
    try expect_scalar(database, "SELECT hex(zeroblob(3))", "000000");
    try expect_scalar(database, "SELECT sign(-2.5)", "-1");
    try expect_scalar(database, "SELECT char(72, 105)", "Hi");
    try expect_scalar(database, "SELECT unicode('é')", "233");
    try expect_scalar(
        database,
        "SELECT printf('%d-%s-%.2f-%x-%%', 7, 'a', 1.5, 255)",
        "7-a-1.50-ff-%",
    );
    try expect_scalar(database, "SELECT format('%05d', 42)", "00042");
    try expect_scalar(database, "SELECT likely(1)", "1");
    try expect_scalar(database, "SELECT unlikely(0)", "0");
    try expect_scalar(database, "SELECT glob('a*', 'abc')", "1");
    try expect_scalar(database, "SELECT like('a%', 'abc')", "1");
    try expect_scalar(database, "SELECT sqlite_version()", "3.54.1");
    try expect_scalar(database, "SELECT changes()", "0");
    try expect_scalar(database, "SELECT typeof(random())", "integer");
    try expect_prepare_error(database, "SELECT nosuchfn(1)", 1, "no such function: nosuchfn");
    try expect_prepare_error(
        database,
        "SELECT abs(1, 2)",
        1,
        "wrong number of arguments to function abs()",
    );
}

test "date and time functions" {
    const database = try open_database();
    defer database.destroy();
    try expect_scalar(database, "SELECT date('2024-02-29', '+1 day')", "2024-03-01");
    try expect_scalar(
        database,
        "SELECT datetime('2024-01-01 12:00', '+1 month')",
        "2024-02-01 12:00:00",
    );
    try expect_scalar(database, "SELECT time('2024-01-01 12:34:56')", "12:34:56");
    try expect_scalar(database, "SELECT julianday('2024-01-01')", "2460310.5");
    try expect_scalar(database, "SELECT unixepoch('2024-01-01')", "1704067200");
    try expect_scalar(database, "SELECT date(1704067200, 'unixepoch')", "2024-01-01");
    try expect_scalar(
        database,
        "SELECT strftime('%Y-%m-%d %H:%M', '2024-03-05 06:07:08')",
        "2024-03-05 06:07",
    );
    try expect_scalar(database, "SELECT date('2024-01-31', '+1 month')", "2024-03-02");
    try expect_scalar(database, "SELECT date('not a date')", "NULL");
    try expect_scalar(database, "SELECT length(date('now'))", "10");
    try expect_scalar(database, "SELECT typeof(current_timestamp)", "text");
}

test "constraints defaults collations and generated columns" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\CREATE TABLE t (
        \\  id INTEGER PRIMARY KEY AUTOINCREMENT,
        \\  a TEXT UNIQUE COLLATE NOCASE,
        \\  b INT NOT NULL DEFAULT 5 CHECK (b > 0),
        \\  c TEXT DEFAULT 'hi',
        \\  d INT GENERATED ALWAYS AS (b + 1) VIRTUAL,
        \\  e INT GENERATED ALWAYS AS (b + 2) STORED
        \\)
    );
    try database.exec("INSERT INTO t (a) VALUES ('One')");
    try expect_rows(database, "SELECT id, a, b, c, d, e FROM t", &.{"1|One|5|hi|6|7"});
    try expect_exec_error(
        database,
        "INSERT INTO t (a) VALUES ('one')",
        2067,
        "UNIQUE constraint failed: t.a",
    );
    try expect_exec_error(
        database,
        "INSERT INTO t (a, b) VALUES ('two', NULL)",
        1299,
        "NOT NULL constraint failed: t.b",
    );
    try expect_exec_error(
        database,
        "INSERT INTO t (a, b) VALUES ('two', -1)",
        275,
        "CHECK constraint failed: b > 0",
    );
    try database.exec("DELETE FROM t");
    try database.exec("INSERT INTO t (a) VALUES ('next')");
    try expect_scalar(database, "SELECT id FROM t", "2");
    try expect_scalar(database, "SELECT seq FROM sqlite_sequence WHERE name = 't'", "2");
    try database.exec("CREATE TABLE pk (a TEXT PRIMARY KEY, b)");
    try database.exec("INSERT INTO pk VALUES (NULL, 1), (NULL, 2)");
    try expect_scalar(database, "SELECT count(*) FROM pk", "2");
    try database.exec("CREATE TABLE cpk (a, b, PRIMARY KEY (a, b))");
    try database.exec("INSERT INTO cpk VALUES (1, 'x')");
    try expect_exec_error(
        database,
        "INSERT INTO cpk VALUES (1, 'x')",
        1555,
        "UNIQUE constraint failed: cpk.a, cpk.b",
    );
    try database.exec("CREATE TABLE rt (a TEXT COLLATE RTRIM UNIQUE)");
    try database.exec("INSERT INTO rt VALUES ('x')");
    try expect_exec_error(
        database,
        "INSERT INTO rt VALUES ('x  ')",
        2067,
        "UNIQUE constraint failed: rt.a",
    );
}

test "without rowid and strict tables" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE wr (a TEXT, b INT, c TEXT, PRIMARY KEY (b, a)) WITHOUT ROWID",
    );
    try database.exec("INSERT INTO wr VALUES ('x', 2, 'q'), ('y', 1, 'p')");
    try expect_rows(database, "SELECT a, b, c FROM wr", &.{ "y|1|p", "x|2|q" });
    try expect_prepare_error(database, "SELECT rowid FROM wr", 1, "no such column: rowid");
    try expect_exec_error(
        database,
        "INSERT INTO wr VALUES ('y', 1, 'z')",
        1555,
        "UNIQUE constraint failed: wr.b, wr.a",
    );
    try database.exec("CREATE TABLE st (a INT, b TEXT) STRICT");
    try database.exec("INSERT INTO st VALUES (1, 'x')");
    try expect_exec_error(
        database,
        "INSERT INTO st VALUES ('x', 'y')",
        3091,
        "cannot store TEXT value in INT column st.a",
    );
}

test "insert forms returning and upsert" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT UNIQUE, b INT DEFAULT 1)");
    try expect_rows(
        database,
        "INSERT INTO t (a) VALUES ('one'), ('two') RETURNING id, a",
        &.{ "1|one", "2|two" },
    );
    try database.exec("INSERT OR IGNORE INTO t (a) VALUES ('one'), ('three')");
    try expect_scalar(database, "SELECT count(*) FROM t", "3");
    try database.exec("REPLACE INTO t (id, a, b) VALUES (1, 'uno', 9)");
    try expect_rows(database, "SELECT a, b FROM t WHERE id = 1", &.{"uno|9"});
    try expect_rows(
        database,
        "INSERT INTO t (a, b) VALUES ('uno', 5) ON CONFLICT (a) " ++
            "DO UPDATE SET b = excluded.b RETURNING id, b",
        &.{"1|5"},
    );
    try expect_rows(
        database,
        "INSERT INTO t (a) VALUES ('uno') ON CONFLICT DO NOTHING RETURNING id",
        &.{},
    );
    try database.exec("CREATE TABLE copy_t (a TEXT, b INT)");
    try database.exec("INSERT INTO copy_t SELECT a, b FROM t WHERE id = 1");
    try expect_rows(database, "SELECT a, b FROM copy_t", &.{"uno|5"});
    try database.exec("CREATE TABLE defaults_t (a INT DEFAULT 4, b TEXT DEFAULT 'x')");
    try database.exec("INSERT INTO defaults_t DEFAULT VALUES");
    try expect_rows(database, "SELECT a, b FROM defaults_t", &.{"4|x"});
    try expect_exec_error(
        database,
        "INSERT INTO t (a, b) VALUES ('x')",
        1,
        "table t has 2 columns but 1 values were supplied",
    );
    try expect_exec_error(
        database,
        "INSERT INTO t (zzz) VALUES (1)",
        1,
        "table t has no column named zzz",
    );
    try expect_scalar(database, "SELECT changes()", "1");
    try std.testing.expect(database.total_changes() >= 5);
}

test "select joins grouping compounds and ctes" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\CREATE TABLE dept (id INTEGER PRIMARY KEY, name TEXT);
        \\CREATE TABLE emp (id INTEGER PRIMARY KEY, dept_id INT, name TEXT, pay INT);
        \\INSERT INTO dept VALUES (1, 'eng'), (2, 'ops'), (3, 'empty');
        \\INSERT INTO emp VALUES (1, 1, 'amy', 10), (2, 1, 'bob', 20), (3, 2, 'cat', 5);
    );
    try expect_rows(
        database,
        "SELECT emp.name, dept.name FROM emp JOIN dept ON dept.id = emp.dept_id ORDER BY emp.id",
        &.{ "amy|eng", "bob|eng", "cat|ops" },
    );
    try expect_rows(
        database,
        "SELECT dept.name, count(emp.id) FROM dept LEFT JOIN emp " ++
            "ON emp.dept_id = dept.id GROUP BY dept.id ORDER BY dept.id",
        &.{ "eng|2", "ops|1", "empty|0" },
    );
    try expect_rows(
        database,
        "SELECT dept.name FROM dept RIGHT JOIN emp ON emp.dept_id = dept.id ORDER BY emp.id",
        &.{ "eng", "eng", "ops" },
    );
    try expect_scalar(
        database,
        "SELECT count(*) FROM dept FULL JOIN emp ON emp.dept_id = dept.id",
        "4",
    );
    try database.exec("CREATE TABLE u1 (id INT, v TEXT); CREATE TABLE u2 (id INT, w TEXT)");
    try database.exec("INSERT INTO u1 VALUES (1, 'a'); INSERT INTO u2 VALUES (1, 'b')");
    try expect_rows(database, "SELECT id, v, w FROM u1 JOIN u2 USING (id)", &.{"1|a|b"});
    try expect_rows(
        database,
        "SELECT dept_id, sum(pay), avg(pay), min(pay), max(pay) FROM emp " ++
            "GROUP BY dept_id ORDER BY dept_id",
        &.{ "1|30|15.0|10|20", "2|5|5.0|5|5" },
    );
    try expect_rows(
        database,
        "SELECT dept_id FROM emp GROUP BY dept_id HAVING sum(pay) > 10",
        &.{"1"},
    );
    try expect_scalar(database, "SELECT count(DISTINCT dept_id) FROM emp", "2");
    try expect_scalar(
        database,
        "SELECT sum(pay) FILTER (WHERE pay > 6) FROM emp",
        "30",
    );
    try expect_scalar(
        database,
        "SELECT group_concat(name, ',') FROM (SELECT name FROM emp ORDER BY id)",
        "amy,bob,cat",
    );
    try expect_scalar(
        database,
        "SELECT string_agg(name, ';') FROM (SELECT name FROM emp ORDER BY id)",
        "amy;bob;cat",
    );
    try expect_rows(database, "SELECT DISTINCT dept_id FROM emp ORDER BY 1", &.{ "1", "2" });
    try expect_rows(
        database,
        "SELECT name FROM emp ORDER BY pay DESC NULLS LAST LIMIT 2 OFFSET 1",
        &.{ "amy", "cat" },
    );
    try expect_rows(
        database,
        "SELECT 1 UNION SELECT 1 UNION ALL SELECT 2 ORDER BY 1",
        &.{ "1", "2" },
    );
    try expect_rows(database, "SELECT 1 INTERSECT SELECT 1", &.{"1"});
    try expect_rows(database, "SELECT 1 EXCEPT SELECT 1", &.{});
    try expect_rows(database, "VALUES (1, 'a'), (2, 'b')", &.{ "1|a", "2|b" });
    try expect_scalar(
        database,
        "WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM n " ++
            "WHERE x < 5) SELECT sum(x) FROM n",
        "15",
    );
    try expect_rows(
        database,
        "WITH big AS (SELECT name FROM emp WHERE pay > 6) SELECT name FROM big ORDER BY name",
        &.{ "amy", "bob" },
    );
    try expect_scalar(
        database,
        "SELECT (SELECT max(pay) FROM emp)",
        "20",
    );
    try expect_scalar(
        database,
        "SELECT EXISTS (SELECT 1 FROM emp WHERE name = 'amy')",
        "1",
    );
    try expect_scalar(
        database,
        "SELECT count(*) FROM emp WHERE dept_id IN (SELECT id FROM dept WHERE name = 'eng')",
        "2",
    );
    try database.exec("CREATE VIEW emp_names AS SELECT id, name FROM emp");
    try expect_rows(
        database,
        "SELECT name FROM emp_names ORDER BY id",
        &.{ "amy", "bob", "cat" },
    );
}

test "update delete and returning" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\CREATE TABLE t (id INTEGER PRIMARY KEY, a INT, b TEXT);
        \\CREATE TABLE src (id INT, b TEXT);
        \\INSERT INTO t VALUES (1, 10, 'x'), (2, 20, 'y'), (3, 30, 'z');
        \\INSERT INTO src VALUES (2, 'why');
    );
    try expect_rows(
        database,
        "UPDATE t SET b = src.b FROM src WHERE src.id = t.id RETURNING t.id, t.b",
        &.{"2|why"},
    );
    try expect_rows(
        database,
        "UPDATE t SET a = a + 1 WHERE id = 1 RETURNING id, a",
        &.{"1|11"},
    );
    try std.testing.expectEqual(@as(i64, 1), database.changes());
    try expect_rows(
        database,
        "DELETE FROM t WHERE a >= 30 RETURNING id",
        &.{"3"},
    );
    try expect_rows(database, "SELECT id, a, b FROM t ORDER BY id", &.{ "1|11|x", "2|20|why" });
    try database.exec("DELETE FROM t");
    try expect_scalar(database, "SELECT count(*) FROM t", "0");
    try std.testing.expectEqual(@as(i64, 2), database.changes());
}

test "indexes drop and alter" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT, b INT)");
    try database.exec("INSERT INTO t (a, b) VALUES ('one', 1), ('two', 2)");
    try database.exec("CREATE UNIQUE INDEX idx_a ON t (a)");
    try expect_exec_error(
        database,
        "INSERT INTO t (a, b) VALUES ('one', 3)",
        2067,
        "UNIQUE constraint failed: t.a",
    );
    try database.exec("CREATE INDEX idx_expr ON t (b + 1) WHERE b > 1");
    try database.exec("ALTER TABLE t ADD COLUMN c TEXT DEFAULT 'new'");
    try expect_rows(database, "SELECT c FROM t ORDER BY id", &.{ "new", "new" });
    try database.exec("ALTER TABLE t RENAME COLUMN a TO label");
    try expect_rows(database, "SELECT label FROM t ORDER BY id", &.{ "one", "two" });
    try database.exec("ALTER TABLE t RENAME TO renamed");
    try expect_scalar(database, "SELECT count(*) FROM renamed", "2");
    try database.exec("ALTER TABLE renamed DROP COLUMN c");
    try expect_prepare_error(database, "SELECT c FROM renamed", 1, "no such column: c");
    try database.exec("DROP INDEX idx_a");
    try database.exec("INSERT INTO renamed (label, b) VALUES ('one', 4)");
    try database.exec("DROP TABLE IF EXISTS missing_table");
    try expect_exec_error(database, "DROP TABLE missing_table", 1, "no such table: missing_table");
    try expect_exec_error(
        database,
        "CREATE TABLE renamed (x)",
        1,
        "table renamed already exists",
    );
    try database.exec("CREATE TABLE IF NOT EXISTS renamed (x)");
    try database.exec("CREATE VIEW v AS SELECT id FROM renamed");
    try database.exec("DROP VIEW v");
    try database.exec("REINDEX");
    try database.exec("ANALYZE");
    try expect_scalar(database, "SELECT count(*) FROM sqlite_stat1", "0");
}

test "foreign keys and actions" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\CREATE TABLE parent (id INTEGER PRIMARY KEY, name TEXT);
        \\CREATE TABLE child (
        \\  id INTEGER PRIMARY KEY,
        \\  parent_id INT REFERENCES parent(id) ON DELETE CASCADE ON UPDATE CASCADE
        \\);
        \\INSERT INTO parent VALUES (1, 'p');
        \\INSERT INTO child VALUES (1, 1);
    );
    try expect_exec_error(
        database,
        "INSERT INTO child VALUES (2, 99)",
        787,
        "FOREIGN KEY constraint failed",
    );
    try database.exec("UPDATE parent SET id = 2 WHERE id = 1");
    try expect_scalar(database, "SELECT parent_id FROM child", "2");
    try database.exec("DELETE FROM parent WHERE id = 2");
    try expect_scalar(database, "SELECT count(*) FROM child", "0");
    try database.exec("PRAGMA foreign_keys = OFF");
    try database.exec("INSERT INTO child VALUES (3, 99)");
    try expect_scalar(database, "SELECT count(*) FROM child", "1");
    try expect_rows(database, "PRAGMA foreign_key_check", &.{"child|3|parent|0"});
    try database.exec("PRAGMA foreign_keys = ON");
    try expect_scalar(database, "PRAGMA foreign_keys", "1");
}

test "transactions and savepoints" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (a INT)");
    try std.testing.expect(!database.is_transaction());
    try database.exec("BEGIN");
    try std.testing.expect(database.is_transaction());
    try database.exec("INSERT INTO t VALUES (1)");
    try expect_exec_error(
        database,
        "BEGIN",
        1,
        "cannot start a transaction within a transaction",
    );
    try database.exec("SAVEPOINT s1");
    try database.exec("INSERT INTO t VALUES (2)");
    try database.exec("ROLLBACK TO s1");
    try expect_scalar(database, "SELECT count(*) FROM t", "1");
    try database.exec("INSERT INTO t VALUES (3)");
    try database.exec("RELEASE s1");
    try std.testing.expect(database.is_transaction());
    try database.exec("COMMIT");
    try std.testing.expect(!database.is_transaction());
    try expect_rows(database, "SELECT a FROM t ORDER BY a", &.{ "1", "3" });
    try database.exec("BEGIN IMMEDIATE");
    try database.exec("INSERT INTO t VALUES (4)");
    try database.exec("ROLLBACK");
    try expect_scalar(database, "SELECT count(*) FROM t", "2");
    try database.exec("SAVEPOINT outer_sp");
    try std.testing.expect(database.is_transaction());
    try database.exec("INSERT INTO t VALUES (5)");
    try database.exec("RELEASE outer_sp");
    try std.testing.expect(!database.is_transaction());
    try expect_scalar(database, "SELECT count(*) FROM t", "3");
    try expect_exec_error(
        database,
        "COMMIT",
        1,
        "cannot commit - no transaction is active",
    );
    try expect_exec_error(database, "RELEASE nope", 1, "no such savepoint: nope");
    try database.exec("BEGIN EXCLUSIVE");
    try database.exec("END");
}

test "pragmas" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\CREATE TABLE t (id INTEGER PRIMARY KEY, a TEXT UNIQUE NOT NULL DEFAULT 'x');
        \\CREATE INDEX idx_t_a ON t (a);
        \\CREATE TABLE child (pid INT REFERENCES t(id));
    );
    try expect_rows(
        database,
        "PRAGMA table_info(t)",
        &.{ "0|id|INTEGER|0|NULL|1", "1|a|TEXT|1|'x'|0" },
    );
    try expect_scalar(database, "SELECT count(*) FROM pragma_table_xinfo('t')", "2");
    try expect_rows(
        database,
        "SELECT name, \"unique\", origin FROM pragma_index_list('t') ORDER BY seq",
        &.{ "idx_t_a|0|c", "sqlite_autoindex_t_1|1|u" },
    );
    try expect_rows(
        database,
        "SELECT seqno, cid, name FROM pragma_index_info('idx_t_a')",
        &.{"0|1|a"},
    );
    try expect_scalar(
        database,
        "SELECT \"table\" FROM pragma_foreign_key_list('child')",
        "t",
    );
    try database.exec("PRAGMA user_version = 7");
    try expect_scalar(database, "PRAGMA user_version", "7");
    try std.testing.expectEqual(@as(i32, 7), database.user_version());
    database.set_application_id(99);
    try expect_scalar(database, "PRAGMA application_id", "99");
    try std.testing.expectEqual(@as(i32, 99), database.application_id());
    try expect_scalar(database, "PRAGMA encoding", "UTF-8");
    try expect_scalar(database, "PRAGMA page_size", "4096");
    try expect_scalar(database, "PRAGMA journal_mode", "delete");
    try expect_scalar(database, "PRAGMA journal_mode = WAL", "wal");
    try expect_scalar(database, "PRAGMA journal_mode = DELETE", "delete");
    try expect_scalar(database, "PRAGMA integrity_check", "ok");
    try expect_scalar(database, "PRAGMA quick_check", "ok");
    try expect_rows(database, "PRAGMA wal_checkpoint", &.{"0|0|0"});
    try expect_rows(database, "PRAGMA optimize", &.{});
    try expect_rows(database, "PRAGMA no_such_pragma_here", &.{});
    try expect_scalar(database, "SELECT count(*) FROM pragma_database_list", "2");
    try expect_scalar(database, "SELECT count(*) FROM pragma_compile_options", "4");
    try expect_scalar(database, "PRAGMA schema_version", "3");
    const page_count = try database.prepare("PRAGMA page_count");
    defer page_count.destroy();
    try std.testing.expect(try page_count.step());
    try std.testing.expect(page_count.column_value(0).integer >= 1);
}

test "explain vacuum and unsupported statements" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (a INT)");
    const plan = try database.prepare("EXPLAIN QUERY PLAN SELECT * FROM t");
    defer plan.destroy();
    try std.testing.expectEqual(@as(usize, 4), plan.column_count());
    try std.testing.expectEqualStrings("detail", plan.columns()[3].name);
    try std.testing.expect(try plan.step());
    try std.testing.expectEqualStrings("SCAN t", plan.column_value(3).text);
    const explain = try database.prepare("EXPLAIN SELECT * FROM t");
    defer explain.destroy();
    try std.testing.expectEqual(@as(usize, 8), explain.column_count());
    try std.testing.expectEqualStrings("opcode", explain.columns()[1].name);
    try database.exec("VACUUM");
    try expect_exec_error(
        database,
        "ATTACH 'other.db' AS other",
        1,
        "attached databases are not supported",
    );
    try expect_exec_error(
        database,
        "CREATE TRIGGER trg AFTER INSERT ON t BEGIN SELECT 1; END",
        1,
        "triggers are not supported",
    );
    try expect_exec_error(
        database,
        "CREATE VIRTUAL TABLE ft USING fts5(x)",
        1,
        "no such module: fts5",
    );
    try expect_exec_error(
        database,
        "SELECT row_number() OVER () FROM t",
        1,
        "window functions are not supported",
    );
}

//
// A registered scalar function that doubles an integer argument.
//
pub fn double_value(context: ?*anyopaque, args: []const core.Value) anyerror!core.Value {
    _ = context;
    if (args.len != 1 or args[0] != .integer) {
        return .null;
    }
    return .{ .integer = args[0].integer * 2 };
}

//
// A registered scalar function that raises an error.
//
pub fn failing_value(context: ?*anyopaque, args: []const core.Value) anyerror!core.Value {
    _ = context;
    _ = args;
    return error.CustomFailure;
}

//
// The start step of a registered aggregate that sums integers.
//
pub fn sum_start(context: ?*anyopaque) anyerror!core.Value {
    _ = context;
    return .{ .integer = 0 };
}

//
// The step of a registered aggregate that sums integers.
//
pub fn sum_step(
    context: ?*anyopaque,
    accumulator: core.Value,
    args: []const core.Value,
) anyerror!core.Value {
    _ = context;
    var total: i64 = 0;
    if (accumulator == .integer) {
        total = accumulator.integer;
    }
    if (args.len == 1 and args[0] == .integer) {
        total += args[0].integer;
    }
    return .{ .integer = total };
}

//
// The result step of a registered aggregate that sums integers.
//
pub fn sum_result(context: ?*anyopaque, accumulator: core.Value) anyerror!core.Value {
    _ = context;
    return accumulator;
}

test "registered scalar and aggregate functions" {
    const database = try open_database();
    defer database.destroy();
    try database.register_function(.{
        .name = "double_it",
        .arg_count = 1,
        .context = null,
        .call = double_value,
    });
    try expect_scalar(database, "SELECT double_it(21)", "42");
    try database.register_aggregate(.{
        .name = "my_sum",
        .arg_count = 1,
        .context = null,
        .start = sum_start,
        .step = sum_step,
        .result = sum_result,
    });
    try database.exec("CREATE TABLE t (a INT); INSERT INTO t VALUES (1), (2), (3)");
    try expect_scalar(database, "SELECT my_sum(a) FROM t", "6");
    try database.register_function(.{
        .name = "fail_it",
        .arg_count = 0,
        .context = null,
        .call = failing_value,
    });
    try expect_exec_error(
        database,
        "SELECT fail_it()",
        1,
        "user-defined function raised exception",
    );
}

test "serialize and deserialize round trip" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        \\PRAGMA user_version = 3;
        \\CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT UNIQUE, data BLOB);
        \\INSERT INTO t VALUES (1, 'one', x'00ff'), (5, 'five', NULL);
        \\CREATE TABLE wr (a TEXT, b INT, PRIMARY KEY (b, a)) WITHOUT ROWID;
        \\INSERT INTO wr VALUES ('x', 1), ('y', 2);
        \\CREATE INDEX idx_t_name ON t (name DESC);
        \\CREATE VIEW v AS SELECT id, name FROM t;
    );
    const image = try database.serialize(allocator);
    defer allocator.free(image);
    try std.testing.expectEqualStrings("SQLite format 3\x00", image[0..16]);
    try std.testing.expect(image.len % 4096 == 0);
    const loaded = try open_database();
    defer loaded.destroy();
    try loaded.deserialize(image);
    try std.testing.expect(!loaded.is_dirty());
    try std.testing.expectEqual(@as(i32, 3), loaded.user_version());
    try expect_rows(loaded, "SELECT id, name, data FROM t ORDER BY id", &.{
        "1|one|blob:00ff",
        "5|five|NULL",
    });
    try expect_rows(loaded, "SELECT a, b FROM wr", &.{ "x|1", "y|2" });
    try expect_rows(loaded, "SELECT name FROM v ORDER BY id", &.{ "one", "five" });
    try loaded.exec("INSERT INTO t (name) VALUES ('six')");
    try expect_scalar(loaded, "SELECT id FROM t WHERE name = 'six'", "6");
    const second = try loaded.serialize(allocator);
    defer allocator.free(second);
    const reloaded = try open_database();
    defer reloaded.destroy();
    try reloaded.deserialize(second);
    try expect_scalar(reloaded, "SELECT count(*) FROM t", "3");
}

test "serialize handles many rows and overflow values" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("PRAGMA page_size = 512");
    try database.exec("CREATE TABLE big (id INTEGER PRIMARY KEY, body TEXT)");
    const statement = try database.prepare("INSERT INTO big (id, body) VALUES (?, ?)");
    defer statement.destroy();
    for (0..300) |index| {
        statement.reset();
        try statement.bind(1, .{ .integer = @intCast(index + 1) });
        const body = try std.fmt.allocPrint(
            allocator,
            "row-{d}-{s}",
            .{ index, "x" ** 40 },
        );
        try statement.bind(2, .{ .text = body });
        try std.testing.expect(!try statement.step());
    }
    const large = try allocator.alloc(u8, 20000);
    @memset(large, 'y');
    statement.reset();
    try statement.bind(1, .{ .integer = 1000 });
    try statement.bind(2, .{ .text = large });
    try std.testing.expect(!try statement.step());
    try database.exec(
        "CREATE TABLE wr (a TEXT, b INT, PRIMARY KEY (b, a)) WITHOUT ROWID",
    );
    try database.exec("CREATE INDEX idx_big_body ON big (body)");
    const wr_insert = try database.prepare("INSERT INTO wr VALUES (?, ?)");
    defer wr_insert.destroy();
    for (0..300) |index| {
        wr_insert.reset();
        const label = try std.fmt.allocPrint(allocator, "w{d}", .{index});
        try wr_insert.bind(1, .{ .text = label });
        try wr_insert.bind(2, .{ .integer = @intCast(index) });
        try std.testing.expect(!try wr_insert.step());
    }
    const image = try database.serialize(allocator);
    defer allocator.free(image);
    try std.testing.expect(image.len > 512 * 10);
    const loaded = try open_database();
    defer loaded.destroy();
    try loaded.deserialize(image);
    try expect_scalar(loaded, "SELECT count(*) FROM big", "301");
    try expect_scalar(loaded, "SELECT count(*) FROM wr", "300");
    try expect_scalar(loaded, "SELECT a FROM wr WHERE b = 299", "w299");
    try expect_scalar(loaded, "SELECT sum(b) FROM wr", "44850");
    try expect_scalar(loaded, "SELECT length(body) FROM big WHERE id = 1000", "20000");
    try expect_scalar(
        loaded,
        "SELECT substr(body, 1, 6) FROM big WHERE id = 300",
        "row-29",
    );
}

test "deserialize rejects bad images and keeps standing content" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t (a INT); INSERT INTO t VALUES (1)");
    if (database.deserialize("not a database image at all........")) {
        return error.TestExpectedError;
    } else |err| {
        try std.testing.expectEqual(error.SqliteError, err);
    }
    const info = database.take_error().?;
    defer allocator.free(info.message);
    try std.testing.expectEqual(@as(i32, 11), info.code);
    try std.testing.expectEqualStrings("database disk image is malformed", info.message);
    try expect_scalar(database, "SELECT a FROM t", "1");
    try database.deserialize("");
    try expect_prepare_error(database, "SELECT a FROM t", 1, "no such table: t");
}

test "allocation failure leaves no leaks on create and query paths" {
    const failing = std.testing.FailingAllocator.init(allocator, .{});
    _ = failing;
    const check = struct {
        pub fn run(alloc: std.mem.Allocator) !void {
            const database = try core.Database.create(alloc);
            defer database.destroy();
            try database.exec("CREATE TABLE t (a TEXT, b INT)");
            try database.exec("INSERT INTO t VALUES ('one', 1), ('two', 2)");
            const statement = try database.prepare("SELECT a, b FROM t ORDER BY b");
            defer statement.destroy();
            while (try statement.step()) {}
            const image = try database.serialize(alloc);
            defer alloc.free(image);
            const loaded = try core.Database.create(alloc);
            defer loaded.destroy();
            try loaded.deserialize(image);
        }
    };
    try std.testing.checkAllAllocationFailures(allocator, check.run, .{});
}


//
// A database image Node v26 node:sqlite wrote, with a rowid table, a WITHOUT ROWID table,
// generated columns, an index and a view at a page size of 512.
//
const node_fixture = [_]u8{
    83, 81, 76, 105, 116, 101, 32, 102, 111, 114, 109, 97, 116, 32, 51, 0,
    2, 0, 1, 1, 0, 64, 32, 32, 0, 0, 0, 10, 0, 0, 0, 7,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 4,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 7,
    0, 0, 0, 0, 0, 0, 48, 57, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 10,
    0, 46, 153, 177, 5, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 7,
    1, 28, 0, 165, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 117, 4, 7, 23, 15, 15, 1, 129, 89, 116, 97,
    98, 108, 101, 103, 103, 5, 67, 82, 69, 65, 84, 69, 32, 84, 65, 66,
    76, 69, 32, 103, 40, 97, 32, 73, 78, 84, 44, 32, 98, 32, 73, 78,
    84, 32, 71, 69, 78, 69, 82, 65, 84, 69, 68, 32, 65, 76, 87, 65,
    89, 83, 32, 65, 83, 32, 40, 97, 43, 49, 41, 32, 86, 73, 82, 84,
    85, 65, 76, 44, 32, 99, 32, 73, 78, 84, 32, 71, 69, 78, 69, 82,
    65, 84, 69, 68, 32, 65, 76, 87, 65, 89, 83, 32, 65, 83, 32, 40,
    97, 43, 50, 41, 32, 83, 84, 79, 82, 69, 68, 41, 87, 3, 7, 23,
    17, 17, 1, 129, 25, 116, 97, 98, 108, 101, 119, 114, 119, 114, 4, 67,
    82, 69, 65, 84, 69, 32, 84, 65, 66, 76, 69, 32, 119, 114, 40, 97,
    32, 84, 69, 88, 84, 44, 32, 98, 32, 73, 78, 84, 44, 32, 99, 32,
    84, 69, 88, 84, 44, 32, 80, 82, 73, 77, 65, 82, 89, 32, 75, 69,
    89, 40, 98, 44, 97, 41, 41, 32, 87, 73, 84, 72, 79, 85, 84, 32,
    82, 79, 87, 73, 68, 94, 1, 7, 23, 15, 15, 1, 129, 43, 116, 97,
    98, 108, 101, 116, 116, 2, 67, 82, 69, 65, 84, 69, 32, 84, 65, 66,
    76, 69, 32, 116, 40, 105, 100, 32, 73, 78, 84, 69, 71, 69, 82, 32,
    80, 82, 73, 77, 65, 82, 89, 32, 75, 69, 89, 44, 32, 110, 97, 109,
    101, 32, 84, 69, 88, 84, 32, 85, 78, 73, 81, 85, 69, 44, 32, 115,
    99, 111, 114, 101, 32, 82, 69, 65, 76, 44, 32, 100, 97, 116, 97, 32,
    66, 76, 79, 66, 41, 33, 2, 6, 23, 53, 15, 1, 0, 105, 110, 100,
    101, 120, 115, 113, 108, 105, 116, 101, 95, 97, 117, 116, 111, 105, 110, 100,
    101, 120, 95, 116, 95, 49, 116, 3, 0, 0, 0, 8, 0, 0, 0, 0,
    13, 0, 0, 0, 3, 1, 208, 0, 1, 236, 1, 226, 1, 208, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    16, 10, 5, 0, 19, 7, 12, 116, 101, 110, 191, 208, 0, 0, 0, 0,
    0, 0, 8, 2, 5, 0, 19, 0, 0, 116, 119, 111, 18, 1, 5, 0,
    19, 7, 16, 111, 110, 101, 63, 248, 0, 0, 0, 0, 0, 0, 0, 255,
    10, 0, 0, 0, 3, 1, 233, 0, 1, 249, 1, 233, 1, 241, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 3, 19, 1, 116, 101, 110,
    10, 7, 3, 19, 1, 116, 119, 111, 2, 6, 3, 19, 9, 111, 110, 101,
    10, 0, 0, 0, 2, 1, 241, 0, 1, 249, 1, 241, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 7, 4, 1, 15, 15, 2, 121, 113, 6, 4, 9, 15, 15, 120, 112,
    13, 0, 0, 0, 2, 1, 242, 0, 1, 249, 1, 242, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 5, 2, 3, 1, 1, 20, 22, 5, 1, 3, 1, 1, 10, 12,
    10, 0, 0, 0, 3, 1, 226, 0, 1, 244, 1, 231, 1, 226, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 4, 3, 0, 1, 2, 12, 3, 7, 1, 191, 208, 0, 0, 0,
    0, 0, 0, 10, 11, 3, 7, 9, 63, 248, 0, 0, 0, 0, 0, 0,
    13, 1, 248, 0, 6, 0, 34, 0, 1, 117, 1, 213, 1, 28, 0, 165,
    0, 98, 0, 34, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 62, 6, 6, 21, 15, 15, 8, 113, 118, 105, 101, 119, 118, 118,
    67, 82, 69, 65, 84, 69, 32, 86, 73, 69, 87, 32, 118, 32, 65, 83,
    32, 83, 69, 76, 69, 67, 84, 32, 105, 100, 44, 32, 110, 97, 109, 101,
    32, 70, 82, 79, 77, 32, 116, 32, 87, 72, 69, 82, 69, 32, 105, 100,
    62, 49, 65, 5, 6, 23, 35, 15, 1, 95, 105, 110, 100, 101, 120, 105,
    100, 120, 95, 116, 95, 115, 99, 111, 114, 101, 116, 6, 67, 82, 69, 65,
    84, 69, 32, 73, 78, 68, 69, 88, 32, 105, 100, 120, 95, 116, 95, 115,
    99, 111, 114, 101, 32, 79, 78, 32, 116, 40, 115, 99, 111, 114, 101, 32,
    68, 69, 83, 67, 41, 117, 4, 7, 23, 15, 15, 1, 129, 89, 116, 97,
    98, 108, 101, 103, 103, 5, 67, 82, 69, 65, 84, 69, 32, 84, 65, 66,
    76, 69, 32, 103, 40, 97, 32, 73, 78, 84, 44, 32, 98, 32, 73, 78,
    84, 32, 71, 69, 78, 69, 82, 65, 84, 69, 68, 32, 65, 76, 87, 65,
    89, 83, 32, 65, 83, 32, 40, 97, 43, 49, 41, 32, 86, 73, 82, 84,
    85, 65, 76, 44, 32, 99, 32, 73, 78, 84, 32, 71, 69, 78, 69, 82,
    65, 84, 69, 68, 32, 65, 76, 87, 65, 89, 83, 32, 65, 83, 32, 40,
    97, 43, 50, 41, 32, 83, 84, 79, 82, 69, 68, 41, 87, 3, 7, 23,
    17, 17, 1, 129, 25, 116, 97, 98, 108, 101, 119, 114, 119, 114, 4, 67,
    82, 69, 65, 84, 69, 32, 84, 65, 66, 76, 69, 32, 119, 114, 40, 97,
    32, 84, 69, 88, 84, 44, 32, 98, 32, 73, 78, 84, 44, 32, 99, 32,
    84, 69, 88, 84, 44, 32, 80, 82, 73, 77, 65, 82, 89, 32, 75, 69,
    89, 40, 98, 44, 97, 41, 41, 32, 87, 73, 84, 72, 79, 85, 84, 32,
    82, 79, 87, 73, 68, 94, 1, 7, 23, 15, 15, 1, 129, 43, 116, 97,
    98, 108, 101, 116, 116, 2, 67, 82, 69, 65, 84, 69, 32, 84, 65, 66,
    76, 69, 32, 116, 40, 105, 100, 32, 73, 78, 84, 69, 71, 69, 82, 32,
    80, 82, 73, 77, 65, 82, 89, 32, 75, 69, 89, 44, 32, 110, 97, 109,
    101, 32, 84, 69, 88, 84, 32, 85, 78, 73, 81, 85, 69, 44, 32, 115,
    99, 111, 114, 101, 32, 82, 69, 65, 76, 44, 32, 100, 97, 116, 97, 32,
    66, 76, 79, 66, 41, 33, 2, 6, 23, 53, 15, 1, 0, 105, 110, 100,
    101, 120, 115, 113, 108, 105, 116, 101, 95, 97, 117, 116, 111, 105, 110, 100,
    101, 120, 95, 116, 95, 49, 116, 3, 0, 0, 0, 8, 0, 0, 0, 0,
};

test "deserialize reads a Node produced image" {
    const database = try open_database();
    defer database.destroy();
    try database.deserialize(&node_fixture);
    try std.testing.expectEqual(@as(i32, 7), database.user_version());
    try std.testing.expectEqual(@as(i32, 12345), database.application_id());
    try expect_rows(database, "SELECT id, name, score, data FROM t ORDER BY id", &.{
        "1|one|1.5|blob:00ff",
        "2|two|NULL|NULL",
        "10|ten|-0.25|blob:",
    });
    try expect_rows(database, "SELECT a, b, c FROM wr", &.{ "x|1|p", "y|2|q" });
    try expect_rows(database, "SELECT a, b, c FROM g ORDER BY a", &.{ "10|11|12", "20|21|22" });
    try expect_rows(database, "SELECT id, name FROM v ORDER BY id", &.{ "2|two", "10|ten" });
    try expect_scalar(database, "PRAGMA page_size", "512");
    try database.exec("INSERT INTO t (name) VALUES ('next')");
    try expect_scalar(database, "SELECT id FROM t WHERE name = 'next'", "11");
    const image = try database.serialize(allocator);
    defer allocator.free(image);
    const reloaded = try open_database();
    defer reloaded.destroy();
    try reloaded.deserialize(image);
    try expect_scalar(reloaded, "SELECT count(*) FROM t", "4");
}

//
// Checks the built-in scalar functions over text, blob, numeric and null inputs, the
// printf conversions and flags, and the date and time functions with their modifiers.
// Each row of the table is one query and the text of its one result cell.
//
test "scalar printf and date functions cover their inputs" {
    const database = try open_database();
    defer database.destroy();
    const cases = [_][2][]const u8{
        .{ "SELECT abs(-3)", "3" },
        .{ "SELECT abs(-3.5)", "3.5" },
        .{ "SELECT abs(NULL)", "NULL" },
        .{ "SELECT coalesce(NULL,NULL,3)", "3" },
        .{ "SELECT ifnull(NULL,'a')", "a" },
        .{ "SELECT nullif(1,1)", "NULL" },
        .{ "SELECT nullif(1,2)", "1" },
        .{ "SELECT iif(1,'y','n')", "y" },
        .{ "SELECT iif(0,'y')", "NULL" },
        .{ "SELECT iif(NULL,'y','n')", "n" },
        .{ "SELECT length('héllo')", "5" },
        .{ "SELECT length(x'00ff01')", "3" },
        .{ "SELECT length(12345)", "5" },
        .{ "SELECT octet_length('héllo')", "6" },
        .{ "SELECT lower('AbCÉ')", "abcÉ" },
        .{ "SELECT upper('aBc')", "ABC" },
        .{ "SELECT trim('  x  ')", "x" },
        .{ "SELECT trim('xxhixx','x')", "hi" },
        .{ "SELECT ltrim('aabaa','a')", "baa" },
        .{ "SELECT rtrim('aabaa','a')", "aab" },
        .{ "SELECT trim(NULL)", "NULL" },
        .{ "SELECT substr('hello',2,3)", "ell" },
        .{ "SELECT substr('hello',-2)", "lo" },
        .{ "SELECT substr('hello',2,-1)", "h" },
        .{ "SELECT substr('hello',0,3)", "he" },
        .{ "SELECT substr('héllo',2,2)", "él" },
        .{ "SELECT substring('hello',4)", "lo" },
        .{ "SELECT substr(x'01020304',2,2)", "blob:0203" },
        .{ "SELECT replace('aaa','a','bb')", "bbbbbb" },
        .{ "SELECT replace('abc','','x')", "abc" },
        .{ "SELECT instr('hello','ll')", "3" },
        .{ "SELECT instr('hello','z')", "0" },
        .{ "SELECT instr(x'0102',x'02')", "2" },
        .{ "SELECT round(2.5)", "3.0" },
        .{ "SELECT round(-2.5)", "-3.0" },
        .{ "SELECT round(2.567,2)", "2.57" },
        .{ "SELECT round('x')", "0.0" },
        .{ "SELECT typeof(1)", "integer" },
        .{ "SELECT typeof(1.5)", "real" },
        .{ "SELECT typeof('x')", "text" },
        .{ "SELECT typeof(x'01')", "blob" },
        .{ "SELECT typeof(NULL)", "null" },
        .{ "SELECT hex('AB')", "4142" },
        .{ "SELECT hex(255)", "323535" },
        .{ "SELECT hex(1.5)", "312E35" },
        .{ "SELECT unhex('4142')", "blob:4142" },
        .{ "SELECT unhex('41 42',' ')", "blob:4142" },
        .{ "SELECT unhex('zz')", "NULL" },
        .{ "SELECT unhex('414')", "NULL" },
        .{ "SELECT quote('it''s')", "'it''s'" },
        .{ "SELECT quote(1.5)", "1.5" },
        .{ "SELECT quote(NULL)", "NULL" },
        .{ "SELECT quote(1)", "1" },
        .{ "SELECT length(randomblob(10))", "10" },
        .{ "SELECT hex(zeroblob(3))", "000000" },
        .{ "SELECT zeroblob(0)=''", "0" },
        .{ "SELECT sign(-2.5)", "-1" },
        .{ "SELECT sign(0)", "0" },
        .{ "SELECT sign('x')", "NULL" },
        .{ "SELECT char(72,105)", "Hi" },
        .{ "SELECT char()=''", "1" },
        .{ "SELECT char(233)", "é" },
        .{ "SELECT unicode('éx')", "233" },
        .{ "SELECT unicode('')", "NULL" },
        .{ "SELECT likely(5)", "5" },
        .{ "SELECT unlikely(6)", "6" },
        .{ "SELECT likelihood(7,0.5)", "7" },
        .{ "SELECT glob('a*','abc')", "1" },
        .{ "SELECT glob('a*','Abc')", "0" },
        .{ "SELECT like('a%','ABC')", "1" },
        .{ "SELECT like('a\\%','a%','\\')", "1" },
        .{ "SELECT sqlite_version() LIKE '3.%'", "1" },
        .{ "SELECT length(sqlite_source_id())>0", "1" },
        .{ "SELECT changes()", "0" },
        .{ "SELECT total_changes()", "0" },
        .{ "SELECT last_insert_rowid()", "0" },
        .{ "SELECT max(1,5,3)", "5" },
        .{ "SELECT min(1,5,3)", "1" },
        .{ "SELECT max(1,NULL,3)", "NULL" },
        .{ "SELECT min('b','a')", "a" },
        .{ "SELECT max(1.5,2)", "2" },
        .{ "SELECT printf('%d-%s-%f',42,'hi',1.5)", "42-hi-1.500000" },
        .{ "SELECT printf('%05d|%-5d|%+d|% d',42,42,42,42)", "00042|42   |+42| 42" },
        .{ "SELECT printf('%x %X %o',255,255,8)", "ff FF 10" },
        .{
            "SELECT printf('%e %E %g %G',12345.678,12345.678,0.0000123,1234567.0)",
            "1.234568e+04 1.234568E+04 1.23e-05 1.23457E+06",
        },
        .{ "SELECT printf('%.2f %.0f %5.1f',3.14159,2.5,3.14)", "3.14 3   3.1" },
        .{ "SELECT printf('%q','it''s')", "it''s" },
        .{ "SELECT printf('%Q','it''s')", "'it''s'" },
        .{ "SELECT printf('%w','a\"b')", "a\"\"b" },
        .{ "SELECT printf('%%')", "%" },
        .{ "SELECT printf('%s','x')", "x" },
        .{ "SELECT printf('%s',NULL)", "" },
        .{ "SELECT printf('%d','42x')", "42" },
        .{ "SELECT printf('%i',-7)", "-7" },
        .{ "SELECT printf('%u',-1)", "18446744073709551615" },
        .{ "SELECT printf('%.*f',2,3.14159)", "3.14" },
        .{ "SELECT printf('%*d',5,42)", "   42" },
        .{ "SELECT printf('%s-%s','a')", "a-" },
        .{ "SELECT printf('%10.3s|','hello')", "       hel|" },
        .{ "SELECT printf('%-10.3s|','hello')", "hel       |" },
        .{ "SELECT format('%d',9)", "9" },
        .{ "SELECT printf('%#x %#o',255,8)", "0xff 010" },
        .{ "SELECT date('2024-02-29')", "2024-02-29" },
        .{ "SELECT date('2024-02-29','+1 day')", "2024-03-01" },
        .{ "SELECT date('2024-01-31','+1 month')", "2024-03-02" },
        .{ "SELECT date('2024-03-31','-1 month')", "2024-03-02" },
        .{ "SELECT date('2024-01-15','+2 years','-3 days')", "2026-01-12" },
        .{ "SELECT date('2024-01-15','start of month')", "2024-01-01" },
        .{ "SELECT date('2024-01-15','start of year')", "2024-01-01" },
        .{ "SELECT date('2024-01-17','weekday 0')", "2024-01-21" },
        .{ "SELECT time('12:34:56')", "12:34:56" },
        .{ "SELECT time('12:34:56','+90 minutes')", "14:04:56" },
        .{ "SELECT time('23:30:00','+1 hour')", "00:30:00" },
        .{ "SELECT datetime('2024-01-15 12:00:00','+1.5 hours')", "2024-01-15 13:30:00" },
        .{ "SELECT datetime(0,'unixepoch')", "1970-01-01 00:00:00" },
        .{ "SELECT datetime(1700000000,'unixepoch')", "2023-11-14 22:13:20" },
        .{ "SELECT unixepoch('2024-01-15 00:00:00')", "1705276800" },
        .{ "SELECT unixepoch('2024-01-15','+1 day')", "1705363200" },
        .{ "SELECT julianday('2024-01-15')-julianday('2024-01-01')", "14.0" },
        .{ "SELECT date(julianday('2024-06-15'))", "2024-06-15" },
        .{ "SELECT strftime('%Y-%m-%d %H:%M:%S','2024-06-15 13:14:15')", "2024-06-15 13:14:15" },
        .{ "SELECT strftime('%s','1970-01-02')", "86400" },
        .{ "SELECT strftime('%f','2024-01-15 00:00:00.500')", "00.500" },
        .{ "SELECT strftime('%%Y','2024-01-15')", "%Y" },
        .{ "SELECT date('now') IS NOT NULL", "1" },
        .{ "SELECT date('bogus')", "NULL" },
        .{ "SELECT date('2024-13-01')", "NULL" },
        .{ "SELECT time('25:00:00')", "NULL" },
        .{ "SELECT datetime('2024-01-15T10:00:00')", "2024-01-15 10:00:00" },
        .{
            "SELECT timediff('2024-01-02 03:04:05','2024-01-01 00:00:00')",
            "+0000-00-01 03:04:05.000",
        },
        .{ "SELECT date('2024-01-15','localtime') IS NOT NULL", "1" },
        .{ "SELECT date('2024-01-15','utc')", "2024-01-15" },
        .{ "SELECT unixepoch() > 1700000000", "1" },
        .{ "SELECT julianday('now') > 2460000", "1" },
        .{ "SELECT strftime('%Y','now') >= '2024'", "1" },
    };
    for (cases) |case| {
        try expect_scalar(database, case[0], case[1]);
    }
}

//
// Checks expression evaluation: arithmetic, comparison, logic, case, cast, pattern
// matching, collations, subqueries, compound selects, common table expressions and
// aggregates with distinct and filter clauses. Each row of the table is one query and
// the text of its one result cell.
//
test "expressions and select forms cover their branches" {
    const database = try open_database();
    defer database.destroy();
    const cases = [_][2][]const u8{
        .{ "SELECT 1+2*3", "7" },
        .{ "SELECT (1+2)*3", "9" },
        .{ "SELECT 7/2", "3" },
        .{ "SELECT 7.0/2", "3.5" },
        .{ "SELECT 7%3", "1" },
        .{ "SELECT -7%3", "-1" },
        .{ "SELECT 1<<4", "16" },
        .{ "SELECT 256>>4", "16" },
        .{ "SELECT 5&3", "1" },
        .{ "SELECT 5|3", "7" },
        .{ "SELECT ~5", "-6" },
        .{ "SELECT 1=1.0", "1" },
        .{ "SELECT 1='1'", "0" },
        .{ "SELECT 'a'<'b'", "1" },
        .{ "SELECT NULL=NULL", "NULL" },
        .{ "SELECT NULL IS NULL", "1" },
        .{ "SELECT 1 IS NOT NULL", "1" },
        .{ "SELECT 1 IS 1.0", "1" },
        .{ "SELECT NULL ISNULL", "1" },
        .{ "SELECT 1 NOTNULL", "1" },
        .{ "SELECT NOT 0", "1" },
        .{ "SELECT NOT NULL", "NULL" },
        .{ "SELECT 1 AND NULL", "NULL" },
        .{ "SELECT 0 AND NULL", "0" },
        .{ "SELECT 1 OR NULL", "1" },
        .{ "SELECT 0 OR NULL", "NULL" },
        .{ "SELECT 'a'||'b'||1", "ab1" },
        .{ "SELECT 'a'||NULL", "NULL" },
        .{ "SELECT hex(x'01'||x'02')", "0102" },
        .{ "SELECT + '3'", "3" },
        .{ "SELECT -'3.5'", "-3.5" },
        .{ "SELECT +'x'", "x" },
        .{ "SELECT CASE WHEN 1>2 THEN 'a' WHEN 2>1 THEN 'b' ELSE 'c' END", "b" },
        .{ "SELECT CASE 2 WHEN 1 THEN 'a' WHEN 2 THEN 'b' END", "b" },
        .{ "SELECT CASE 9 WHEN 1 THEN 'a' END", "NULL" },
        .{ "SELECT CAST('123' AS INTEGER)", "123" },
        .{ "SELECT CAST('1.9' AS INTEGER)", "1" },
        .{ "SELECT CAST(1.9 AS TEXT)", "1.9" },
        .{ "SELECT CAST('x' AS INTEGER)", "0" },
        .{ "SELECT CAST(x'3132' AS TEXT)", "12" },
        .{ "SELECT CAST('2024' AS REAL)", "2024.0" },
        .{ "SELECT CAST(1 AS BLOB)", "blob:31" },
        .{ "SELECT CAST('1e3' AS NUMERIC)", "1000" },
        .{ "SELECT CAST(NULL AS INTEGER)", "NULL" },
        .{ "SELECT CAST(' 42 ' AS INTEGER)", "42" },
        .{ "SELECT CAST(9223372036854775807 AS TEXT)", "9223372036854775807" },
        .{ "SELECT 0x10", "16" },
        .{ "SELECT 1e3", "1000.0" },
        .{ "SELECT .5", "0.5" },
        .{ "SELECT 5.", "5.0" },
        .{ "SELECT 1_000", "1000" },
        .{ "SELECT TRUE", "1" },
        .{ "SELECT FALSE", "0" },
        .{ "SELECT 'it''s'", "it's" },
        .{ "SELECT x''=''", "0" },
        .{ "SELECT 2 BETWEEN 1 AND 3", "1" },
        .{ "SELECT 2 NOT BETWEEN 1 AND 3", "0" },
        .{ "SELECT NULL BETWEEN 1 AND 3", "NULL" },
        .{ "SELECT 'b' BETWEEN 'a' AND 'c'", "1" },
        .{ "SELECT 2 IN (1,2,3)", "1" },
        .{ "SELECT 5 NOT IN (1,2)", "1" },
        .{ "SELECT NULL IN (1,2)", "NULL" },
        .{ "SELECT 1 IN (NULL)", "NULL" },
        .{ "SELECT 1 IN ()", "0" },
        .{ "SELECT 'abc' LIKE 'a%'", "1" },
        .{ "SELECT 'abc' NOT LIKE 'a%'", "0" },
        .{ "SELECT 'a_c' LIKE 'a\\_c' ESCAPE '\\'", "1" },
        .{ "SELECT 'abc' GLOB 'a?c'", "1" },
        .{ "SELECT 'abc' NOT GLOB 'a?c'", "0" },
        .{ "SELECT 'a1' GLOB 'a[0-9]'", "1" },
        .{ "SELECT 'a1' GLOB 'a[^0-9]'", "0" },
        .{ "SELECT 'A'='a' COLLATE NOCASE", "1" },
        .{ "SELECT 'a ' = 'a' COLLATE RTRIM", "1" },
        .{ "SELECT 'a' < 'B' COLLATE NOCASE", "1" },
        .{ "SELECT 'é' > 'e'", "1" },
        .{ "SELECT EXISTS (SELECT 1)", "1" },
        .{ "SELECT EXISTS (SELECT 1 WHERE 0)", "0" },
        .{ "SELECT (SELECT 42)", "42" },
        .{ "SELECT 1 IN (SELECT 1 UNION SELECT 2)", "1" },
        .{ "SELECT 1/0", "NULL" },
        .{ "SELECT 1%0", "NULL" },
        .{ "SELECT CURRENT_DATE IS NOT NULL", "1" },
        .{ "SELECT length(CURRENT_TIME)", "8" },
        .{ "SELECT length(CURRENT_TIMESTAMP)", "19" },
        .{ "SELECT DISTINCT 1", "1" },
        .{ "SELECT count(*) FROM (VALUES (1),(2),(3))", "3" },
        .{ "SELECT sum(column1) FROM (VALUES (1),(2))", "3" },
        .{ "SELECT group_concat(column1,'-') FROM (VALUES ('a'),('b'))", "a-b" },
        .{ "SELECT * FROM (VALUES (1,'a'),(2,'b')) ORDER BY 1 DESC LIMIT 1", "2|b" },
        .{ "SELECT column2 FROM (VALUES (1,'a'))", "a" },
        .{ "SELECT 1 UNION SELECT 1", "1" },
        .{ "SELECT count(*) FROM (SELECT 1 UNION ALL SELECT 1)", "2" },
        .{ "SELECT 1 INTERSECT SELECT 1", "1" },
        .{ "SELECT count(*) FROM (SELECT 1 EXCEPT SELECT 1)", "0" },
        .{ "WITH x AS (SELECT 5 AS v) SELECT v FROM x", "5" },
        .{
            "WITH RECURSIVE c(n) AS (SELECT 1 UNION ALL SELECT n+1 " ++
                "FROM c WHERE n<5) SELECT sum(n) FROM c",
            "15",
        },
        .{ "WITH x(a,b) AS (VALUES (1,2)) SELECT a+b FROM x", "3" },
        .{ "WITH x AS MATERIALIZED (SELECT 3 AS v) SELECT v FROM x", "3" },
        .{ "WITH x AS NOT MATERIALIZED (SELECT 4 AS v) SELECT v FROM x", "4" },
        .{
            "SELECT sum(x) FILTER (WHERE x>1) FROM (SELECT 1 AS x " ++
                "UNION ALL SELECT 2 UNION ALL SELECT 3)",
            "5",
        },
        .{
            "SELECT count(DISTINCT x) FROM (SELECT 1 AS x UNION ALL SELECT 1 UNION ALL SELECT 2)",
            "2",
        },
        .{ "SELECT avg(x) FROM (SELECT 1 AS x UNION ALL SELECT 2)", "1.5" },
        .{ "SELECT total(x) FROM (SELECT NULL AS x)", "0.0" },
        .{ "SELECT sum(x) FROM (SELECT NULL AS x)", "NULL" },
        .{ "SELECT count(x) FROM (SELECT NULL AS x)", "0" },
        .{ "SELECT min(x),max(x) FROM (SELECT 3 AS x UNION ALL SELECT 1)", "1|3" },
        .{ "SELECT group_concat(x) FROM (SELECT 'a' AS x UNION ALL SELECT 'b')", "a,b" },
        .{ "SELECT string_agg(x,',') FROM (SELECT 'a' AS x UNION ALL SELECT 'b')", "a,b" },
        .{
            "SELECT x FROM (SELECT NULL AS x UNION ALL SELECT 1 UNION ALL " ++
                "SELECT 2) ORDER BY x NULLS LAST LIMIT 1 OFFSET 2",
            "NULL",
        },
        .{
            "SELECT x FROM (SELECT NULL AS x UNION ALL SELECT 1) " ++
                "ORDER BY x DESC NULLS FIRST LIMIT 1",
            "NULL",
        },
        .{ "SELECT count(*) FROM (SELECT 1 LIMIT -1)", "1" },
    };
    for (cases) |case| {
        try expect_scalar(database, case[0], case[1]);
    }
}

//
// Checks joins of every kind, grouping with having, ordering terms and limits over
// two small tables whose rows are known.
//
test "joins grouping and ordering cover their forms" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE dept(id INTEGER PRIMARY KEY, name TEXT);" ++
            "CREATE TABLE emp(id INTEGER PRIMARY KEY, dept_id INT, name TEXT, pay INT);" ++
            "INSERT INTO dept VALUES (1, 'eng'), (2, 'ops'), (3, 'empty');" ++
            "INSERT INTO emp VALUES (1, 1, 'amy', 10), (2, 1, 'bob', 20)," ++
            " (3, 2, 'cat', 30), (4, NULL, 'dan', 40)",
    );
    try expect_rows(
        database,
        "SELECT emp.name, dept.name FROM emp JOIN dept ON dept.id = emp.dept_id" ++
            " ORDER BY emp.id",
        &.{ "amy|eng", "bob|eng", "cat|ops" },
    );
    try expect_rows(
        database,
        "SELECT emp.name, dept.name FROM emp LEFT JOIN dept ON dept.id = emp.dept_id" ++
            " ORDER BY emp.id",
        &.{ "amy|eng", "bob|eng", "cat|ops", "dan|NULL" },
    );
    try expect_rows(
        database,
        "SELECT dept.name, emp.name FROM emp RIGHT JOIN dept ON dept.id = emp.dept_id" ++
            " ORDER BY dept.id, emp.id",
        &.{ "eng|amy", "eng|bob", "ops|cat", "empty|NULL" },
    );
    try expect_rows(
        database,
        "SELECT count(*) FROM emp FULL JOIN dept ON dept.id = emp.dept_id",
        &.{"5"},
    );
    try expect_rows(
        database,
        "SELECT count(*) FROM emp CROSS JOIN dept",
        &.{"12"},
    );
    try expect_rows(
        database,
        "SELECT a.name, b.name FROM emp a JOIN emp b ON a.dept_id = b.dept_id" ++
            " AND a.id < b.id ORDER BY a.id",
        &.{"amy|bob"},
    );
    try database.exec(
        "CREATE TABLE pair(dept_id INT, tag TEXT); INSERT INTO pair VALUES (1, 'x')",
    );
    try expect_rows(
        database,
        "SELECT emp.name, pair.tag FROM emp JOIN pair USING (dept_id) ORDER BY emp.id",
        &.{ "amy|x", "bob|x" },
    );
    try expect_rows(
        database,
        "SELECT count(*) FROM emp NATURAL JOIN pair",
        &.{"2"},
    );
    try expect_rows(
        database,
        "SELECT dept_id, count(*), sum(pay) FROM emp GROUP BY dept_id" ++
            " HAVING count(*) > 1 ORDER BY dept_id",
        &.{"1|2|30"},
    );
    try expect_rows(
        database,
        "SELECT dept_id, count(*) AS n FROM emp GROUP BY dept_id ORDER BY n DESC, dept_id",
        &.{ "1|2", "NULL|1", "2|1" },
    );
    try expect_rows(
        database,
        "SELECT DISTINCT dept_id FROM emp ORDER BY dept_id",
        &.{ "NULL", "1", "2" },
    );
    try expect_rows(
        database,
        "SELECT name FROM emp ORDER BY pay DESC LIMIT 2 OFFSET 1",
        &.{ "cat", "bob" },
    );
    try expect_rows(
        database,
        "SELECT name FROM emp WHERE dept_id IN (SELECT id FROM dept WHERE name = 'eng')" ++
            " ORDER BY id",
        &.{ "amy", "bob" },
    );
    try expect_rows(
        database,
        "SELECT name, (SELECT name FROM dept WHERE dept.id = emp.dept_id) FROM emp" ++
            " ORDER BY id",
        &.{ "amy|eng", "bob|eng", "cat|ops", "dan|NULL" },
    );
    try expect_rows(
        database,
        "SELECT * FROM (SELECT name, pay FROM emp WHERE pay >= 30) ORDER BY pay",
        &.{ "cat|30", "dan|40" },
    );
    try expect_rows(
        database,
        "SELECT name FROM emp WHERE EXISTS (SELECT 1 FROM dept WHERE dept.id = emp.dept_id)" ++
            " ORDER BY id",
        &.{ "amy", "bob", "cat" },
    );
    try expect_rows(
        database,
        "SELECT pay, count(*) FROM emp GROUP BY pay ORDER BY 1 DESC LIMIT 1 + 1",
        &.{ "40|1", "30|1" },
    );
}

//
// Checks insert, update and delete in their conflict, returning, upsert and
// from-clause forms, with the row counts each statement records.
//
test "data statements cover conflict and returning forms" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT UNIQUE, n INT DEFAULT 7);" ++
            "INSERT INTO t(id, name) VALUES (1, 'one')",
    );
    try expect_scalar(database, "SELECT n FROM t WHERE id = 1", "7");
    try database.exec("INSERT OR IGNORE INTO t VALUES (1, 'uno', 1), (2, 'two', 2)");
    try expect_scalar(database, "SELECT count(*) FROM t", "2");
    try database.exec("INSERT OR REPLACE INTO t VALUES (1, 'uno', 11)");
    try expect_rows(database, "SELECT id, name, n FROM t ORDER BY id", &.{
        "1|uno|11",
        "2|two|2",
    });
    try database.exec("REPLACE INTO t(id, name, n) VALUES (2, 'dos', 22)");
    try expect_scalar(database, "SELECT name FROM t WHERE id = 2", "dos");
    try database.exec(
        "INSERT INTO t VALUES (3, 'tres', 3) ON CONFLICT(id) DO NOTHING",
    );
    try database.exec(
        "INSERT INTO t VALUES (3, 'three', 33)" ++
            " ON CONFLICT(id) DO UPDATE SET name = excluded.name, n = excluded.n" ++
            " WHERE excluded.n > t.n",
    );
    try expect_rows(database, "SELECT name, n FROM t WHERE id = 3", &.{"three|33"});
    try database.exec(
        "INSERT INTO t VALUES (3, 'x', 1) ON CONFLICT(id) DO UPDATE SET n = 99" ++
            " WHERE excluded.n > t.n",
    );
    try expect_scalar(database, "SELECT n FROM t WHERE id = 3", "33");
    try expect_rows(
        database,
        "INSERT INTO t(id, name) VALUES (4, 'four') RETURNING id, name, n",
        &.{"4|four|7"},
    );
    try expect_rows(
        database,
        "UPDATE t SET n = n + 1 WHERE id IN (1, 2) RETURNING id, n",
        &.{ "1|12", "2|23" },
    );
    try database.exec("CREATE TABLE bump(id INT, add INT); INSERT INTO bump VALUES (1, 100)");
    try database.exec(
        "UPDATE t SET n = n + bump.add FROM bump WHERE bump.id = t.id",
    );
    try expect_scalar(database, "SELECT n FROM t WHERE id = 1", "112");
    try expect_rows(
        database,
        "DELETE FROM t WHERE id = 4 RETURNING id, name",
        &.{"4|four"},
    );
    try database.exec("INSERT INTO t(id, name) SELECT id + 10, name || 'x' FROM t WHERE id = 1");
    try expect_scalar(database, "SELECT name FROM t WHERE id = 11", "unox");
    try database.exec("CREATE TABLE d(a INT DEFAULT 5, b TEXT DEFAULT 'hi')");
    try database.exec("INSERT INTO d DEFAULT VALUES");
    try expect_rows(database, "SELECT a, b FROM d", &.{"5|hi"});
    try expect_scalar(database, "SELECT changes()", "1");
    try database.exec("UPDATE OR IGNORE t SET name = 'dos' WHERE id = 1");
    try expect_scalar(database, "SELECT name FROM t WHERE id = 1", "uno");
    try database.exec("DELETE FROM t WHERE id = 11");
    try expect_scalar(database, "SELECT total_changes() > 0", "1");
}

//
// Checks schema statements: index forms, views, temporary objects, alter table in
// each form, drop with if exists, and the sqlite_master rows they leave.
//
test "schema statements cover index view and alter forms" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(id INTEGER PRIMARY KEY, a TEXT, b INT, c TEXT);" ++
            "INSERT INTO t VALUES (1, 'x', 10, 'p'), (2, 'y', 20, 'q'), (3, 'x', 30, 'r')",
    );
    try database.exec("CREATE INDEX i_a ON t(a)");
    try database.exec("CREATE UNIQUE INDEX i_b ON t(b) WHERE b > 0");
    try database.exec("CREATE INDEX i_expr ON t(lower(a), b DESC)");
    try database.exec("CREATE INDEX i_collate ON t(a COLLATE NOCASE)");
    try expect_rows(
        database,
        "SELECT name FROM sqlite_master WHERE type = 'index' ORDER BY name",
        &.{ "i_a", "i_b", "i_collate", "i_expr" },
    );
    try database.exec("DROP INDEX i_a");
    try database.exec("DROP INDEX IF EXISTS i_a");
    try database.exec("CREATE VIEW v AS SELECT id, a FROM t WHERE b >= 20");
    try expect_rows(database, "SELECT id, a FROM v ORDER BY id", &.{ "2|y", "3|x" });
    try database.exec("CREATE TEMP TABLE tmp_t(x INT); INSERT INTO tmp_t VALUES (9)");
    try expect_scalar(database, "SELECT x FROM tmp_t", "9");
    try database.exec("CREATE TEMP VIEW tmp_v AS SELECT x + 1 AS y FROM tmp_t");
    try expect_scalar(database, "SELECT y FROM tmp_v", "10");
    try database.exec("ALTER TABLE t ADD COLUMN d INT DEFAULT 42");
    try expect_scalar(database, "SELECT d FROM t WHERE id = 1", "42");
    try database.exec("ALTER TABLE t RENAME COLUMN c TO label");
    try expect_scalar(database, "SELECT label FROM t WHERE id = 2", "q");
    try database.exec("ALTER TABLE t DROP COLUMN d");
    try database.exec("ALTER TABLE t RENAME TO t2");
    try expect_scalar(database, "SELECT count(*) FROM t2", "3");
    try expect_rows(
        database,
        "SELECT name FROM sqlite_master WHERE name IN ('t', 't2') ORDER BY name",
        &.{"t2"},
    );
    try database.exec("DROP VIEW v");
    try database.exec("DROP TABLE IF EXISTS nope");
    try database.exec("CREATE TABLE IF NOT EXISTS t2(a)");
    try database.exec("DROP TABLE t2");
    try expect_scalar(
        database,
        "SELECT count(*) FROM sqlite_master WHERE name = 't2'",
        "0",
    );
}

//
// Checks foreign key actions, check and generated columns, strict and without-rowid
// tables, autoincrement and table-level conflict clauses.
//
test "constraints cover foreign key actions and table options" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec(
        "CREATE TABLE parent(id INTEGER PRIMARY KEY, code TEXT UNIQUE);" ++
            "CREATE TABLE child(id INTEGER PRIMARY KEY," ++
            " parent_id INT REFERENCES parent(id) ON DELETE CASCADE ON UPDATE CASCADE," ++
            " code TEXT REFERENCES parent(code) ON DELETE SET NULL);" ++
            "INSERT INTO parent VALUES (1, 'a'), (2, 'b');" ++
            "INSERT INTO child VALUES (1, 1, 'a'), (2, 2, 'b')",
    );
    try database.exec("UPDATE parent SET id = 10 WHERE id = 1");
    try expect_scalar(database, "SELECT parent_id FROM child WHERE id = 1", "10");
    try database.exec("DELETE FROM parent WHERE id = 10");
    try expect_scalar(database, "SELECT count(*) FROM child", "1");
    try database.exec(
        "CREATE TABLE note(id INTEGER PRIMARY KEY," ++
            " code TEXT REFERENCES parent(code) ON DELETE SET NULL);" ++
            "INSERT INTO note VALUES (1, 'b')",
    );
    try database.exec("DELETE FROM parent WHERE code = 'b'");
    try expect_rows(database, "SELECT code FROM note", &.{"NULL"});
    try expect_scalar(database, "SELECT count(*) FROM child", "0");
    try database.exec(
        "CREATE TABLE gen(a INT, b INT GENERATED ALWAYS AS (a * 2) STORED," ++
            " c INT GENERATED ALWAYS AS (a + 1) VIRTUAL);" ++
            "INSERT INTO gen(a) VALUES (21)",
    );
    try expect_rows(database, "SELECT a, b, c FROM gen", &.{"21|42|22"});
    try database.exec("UPDATE gen SET a = 10");
    try expect_rows(database, "SELECT b, c FROM gen", &.{"20|11"});
    try database.exec(
        "CREATE TABLE wr(a TEXT, b INT, val TEXT, PRIMARY KEY (a, b)) WITHOUT ROWID;" ++
            "INSERT INTO wr VALUES ('x', 2, 'two'), ('x', 1, 'one'), ('a', 9, 'nine')",
    );
    try expect_rows(database, "SELECT a, b FROM wr", &.{ "a|9", "x|1", "x|2" });
    try database.exec(
        "CREATE TABLE st(a INT, b TEXT, c REAL, d BLOB, e ANY) STRICT",
    );
    try database.exec("INSERT INTO st VALUES (1, 'x', 1.5, x'01', 'any')");
    try expect_exec_error(
        database,
        "INSERT INTO st(a) VALUES ('text')",
        3091,
        "cannot store TEXT value in INT column st.a",
    );
    try database.exec(
        "CREATE TABLE auto(id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT);" ++
            "INSERT INTO auto(v) VALUES ('a'), ('b'); DELETE FROM auto WHERE id = 2;" ++
            "INSERT INTO auto(v) VALUES ('c')",
    );
    try expect_scalar(database, "SELECT id FROM auto WHERE v = 'c'", "3");
    try expect_scalar(database, "SELECT seq FROM sqlite_sequence WHERE name = 'auto'", "3");
    try database.exec(
        "CREATE TABLE oc(a INT UNIQUE ON CONFLICT IGNORE, b TEXT);" ++
            "INSERT INTO oc VALUES (1, 'one')",
    );
    try expect_rows(database, "SELECT a, b FROM oc", &.{"1|one"});
    try database.exec(
        "CREATE TABLE ck(a INT CHECK (a > 0), b INT, CHECK (b < a));" ++
            "INSERT INTO ck VALUES (5, 3)",
    );
    try expect_exec_error(
        database,
        "INSERT INTO ck VALUES (5, 9)",
        275,
        "CHECK constraint failed: b < a",
    );
}

//
// Checks error codes and messages for name, constraint, syntax and argument
// failures across prepare and exec.
//
test "errors cover name constraint and syntax failures" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(a INTEGER PRIMARY KEY, b TEXT UNIQUE," ++
            " c INT NOT NULL CHECK (c > 0));" ++
            "INSERT INTO t VALUES (1, 'x', 1);" ++
            "CREATE TABLE u(a INT REFERENCES t(a));" ++
            "PRAGMA foreign_keys = ON",
    );
    const prepare_cases = [_][3][]const u8{
        .{ "SELECT nope FROM t", "1", "no such column: nope" },
        .{ "SELECT t.nope FROM t", "1", "no such column: t.nope" },
        .{ "SELECT a FROM t JOIN u ON 1 = 1", "1", "ambiguous column name: a" },
        .{ "SELECT nosuchfn(1)", "1", "no such function: nosuchfn" },
        .{ "SELECT abs(1, 2)", "1", "wrong number of arguments to function abs()" },
        .{ "SELECT count(1, 2)", "1", "wrong number of arguments to function count()" },
        .{ "WITH x AS (SELECT 1) SELECT * FROM y", "1", "no such table: y" },
        .{
            "SELECT * FROM t ORDER BY 9",
            "1",
            "1st ORDER BY term out of range - should be between 1 and 3",
        },
        .{ "VALUES (1), (1, 2)", "1", "all VALUES must have the same number of terms" },
        .{ "SELECT sum(*) FROM t", "1", "wrong number of arguments to function sum()" },
    };
    for (prepare_cases) |case| {
        const code = try std.fmt.parseInt(i32, case[1], 10);
        try expect_prepare_error(database, case[0], code, case[2]);
    }
    const exec_cases = [_][3][]const u8{
        .{ "INSERT INTO t VALUES (1, 'y', 2)", "1555", "UNIQUE constraint failed: t.a" },
        .{ "INSERT INTO t VALUES (2, 'x', 2)", "2067", "UNIQUE constraint failed: t.b" },
        .{ "INSERT INTO t VALUES (2, 'y', NULL)", "1299", "NOT NULL constraint failed: t.c" },
        .{ "INSERT INTO t VALUES (2, 'y', -1)", "275", "CHECK constraint failed: c > 0" },
        .{ "INSERT INTO t VALUES (2)", "1", "table t has 3 columns but 1 values were supplied" },
        .{ "INSERT INTO t(nope) VALUES (1)", "1", "table t has no column named nope" },
        .{ "INSERT INTO nope VALUES (1)", "1", "no such table: nope" },
        .{ "CREATE TABLE t(a)", "1", "table t already exists" },
        .{ "CREATE TABLE w(a, a)", "1", "duplicate column name: a" },
        .{ "CREATE INDEX i ON t(nope)", "1", "no such column: nope" },
        .{ "DROP TABLE nope", "1", "no such table: nope" },
        .{ "DROP INDEX nope", "1", "no such index: nope" },
        .{ "DROP VIEW t", "1", "use DROP TABLE to delete table t" },
        .{ "INSERT INTO u VALUES (99)", "787", "FOREIGN KEY constraint failed" },
        .{ "CREATE TABLE w3(a) WITHOUT ROWID", "1", "PRIMARY KEY missing on table w3" },
        .{
            "ALTER TABLE t ADD COLUMN d INT NOT NULL",
            "1",
            "Cannot add a NOT NULL column with default value NULL",
        },
        .{ "ALTER TABLE t ADD COLUMN d INT UNIQUE", "1", "Cannot add a UNIQUE column" },
    };
    for (exec_cases) |case| {
        const code = try std.fmt.parseInt(i32, case[1], 10);
        try expect_exec_error(database, case[0], code, case[2]);
    }
}

//
// Checks pragma reads and writes in sequence, so a stored value is read back after
// each write, and the list pragmas name their entries.
//
test "pragmas store and read back their values" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(a INT PRIMARY KEY, b TEXT); CREATE INDEX i ON t(b);" ++
            "CREATE VIEW v AS SELECT a FROM t",
    );
    const cases = [_][2][]const u8{
        .{ "PRAGMA application_id", "0" },
        .{ "PRAGMA auto_vacuum", "0" },
        .{ "PRAGMA automatic_index", "1" },
        .{ "PRAGMA busy_timeout", "0" },
        .{ "PRAGMA cache_size", "-2000" },
        .{ "PRAGMA cell_size_check", "0" },
        .{ "PRAGMA checkpoint_fullfsync", "0" },
        .{ "PRAGMA data_version", "1" },
        .{ "PRAGMA defer_foreign_keys", "0" },
        .{ "PRAGMA encoding", "UTF-8" },
        .{ "PRAGMA foreign_keys", "1" },
        .{ "PRAGMA freelist_count", "0" },
        .{ "PRAGMA fullfsync", "0" },
        .{ "PRAGMA ignore_check_constraints", "0" },
        .{ "PRAGMA journal_size_limit", "-1" },
        .{ "PRAGMA locking_mode", "normal" },
        .{ "PRAGMA max_page_count", "4294967294" },
        .{ "PRAGMA page_size", "4096" },
        .{ "PRAGMA query_only", "0" },
        .{ "PRAGMA read_uncommitted", "0" },
        .{ "PRAGMA recursive_triggers", "0" },
        .{ "PRAGMA reverse_unordered_selects", "0" },
        .{ "PRAGMA secure_delete", "0" },
        .{ "PRAGMA synchronous", "2" },
        .{ "PRAGMA temp_store", "0" },
        .{ "PRAGMA trusted_schema", "1" },
        .{ "PRAGMA user_version", "0" },
        .{ "PRAGMA wal_autocheckpoint", "1000" },
        .{ "PRAGMA cache_size = -500", "" },
        .{ "PRAGMA cache_size", "-500" },
        .{ "PRAGMA busy_timeout = 5000", "" },
        .{ "PRAGMA busy_timeout", "5000" },
        .{ "PRAGMA synchronous = OFF", "" },
        .{ "PRAGMA synchronous = NORMAL", "" },
        .{ "PRAGMA synchronous = EXTRA", "" },
        .{ "PRAGMA temp_store = MEMORY", "" },
        .{ "PRAGMA temp_store = FILE", "" },
        .{ "PRAGMA locking_mode = EXCLUSIVE", "exclusive" },
        .{ "PRAGMA locking_mode", "exclusive" },
        .{ "PRAGMA locking_mode = NORMAL", "normal" },
        .{ "PRAGMA journal_mode = MEMORY", "memory" },
        .{ "PRAGMA journal_mode", "memory" },
        .{ "PRAGMA journal_mode = TRUNCATE", "truncate" },
        .{ "PRAGMA journal_mode = PERSIST", "persist" },
        .{ "PRAGMA journal_mode = OFF", "off" },
        .{ "PRAGMA journal_mode = DELETE", "delete" },
        .{ "PRAGMA max_page_count = 100", "" },
        .{ "PRAGMA max_page_count", "100" },
        .{ "PRAGMA query_only = ON", "" },
        .{ "PRAGMA query_only = OFF", "" },
        .{ "PRAGMA defer_foreign_keys = ON", "" },
        .{ "PRAGMA ignore_check_constraints = ON", "" },
        .{ "PRAGMA user_version = -3", "" },
        .{ "PRAGMA user_version", "-3" },
        .{ "PRAGMA application_id = 12345", "" },
        .{ "PRAGMA application_id", "12345" },
        .{ "PRAGMA foreign_keys = OFF", "" },
        .{ "PRAGMA foreign_keys", "0" },
        .{ "PRAGMA foreign_keys = ON", "" },
        .{ "PRAGMA main.foreign_keys", "1" },
        .{ "PRAGMA integrity_check(1)", "ok" },
        .{ "PRAGMA quick_check(t)", "ok" },
        .{ "SELECT count(*) FROM pragma_collation_list", "3" },
        .{ "SELECT count(*) FROM pragma_pragma_list", "53" },
        .{ "SELECT count(*) FROM pragma_function_list", "88" },
        .{ "SELECT count(*) FROM pragma_module_list", "0" },
        .{ "SELECT type FROM pragma_table_list WHERE name = 'v'", "view" },
        .{ "SELECT count(*) FROM pragma_index_xinfo('i')", "2" },
        .{ "SELECT count(*) FROM pragma_table_info('nope')", "0" },
        .{ "SELECT count(*) FROM pragma_foreign_key_check('t')", "0" },
    };
    for (cases) |case| {
        if (case[1].len == 0) {
            try expect_rows(database, case[0], &.{});
        } else {
            try expect_scalar(database, case[0], case[1]);
        }
    }
    try database.exec("PRAGMA incremental_vacuum");
    try database.exec("PRAGMA shrink_memory");
    try database.exec("PRAGMA optimize");
    try database.exec("PRAGMA case_sensitive_like = ON");
    try database.exec("PRAGMA case_sensitive_like = OFF");
    try database.exec("PRAGMA mmap_size = 0");
}

//
// Checks the statement surface directly: binding each value kind, reset and clear
// bindings, expanded SQL for each kind, column metadata and readonly answers.
//
test "statement binding reset and metadata cover each value kind" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t(a, b, c, d, e)");
    const insert = try database.prepare("INSERT INTO t VALUES (?, ?, ?, ?, ?)");
    defer insert.destroy();
    try std.testing.expectEqual(@as(usize, 5), insert.parameter_count());
    try std.testing.expect(insert.parameter_name(1) == null);
    try std.testing.expect(!insert.is_readonly());
    try insert.bind(1, .null);
    try insert.bind(2, .{ .integer = -42 });
    try insert.bind(3, .{ .real = 2.5 });
    try insert.bind(4, .{ .text = try allocator.dupe(u8, "it's") });
    try insert.bind(5, .{ .blob = try allocator.dupe(u8, "\x01\x02") });
    const expanded = try insert.expanded_sql(allocator);
    defer allocator.free(expanded);
    try std.testing.expectEqualStrings(
        "INSERT INTO t VALUES (NULL, -42, 2.5, 'it''s', X'0102')",
        expanded,
    );
    try std.testing.expect(!try insert.step());
    try std.testing.expectEqual(@as(i64, 1), database.changes());
    insert.reset();
    try insert.bind(1, .{ .integer = 9 });
    try std.testing.expect(!try insert.step());
    try expect_rows(database, "SELECT a, b FROM t ORDER BY rowid", &.{
        "NULL|-42",
        "9|-42",
    });
    insert.clear_bindings();
    insert.reset();
    try std.testing.expect(!try insert.step());
    try expect_rows(database, "SELECT a, b, c, d, e FROM t WHERE rowid = 3", &.{
        "NULL|NULL|NULL|NULL|NULL",
    });
    const query = try database.prepare("SELECT a AS alpha, count(*) FROM t");
    defer query.destroy();
    try std.testing.expect(query.is_readonly());
    try std.testing.expectEqual(@as(usize, 2), query.column_count());
    try std.testing.expectEqualStrings("alpha", query.columns()[0].name);
    try std.testing.expectEqualStrings("a", query.columns()[0].column.?);
    try std.testing.expect(query.columns()[1].column == null);
    try std.testing.expect(try query.step());
    try std.testing.expect(!try query.step());
    query.reset();
    try std.testing.expect(try query.step());
    const pragma = try database.prepare("PRAGMA user_version");
    defer pragma.destroy();
    try std.testing.expect(pragma.is_readonly());
    const update = try database.prepare("UPDATE t SET a = 1");
    defer update.destroy();
    try std.testing.expect(!update.is_readonly());
}

//
// Checks the value helpers directly over each value kind and the text conversion
// helpers over well formed and malformed numbers.
//
test "value helpers cover each kind and malformed numbers" {
    try std.testing.expect(core.contains_ignore_case("Hello World", "o w"));
    try std.testing.expect(!core.contains_ignore_case("Hello", "z"));
    try std.testing.expectEqual(@as(u32, 0), core.value_rank(.null));
    try std.testing.expectEqual(@as(u32, 1), core.value_rank(.{ .integer = 1 }));
    try std.testing.expectEqual(@as(u32, 1), core.value_rank(.{ .real = 1 }));
    try std.testing.expectEqualStrings("null", core.value_type_name(.null));
    try std.testing.expectEqualStrings("integer", core.value_type_name(.{ .integer = 1 }));
    try std.testing.expectEqualStrings("real", core.value_type_name(.{ .real = 1 }));
    const word = core.Value{ .text = @constCast("x") };
    const bytes = core.Value{ .blob = @constCast("x") };
    try std.testing.expectEqualStrings("text", core.value_type_name(word));
    try std.testing.expectEqualStrings("blob", core.value_type_name(bytes));
    try std.testing.expect(core.compare_text("a", "B", "NOCASE") < 0);
    try std.testing.expect(core.compare_text("a ", "a", "RTRIM") == 0);
    try std.testing.expect(core.compare_text("b", "a", "BINARY") > 0);
    try std.testing.expectEqual(@as(i32, 0), core.compare_integer_real(2, 2.0));
    try std.testing.expect(core.compare_integer_real(2, 2.5) < 0);
    try std.testing.expect(core.compare_integer_real(3, 2.5) > 0);
    try std.testing.expect(core.is_space_byte(' '));
    try std.testing.expect(core.is_space_byte('\t'));
    try std.testing.expect(!core.is_space_byte('x'));
    try std.testing.expect(core.is_well_formed_number(" -12.5e3 "));
    try std.testing.expect(!core.is_well_formed_number("12x"));
    try std.testing.expect(!core.is_well_formed_number(""));
    try std.testing.expectEqual(@as(i64, 3), core.real_to_integer(3.9));
    try std.testing.expectEqual(@as(i64, -3), core.real_to_integer(-3.9));
    try std.testing.expectEqual(@as(i64, 42), core.text_to_integer("42x"));
    try std.testing.expectEqual(@as(i64, 0), core.text_to_integer("x"));
    try std.testing.expectEqual(@as(f64, 2.5), core.text_to_real("2.5x"));
    try std.testing.expectEqual(@as(f64, 0), core.text_to_real("x"));
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(.{ .integer = 2 }));
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(.{ .real = 0 }));
    try std.testing.expectEqual(@as(?bool, null), core.value_truth(.null));
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(word));
    const numeric_word = core.Value{ .text = @constCast("2x") };
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(numeric_word));
    const rendered = (try core.value_to_text(allocator, .{ .integer = 42 })).?;
    defer allocator.free(rendered);
    try std.testing.expectEqualStrings("42", rendered);
    try std.testing.expect((try core.value_to_text(allocator, .null)) == null);
    try std.testing.expect(core.real_maybe_integer(2.0) == .integer);
    try std.testing.expect(core.real_maybe_integer(2.5) == .real);
    try std.testing.expectEqual(@as(i64, 1), core.cast_text_to_integer("1e3"));
    try std.testing.expectEqual(@as(?u8, 15), core.hex_digit_value('F'));
    try std.testing.expectEqual(@as(?u8, null), core.hex_digit_value('g'));
    const decoded = try core.hex_decode(allocator, "00ff");
    defer allocator.free(decoded);
    try std.testing.expectEqualSlices(u8, "\x00\xff", decoded);
    try std.testing.expect(core.is_name_byte('_'));
    try std.testing.expect(core.is_name_byte('9'));
    try std.testing.expect(!core.is_name_byte('-'));
    try std.testing.expect(core.is_name_start_byte('a'));
    try std.testing.expect(!core.is_name_start_byte('9'));
    try std.testing.expect(core.is_reserved_word("select"));
    try std.testing.expect(!core.is_reserved_word("banana"));
    try std.testing.expect(core.is_bare_identifier("abc_1"));
    try std.testing.expect(!core.is_bare_identifier("1abc"));
    const quoted = try core.quote_identifier(allocator, "a\"b");
    defer allocator.free(quoted);
    try std.testing.expectEqualStrings("\"a\"\"b\"", quoted);
    try std.testing.expectEqualStrings("CASCADE", core.foreign_action_name(.cascade));
    try std.testing.expectEqualStrings("SET NULL", core.foreign_action_name(.set_null));
    try std.testing.expectEqualStrings("1st", core.ordinal_word(1));
    try std.testing.expectEqualStrings("2nd", core.ordinal_word(2));
    try std.testing.expectEqualStrings("3rd", core.ordinal_word(3));
    try std.testing.expectEqualStrings("4th", core.ordinal_word(4));
    try std.testing.expectEqualStrings("11th", core.ordinal_word(11));
}

//
// Checks affinity conversion and comparison ordering across value kinds, including
// the numeric affinity of text that reads as a number.
//
test "affinity and comparison cover mixed kinds" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(a INT, b TEXT, c BLOB, d REAL, e NUMERIC, f);" ++
            "INSERT INTO t VALUES ('42', 42, '42', '42', '42.0', '42')",
    );
    try expect_rows(
        database,
        "SELECT typeof(a), typeof(b), typeof(c), typeof(d), typeof(e), typeof(f) FROM t",
        &.{"integer|text|text|real|integer|text"},
    );
    try database.exec("INSERT INTO t VALUES (42.0, 42.0, 42, 42, 42.5, 42)");
    try expect_rows(
        database,
        "SELECT typeof(a), typeof(b), typeof(d), typeof(e) FROM t WHERE rowid = 2",
        &.{"integer|text|real|real"},
    );
    try expect_scalar(database, "SELECT 1 < 'a'", "1");
    try expect_scalar(database, "SELECT 'a' < x'61'", "1");
    try expect_scalar(database, "SELECT NULL < 1", "NULL");
    try expect_scalar(database, "SELECT 2 = 2.0", "1");
    try expect_scalar(database, "SELECT '10' < '9'", "1");
    try expect_scalar(database, "SELECT CAST('10' AS INT) < CAST('9' AS INT)", "0");
    const casted = try core.cast_value(
        allocator,
        .{ .real = 1.9 },
        "TEXT",
    );
    defer core.value_deinit(allocator, casted);
    try std.testing.expectEqualStrings("1.9", casted.text);
    const blob_cast = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "ab") },
        "BLOB",
    );
    defer core.value_deinit(allocator, blob_cast);
    try std.testing.expectEqualSlices(u8, "ab", blob_cast.blob);
    const numeric = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "3.0") },
        .numeric,
    );
    defer core.value_deinit(allocator, numeric);
    try std.testing.expectEqual(@as(i64, 3), numeric.integer);
    const kept = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "3x") },
        .numeric,
    );
    defer core.value_deinit(allocator, kept);
    try std.testing.expectEqualStrings("3x", kept.text);
}

//
// Checks deserialize over damaged images: a short image, a wrong header, a bad page
// size, a truncated page and a wal or utf16 header each refuse and leave the
// standing content in place.
//
test "deserialize refuses damaged images" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t(a); INSERT INTO t VALUES (1)");
    const image = try database.serialize(allocator);
    defer allocator.free(image);
    try std.testing.expect(image.len >= 512);
    try std.testing.expectEqualStrings("SQLite format 3\x00", image[0..16]);
    const damaged = [_][]const u8{ "short", "not a database image at all........" };
    for (damaged) |bytes| {
        if (database.deserialize(bytes)) {
            return error.TestExpectedError;
        } else |err| {
            try std.testing.expectEqual(error.SqliteError, err);
        }
        const info = database.take_error().?;
        defer allocator.free(info.message);
        try std.testing.expect(info.code != 0);
    }
    const truncated = image[0 .. image.len - 10];
    if (database.deserialize(truncated)) {
        return error.TestExpectedError;
    } else |_| {
        const info = database.take_error().?;
        defer allocator.free(info.message);
    }
    const wal = try allocator.dupe(u8, image);
    defer allocator.free(wal);
    wal[18] = 2;
    wal[19] = 2;
    if (database.deserialize(wal)) {
        return error.TestExpectedError;
    } else |_| {
        const info = database.take_error().?;
        defer allocator.free(info.message);
        try std.testing.expectEqualStrings(
            "WAL-mode database images are not supported",
            info.message,
        );
    }
    const utf16 = try allocator.dupe(u8, image);
    defer allocator.free(utf16);
    utf16[56] = 0;
    utf16[57] = 0;
    utf16[58] = 0;
    utf16[59] = 2;
    if (database.deserialize(utf16)) {
        return error.TestExpectedError;
    } else |_| {
        const info = database.take_error().?;
        defer allocator.free(info.message);
        try std.testing.expectEqualStrings(
            "UTF-16 database encoding is not supported",
            info.message,
        );
    }
    const bad_page = try allocator.dupe(u8, image);
    defer allocator.free(bad_page);
    bad_page[16] = 0;
    bad_page[17] = 3;
    if (database.deserialize(bad_page)) {
        return error.TestExpectedError;
    } else |_| {
        const info = database.take_error().?;
        defer allocator.free(info.message);
    }
    try expect_scalar(database, "SELECT a FROM t", "1");
    const reloaded = try open_database();
    defer reloaded.destroy();
    try reloaded.deserialize(image);
    try expect_scalar(reloaded, "SELECT a FROM t", "1");
    database.set_user_version(9);
    try std.testing.expectEqual(@as(i32, 9), database.user_version());
    database.set_application_id(-1);
    try std.testing.expectEqual(@as(i32, -1), database.application_id());
}

//
// Checks identifier forms: double-quoted, bracketed and backtick names,
// schema-qualified names, keyword names where SQLite allows them, and
// comments between tokens.
//
test "identifier forms and comments parse" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE \"my table\" (\"select\" INT, [from] TEXT, `where` INT);" ++
            "INSERT INTO \"my table\" VALUES (1, 'x', 2)",
    );
    try expect_rows(
        database,
        "SELECT \"select\", [from], `where` FROM \"my table\"",
        &.{"1|x|2"},
    );
    try expect_rows(
        database,
        "SELECT main.\"my table\".\"select\" FROM main.\"my table\"",
        &.{"1"},
    );
    try database.exec("CREATE TABLE t(a INT, b TEXT); INSERT INTO t VALUES (1, 'one')");
    try expect_rows(
        database,
        "SELECT /* mid */ a -- trailing\n, b FROM t WHERE a = 1",
        &.{"1|one"},
    );
    try expect_rows(database, "SELECT a AS \"A B\" FROM t", &.{"1"});
    try expect_rows(database, "SELECT t.* FROM t", &.{"1|one"});
    try database.exec("CREATE INDEX idx_t_a ON t(a)");
    try expect_rows(
        database,
        "SELECT a FROM t WHERE a = (SELECT max(a) FROM t)",
        &.{"1"},
    );
}

//
// Checks create table as select, vacuum, analyze and reindex over a table
// with an index, and explain query plan over a join and a grouped query.
//
test "create as vacuum analyze reindex and explain forms" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(id INTEGER PRIMARY KEY, grp TEXT, val INT);" ++
            "INSERT INTO t VALUES (1, 'a', 10), (2, 'a', 20), (3, 'b', 30);" ++
            "CREATE INDEX idx_grp ON t(grp)",
    );
    try database.exec("CREATE TABLE summary AS SELECT grp, sum(val) AS total FROM t GROUP BY grp");
    try expect_rows(database, "SELECT grp, total FROM summary ORDER BY grp", &.{
        "a|30",
        "b|30",
    });
    try database.exec("CREATE TEMP TABLE tmp_summary AS SELECT * FROM summary");
    try expect_scalar(database, "SELECT count(*) FROM tmp_summary", "2");
    try database.exec("ANALYZE");
    try database.exec("ANALYZE t");
    try database.exec("REINDEX");
    try database.exec("REINDEX idx_grp");
    try database.exec("REINDEX t");
    try database.exec("VACUUM");
    try expect_scalar(database, "SELECT count(*) FROM t", "3");
    const plan = try database.prepare(
        "EXPLAIN QUERY PLAN SELECT grp, sum(val) FROM t GROUP BY grp",
    );
    defer plan.destroy();
    try std.testing.expectEqual(@as(usize, 4), plan.column_count());
    var plan_rows: usize = 0;
    while (try plan.step()) {
        plan_rows += 1;
        try std.testing.expect(plan.column_value(3) == .text);
    }
    try std.testing.expect(plan_rows >= 1);
    const explain_insert = try database.prepare("EXPLAIN INSERT INTO t VALUES (9, 'c', 1)");
    defer explain_insert.destroy();
    try std.testing.expectEqual(@as(usize, 8), explain_insert.column_count());
    try std.testing.expect(try explain_insert.step());
}

//
// Checks nested savepoints with a repeated name, a deferred foreign key
// checked at commit, and schema changes rolled back with a transaction.
//
test "savepoints deferred keys and rollback of schema" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t(a INT); INSERT INTO t VALUES (1)");
    try database.exec("BEGIN");
    try database.exec("SAVEPOINT s");
    try database.exec("INSERT INTO t VALUES (2)");
    try database.exec("SAVEPOINT s");
    try database.exec("INSERT INTO t VALUES (3)");
    try database.exec("ROLLBACK TO s");
    try expect_scalar(database, "SELECT count(*) FROM t", "2");
    try database.exec("RELEASE s");
    try database.exec("COMMIT");
    try expect_rows(database, "SELECT a FROM t ORDER BY a", &.{ "1", "2" });
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec(
        "CREATE TABLE parent(id INTEGER PRIMARY KEY);" ++
            "CREATE TABLE child(pid INT REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)",
    );
    try database.exec("BEGIN");
    try database.exec("INSERT INTO parent VALUES (99)");
    try database.exec("INSERT INTO child VALUES (99)");
    try database.exec("COMMIT");
    try expect_scalar(database, "SELECT pid FROM child", "99");
    try database.exec("BEGIN");
    try database.exec("CREATE TABLE rolled_back(a INT)");
    try database.exec("INSERT INTO t VALUES (100)");
    try database.exec("ROLLBACK");
    try expect_scalar(
        database,
        "SELECT count(*) FROM sqlite_master WHERE name = 'rolled_back'",
        "0",
    );
    try expect_scalar(database, "SELECT count(*) FROM t WHERE a = 100", "0");
    try database.exec("BEGIN DEFERRED");
    try database.exec("END TRANSACTION");
}

//
// Checks a serialize and deserialize round trip over many rows, a large
// text value, indexes, a view and a without-rowid table, so interior pages
// and overflow pages are read back.
//
test "serialize round trip over many rows and large values" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE big(id INTEGER PRIMARY KEY, body TEXT, n INT);" ++
            "CREATE INDEX idx_big_n ON big(n);" ++
            "CREATE VIEW big_view AS SELECT id, n FROM big WHERE n > 100;" ++
            "CREATE TABLE wr(a TEXT, b INT, PRIMARY KEY (a, b)) WITHOUT ROWID",
    );
    try database.exec("BEGIN");
    const insert = try database.prepare("INSERT INTO big(body, n) VALUES (?, ?)");
    defer insert.destroy();
    const body = try allocator.alloc(u8, 5000);
    defer allocator.free(body);
    @memset(body, 'x');
    for (0..300) |index| {
        insert.reset();
        insert.clear_bindings();
        try insert.bind(1, .{ .text = try allocator.dupe(u8, body) });
        try insert.bind(2, .{ .integer = @intCast(index) });
        try std.testing.expect(!try insert.step());
    }
    try database.exec("COMMIT");
    try database.exec("INSERT INTO wr VALUES ('a', 1), ('b', 2)");
    const image = try database.serialize(allocator);
    defer allocator.free(image);
    try std.testing.expect(image.len > 4096);
    const reloaded = try open_database();
    defer reloaded.destroy();
    try reloaded.deserialize(image);
    try expect_scalar(reloaded, "SELECT count(*) FROM big", "300");
    try expect_scalar(reloaded, "SELECT sum(n) FROM big", "44850");
    try expect_scalar(reloaded, "SELECT length(body) FROM big WHERE id = 150", "5000");
    try expect_scalar(reloaded, "SELECT count(*) FROM big_view", "199");
    try expect_rows(reloaded, "SELECT a, b FROM wr ORDER BY a", &.{ "a|1", "b|2" });
    try expect_scalar(
        reloaded,
        "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND name = 'idx_big_n'",
        "1",
    );
    try reloaded.exec("DELETE FROM big WHERE id > 10");
    const smaller = try reloaded.serialize(allocator);
    defer allocator.free(smaller);
    const again = try open_database();
    defer again.destroy();
    try again.deserialize(smaller);
    try expect_scalar(again, "SELECT count(*) FROM big", "10");
}

//
// Checks the value kind helpers over every kind: the ordering rank, the
// type name, the truth reading and the integer, real and text conversions,
// including text and blob values that hold numbers and values that hold
// no number at all.
//
test "value kind helpers cover every kind and conversion" {
    try std.testing.expectEqual(@as(u32, 0), core.value_rank(.null));
    try std.testing.expectEqual(@as(u32, 1), core.value_rank(.{ .integer = -5 }));
    try std.testing.expectEqual(@as(u32, 1), core.value_rank(.{ .real = 0.5 }));
    const word = core.Value{ .text = @constCast("word") };
    const bytes = core.Value{ .blob = @constCast("word") };
    try std.testing.expectEqual(@as(u32, 2), core.value_rank(word));
    try std.testing.expectEqual(@as(u32, 3), core.value_rank(bytes));
    try std.testing.expectEqualStrings("null", core.value_type_name(.null));
    try std.testing.expectEqualStrings(
        "integer",
        core.value_type_name(.{ .integer = 1 }),
    );
    try std.testing.expectEqualStrings("real", core.value_type_name(.{ .real = 1 }));
    try std.testing.expectEqualStrings("text", core.value_type_name(word));
    try std.testing.expectEqualStrings("blob", core.value_type_name(bytes));
    try std.testing.expectEqual(@as(?bool, null), core.value_truth(.null));
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(.{ .integer = 0 }));
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(.{ .integer = -1 }));
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(.{ .real = 0 }));
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(.{ .real = -0.25 }));
    const zero_text = core.Value{ .text = @constCast("0.0") };
    const one_text = core.Value{ .text = @constCast(" 2x") };
    const word_blob = core.Value{ .blob = @constCast("word") };
    const one_blob = core.Value{ .blob = @constCast("1") };
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(zero_text));
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(one_text));
    try std.testing.expectEqual(@as(?bool, false), core.value_truth(word_blob));
    try std.testing.expectEqual(@as(?bool, true), core.value_truth(one_blob));
    try std.testing.expectEqual(@as(?i64, null), core.value_to_integer(.null));
    try std.testing.expectEqual(
        @as(?i64, -9),
        core.value_to_integer(.{ .integer = -9 }),
    );
    try std.testing.expectEqual(@as(?i64, -9), core.value_to_integer(.{ .real = -9.9 }));
    const int_text = core.Value{ .text = @constCast("42x") };
    const real_text = core.Value{ .text = @constCast("4.9") };
    const int_blob = core.Value{ .blob = @constCast("-3") };
    try std.testing.expectEqual(@as(?i64, 42), core.value_to_integer(int_text));
    try std.testing.expectEqual(@as(?i64, 4), core.value_to_integer(real_text));
    try std.testing.expectEqual(@as(?i64, -3), core.value_to_integer(int_blob));
    try std.testing.expectEqual(@as(?i64, 0), core.value_to_integer(word));
    try std.testing.expectEqual(@as(?f64, null), core.value_to_real(.null));
    try std.testing.expectEqual(@as(?f64, 3), core.value_to_real(.{ .integer = 3 }));
    try std.testing.expectEqual(@as(?f64, 3.5), core.value_to_real(.{ .real = 3.5 }));
    const exp_text = core.Value{ .text = @constCast("1.5e2x") };
    const exp_blob = core.Value{ .blob = @constCast(".5") };
    try std.testing.expectEqual(@as(?f64, 150), core.value_to_real(exp_text));
    try std.testing.expectEqual(@as(?f64, 0.5), core.value_to_real(exp_blob));
    try std.testing.expectEqual(@as(?f64, 0), core.value_to_real(word));
    const null_text = try core.value_to_text(allocator, .null);
    try std.testing.expectEqual(@as(?[]u8, null), null_text);
    const made_int = (try core.value_to_text(allocator, .{ .integer = -12 })).?;
    defer allocator.free(made_int);
    try std.testing.expectEqualStrings("-12", made_int);
    const made_real = (try core.value_to_text(allocator, .{ .real = 2.5 })).?;
    defer allocator.free(made_real);
    try std.testing.expectEqualStrings("2.5", made_real);
    const made_word = (try core.value_to_text(allocator, word)).?;
    defer allocator.free(made_word);
    try std.testing.expectEqualStrings("word", made_word);
    try std.testing.expect(made_word.ptr != word.text.ptr);
    const made_bytes = (try core.value_to_text(allocator, bytes)).?;
    defer allocator.free(made_bytes);
    try std.testing.expectEqualStrings("word", made_bytes);
    try std.testing.expect(made_bytes.ptr != bytes.blob.ptr);
}

//
// Checks text comparison under each collation, integer against real
// comparison at the edges of the integer range, and value comparison
// across kinds in both directions.
//
test "comparison helpers cover collations kinds and range edges" {
    try std.testing.expectEqual(@as(i32, 0), core.compare_text("abc", "abc", "BINARY"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_text("abc", "abd", "BINARY"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_text("abd", "abc", "BINARY"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_text("ab", "abc", "BINARY"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_text("abc", "ab", "BINARY"));
    try std.testing.expectEqual(@as(i32, 0), core.compare_text("", "", "BINARY"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_text("", "a", "BINARY"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_text("a", "", "BINARY"));
    try std.testing.expectEqual(@as(i32, 0), core.compare_text("AbC", "aBc", "NOCASE"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_text("a", "B", "nocase"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_text("B", "a", "NOCASE"));
    try std.testing.expectEqual(@as(i32, 0), core.compare_text("a  ", "a", "RTRIM"));
    try std.testing.expectEqual(@as(i32, 0), core.compare_text("a", "a ", "rtrim"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_text("a ", "b", "RTRIM"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_text("a  b", "a", "RTRIM"));
    try std.testing.expectEqual(@as(i32, 0), core.compare_integer_real(5, 5.0));
    try std.testing.expectEqual(@as(i32, -1), core.compare_integer_real(5, 5.5));
    try std.testing.expectEqual(@as(i32, 1), core.compare_integer_real(5, 4.5));
    try std.testing.expectEqual(@as(i32, -1), core.compare_integer_real(5, 6.0));
    try std.testing.expectEqual(@as(i32, 1), core.compare_integer_real(5, 4.0));
    try std.testing.expectEqual(@as(i32, 1), core.compare_integer_real(-5, -5.5));
    try std.testing.expectEqual(@as(i32, -1), core.compare_integer_real(-5, -4.5));
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_integer_real(std.math.maxInt(i64), 9223372036854775808.0),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_integer_real(std.math.minInt(i64), -9223372036854777856.0),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_integer_real(0, std.math.inf(f64)),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_integer_real(0, -std.math.inf(f64)),
    );
    try std.testing.expectEqual(@as(i32, 0), core.compare_values(.null, .null, "BINARY"));
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(.null, .{ .integer = -100 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(.{ .integer = -100 }, .null, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 0),
        core.compare_values(.{ .integer = 3 }, .{ .integer = 3 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(.{ .integer = 3 }, .{ .integer = 4 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(.{ .integer = 4 }, .{ .integer = 3 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 0),
        core.compare_values(.{ .real = 3 }, .{ .integer = 3 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(.{ .real = 3.5 }, .{ .integer = 3 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(.{ .real = 2.5 }, .{ .integer = 3 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 0),
        core.compare_values(.{ .real = 3.5 }, .{ .real = 3.5 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(.{ .real = 3.5 }, .{ .real = 4.5 }, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(.{ .real = 4.5 }, .{ .real = 3.5 }, "BINARY"),
    );
    const word = core.Value{ .text = @constCast("word") };
    const upper = core.Value{ .text = @constCast("WORD") };
    const bytes = core.Value{ .blob = @constCast("word") };
    const other_bytes = core.Value{ .blob = @constCast("xord") };
    try std.testing.expectEqual(@as(i32, 0), core.compare_values(word, upper, "NOCASE"));
    try std.testing.expectEqual(@as(i32, -1), core.compare_values(word, bytes, "BINARY"));
    try std.testing.expectEqual(@as(i32, 1), core.compare_values(bytes, word, "BINARY"));
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(bytes, other_bytes, "NOCASE"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(other_bytes, bytes, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, -1),
        core.compare_values(.{ .integer = 999 }, word, "BINARY"),
    );
    try std.testing.expectEqual(
        @as(i32, 1),
        core.compare_values(bytes, .{ .real = 999 }, "BINARY"),
    );
}

//
// Checks number prefix parsing over signs, fractions, exponents, leading
// space, trailing text and text with no digits, and the well formed check
// and text conversions built on it.
//
test "number prefix parsing covers signs fractions and exponents" {
    const plain = core.parse_number_prefix("42").?;
    try std.testing.expectEqual(@as(?i64, 42), plain.integer);
    try std.testing.expectEqual(@as(f64, 42), plain.real);
    try std.testing.expectEqual(@as(usize, 2), plain.consumed);
    const signed = core.parse_number_prefix("  +42x").?;
    try std.testing.expectEqual(@as(?i64, 42), signed.integer);
    try std.testing.expectEqual(@as(usize, 5), signed.consumed);
    const negative = core.parse_number_prefix("\t-7").?;
    try std.testing.expectEqual(@as(?i64, -7), negative.integer);
    try std.testing.expectEqual(@as(usize, 3), negative.consumed);
    const fraction = core.parse_number_prefix("1.25").?;
    try std.testing.expectEqual(@as(?i64, null), fraction.integer);
    try std.testing.expectEqual(@as(f64, 1.25), fraction.real);
    try std.testing.expectEqual(@as(usize, 4), fraction.consumed);
    const leading_dot = core.parse_number_prefix(".5x").?;
    try std.testing.expectEqual(@as(f64, 0.5), leading_dot.real);
    try std.testing.expectEqual(@as(usize, 2), leading_dot.consumed);
    const trailing_dot = core.parse_number_prefix("5.").?;
    try std.testing.expectEqual(@as(f64, 5), trailing_dot.real);
    try std.testing.expectEqual(@as(?i64, null), trailing_dot.integer);
    const exponent = core.parse_number_prefix("1e3").?;
    try std.testing.expectEqual(@as(f64, 1000), exponent.real);
    try std.testing.expectEqual(@as(?i64, null), exponent.integer);
    const signed_exponent = core.parse_number_prefix("1.5E-2").?;
    try std.testing.expectEqual(@as(f64, 0.015), signed_exponent.real);
    const bare_exponent = core.parse_number_prefix("1e").?;
    try std.testing.expectEqual(@as(?i64, 1), bare_exponent.integer);
    try std.testing.expectEqual(@as(usize, 1), bare_exponent.consumed);
    const bare_signed_exponent = core.parse_number_prefix("1e+x").?;
    try std.testing.expectEqual(@as(?i64, 1), bare_signed_exponent.integer);
    try std.testing.expectEqual(@as(usize, 1), bare_signed_exponent.consumed);
    const huge = core.parse_number_prefix("99999999999999999999").?;
    try std.testing.expectEqual(@as(?i64, null), huge.integer);
    try std.testing.expect(huge.real > 9e19);
    try std.testing.expect(core.parse_number_prefix("") == null);
    try std.testing.expect(core.parse_number_prefix("   ") == null);
    try std.testing.expect(core.parse_number_prefix("x1") == null);
    try std.testing.expect(core.parse_number_prefix("+") == null);
    try std.testing.expect(core.parse_number_prefix("-x") == null);
    try std.testing.expect(core.parse_number_prefix(".") == null);
    try std.testing.expect(core.parse_number_prefix(".x") == null);
    try std.testing.expect(core.is_well_formed_number("42"));
    try std.testing.expect(core.is_well_formed_number(" 42 "));
    try std.testing.expect(core.is_well_formed_number("-1.5e2"));
    try std.testing.expect(core.is_well_formed_number(".5"));
    try std.testing.expect(!core.is_well_formed_number("42x"));
    try std.testing.expect(!core.is_well_formed_number("4 2"));
    try std.testing.expect(!core.is_well_formed_number(""));
    try std.testing.expect(!core.is_well_formed_number("word"));
    try std.testing.expect(core.is_space_byte(' '));
    try std.testing.expect(core.is_space_byte('\t'));
    try std.testing.expect(core.is_space_byte('\n'));
    try std.testing.expect(core.is_space_byte('\r'));
    try std.testing.expect(core.is_space_byte(0x0b));
    try std.testing.expect(core.is_space_byte(0x0c));
    try std.testing.expect(!core.is_space_byte('a'));
    try std.testing.expect(!core.is_space_byte(0));
    try std.testing.expectEqual(@as(i64, 42), core.text_to_integer("42x"));
    try std.testing.expectEqual(@as(i64, 4), core.text_to_integer("4.9"));
    try std.testing.expectEqual(@as(i64, -4), core.text_to_integer("-4.9"));
    try std.testing.expectEqual(@as(i64, 0), core.text_to_integer("word"));
    try std.testing.expectEqual(@as(i64, 0), core.text_to_integer(""));
    try std.testing.expectEqual(@as(f64, 2.5), core.text_to_real("2.5x"));
    try std.testing.expectEqual(@as(f64, 0), core.text_to_real("word"));
    try std.testing.expectEqual(@as(f64, 0), core.text_to_real(""));
    try std.testing.expectEqual(@as(i64, 0), core.real_to_integer(0));
    try std.testing.expectEqual(@as(i64, 9), core.real_to_integer(9.99));
    try std.testing.expectEqual(@as(i64, -9), core.real_to_integer(-9.99));
    try std.testing.expectEqual(
        std.math.maxInt(i64),
        core.real_to_integer(9223372036854775808.0),
    );
    try std.testing.expectEqual(
        std.math.maxInt(i64),
        core.real_to_integer(std.math.inf(f64)),
    );
    try std.testing.expectEqual(
        std.math.minInt(i64),
        core.real_to_integer(-9223372036854777856.0),
    );
    try std.testing.expectEqual(
        std.math.minInt(i64),
        core.real_to_integer(-std.math.inf(f64)),
    );
    try std.testing.expect(core.real_to_integer_zero_is_zero());
}

//
// Checks affinity reading from type names, affinity applied to each value
// kind, and casting each kind to each affinity, including values that keep
// their kind and numbers at the integer range edges.
//
test "affinity and cast helpers cover each kind and type name" {
    const type_cases = [_]struct { name: ?[]const u8, affinity: core.Affinity }{
        .{ .name = "INT", .affinity = .integer },
        .{ .name = "integer", .affinity = .integer },
        .{ .name = "UNSIGNED BIG INT", .affinity = .integer },
        .{ .name = "INT2", .affinity = .integer },
        .{ .name = "CHARACTER(20)", .affinity = .text },
        .{ .name = "VARYING CHARACTER(9)", .affinity = .text },
        .{ .name = "NATIVE CHARACTER", .affinity = .text },
        .{ .name = "CLOB", .affinity = .text },
        .{ .name = "TEXT", .affinity = .text },
        .{ .name = "", .affinity = .blob },
        .{ .name = null, .affinity = .blob },
        .{ .name = "BLOB", .affinity = .blob },
        .{ .name = "REAL", .affinity = .real },
        .{ .name = "FLOAT", .affinity = .real },
        .{ .name = "DOUBLE PRECISION", .affinity = .real },
        .{ .name = "NUMERIC", .affinity = .numeric },
        .{ .name = "DECIMAL(10,5)", .affinity = .numeric },
        .{ .name = "BOOLEAN", .affinity = .numeric },
        .{ .name = "DATETIME", .affinity = .numeric },
    };
    for (type_cases) |case| {
        try std.testing.expectEqual(case.affinity, core.affinity_of_type(case.name));
    }
    try std.testing.expect(core.contains_ignore_case("VARCHAR", "char"));
    try std.testing.expect(core.contains_ignore_case("abc", "ABC"));
    try std.testing.expect(core.contains_ignore_case("abc", "b"));
    try std.testing.expect(!core.contains_ignore_case("abc", "d"));
    try std.testing.expect(!core.contains_ignore_case("ab", "abc"));
    try std.testing.expect(!core.contains_ignore_case("", "a"));
    const blob_kept = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42") },
        .blob,
    );
    defer core.value_deinit(allocator, blob_kept);
    try std.testing.expectEqualStrings("42", blob_kept.text);
    const text_from_int = try core.apply_affinity(allocator, .{ .integer = 42 }, .text);
    defer core.value_deinit(allocator, text_from_int);
    try std.testing.expectEqualStrings("42", text_from_int.text);
    const text_from_real = try core.apply_affinity(allocator, .{ .real = 2.5 }, .text);
    defer core.value_deinit(allocator, text_from_real);
    try std.testing.expectEqualStrings("2.5", text_from_real.text);
    const text_kept = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "word") },
        .text,
    );
    defer core.value_deinit(allocator, text_kept);
    try std.testing.expectEqualStrings("word", text_kept.text);
    const null_kept = try core.apply_affinity(allocator, .null, .text);
    try std.testing.expect(null_kept == .null);
    const real_from_int = try core.apply_affinity(allocator, .{ .integer = 7 }, .real);
    try std.testing.expectEqual(@as(f64, 7), real_from_int.real);
    const real_from_text = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "7.5") },
        .real,
    );
    try std.testing.expectEqual(@as(f64, 7.5), real_from_text.real);
    const real_word_kept = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "word") },
        .real,
    );
    defer core.value_deinit(allocator, real_word_kept);
    try std.testing.expectEqualStrings("word", real_word_kept.text);
    const real_kept = try core.apply_affinity(allocator, .{ .real = 7.5 }, .real);
    try std.testing.expectEqual(@as(f64, 7.5), real_kept.real);
    const numeric_int = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42") },
        .numeric,
    );
    try std.testing.expectEqual(@as(i64, 42), numeric_int.integer);
    const numeric_real = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42.5") },
        .numeric,
    );
    try std.testing.expectEqual(@as(f64, 42.5), numeric_real.real);
    const numeric_whole = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42.0") },
        .integer,
    );
    try std.testing.expectEqual(@as(i64, 42), numeric_whole.integer);
    const numeric_word = try core.apply_affinity(
        allocator,
        .{ .text = try allocator.dupe(u8, "42x") },
        .numeric,
    );
    defer core.value_deinit(allocator, numeric_word);
    try std.testing.expectEqualStrings("42x", numeric_word.text);
    const numeric_from_real = try core.apply_affinity(
        allocator,
        .{ .real = 42 },
        .numeric,
    );
    try std.testing.expectEqual(@as(i64, 42), numeric_from_real.integer);
    const numeric_fraction = try core.apply_affinity(
        allocator,
        .{ .real = 42.5 },
        .integer,
    );
    try std.testing.expectEqual(@as(f64, 42.5), numeric_fraction.real);
    const numeric_blob = try core.apply_affinity(
        allocator,
        .{ .blob = try allocator.dupe(u8, "42") },
        .numeric,
    );
    defer core.value_deinit(allocator, numeric_blob);
    try std.testing.expectEqualStrings("42", numeric_blob.blob);
    try std.testing.expectEqual(@as(i64, 5), core.real_maybe_integer(5).integer);
    try std.testing.expectEqual(@as(i64, -5), core.real_maybe_integer(-5).integer);
    try std.testing.expectEqual(@as(f64, 5.5), core.real_maybe_integer(5.5).real);
    try std.testing.expectEqual(
        @as(f64, 9223372036854775808.0),
        core.real_maybe_integer(9223372036854775808.0).real,
    );
    try std.testing.expectEqual(
        std.math.minInt(i64),
        core.real_maybe_integer(-9223372036854775808.0).integer,
    );
    try std.testing.expectEqual(@as(i64, 123), core.cast_text_to_integer("123abc"));
    try std.testing.expectEqual(@as(i64, -123), core.cast_text_to_integer(" -123.9"));
    try std.testing.expectEqual(@as(i64, 123), core.cast_text_to_integer("+123"));
    try std.testing.expectEqual(@as(i64, 0), core.cast_text_to_integer("word"));
    try std.testing.expectEqual(@as(i64, 0), core.cast_text_to_integer(""));
    try std.testing.expectEqual(
        std.math.maxInt(i64),
        core.cast_text_to_integer("99999999999999999999"),
    );
    try std.testing.expectEqual(
        std.math.minInt(i64),
        core.cast_text_to_integer("-99999999999999999999"),
    );
    try std.testing.expectEqual(
        std.math.maxInt(i64),
        core.cast_text_to_integer("9223372036854775808"),
    );
    try std.testing.expectEqual(
        std.math.minInt(i64),
        core.cast_text_to_integer("-9223372036854775808"),
    );
    const cast_null = try core.cast_value(allocator, .null, "INTEGER");
    try std.testing.expect(cast_null == .null);
    const cast_blob_text = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "word") },
        "BLOB",
    );
    defer core.value_deinit(allocator, cast_blob_text);
    try std.testing.expectEqualStrings("word", cast_blob_text.blob);
    const cast_blob_int = try core.cast_value(allocator, .{ .integer = 42 }, "BLOB");
    defer core.value_deinit(allocator, cast_blob_int);
    try std.testing.expectEqualStrings("42", cast_blob_int.blob);
    const cast_blob_real = try core.cast_value(allocator, .{ .real = 2.5 }, "BLOB");
    defer core.value_deinit(allocator, cast_blob_real);
    try std.testing.expectEqualStrings("2.5", cast_blob_real.blob);
    const cast_blob_kept = try core.cast_value(
        allocator,
        .{ .blob = try allocator.dupe(u8, "word") },
        "BLOB",
    );
    defer core.value_deinit(allocator, cast_blob_kept);
    try std.testing.expectEqualStrings("word", cast_blob_kept.blob);
    const cast_text_blob = try core.cast_value(
        allocator,
        .{ .blob = try allocator.dupe(u8, "word") },
        "TEXT",
    );
    defer core.value_deinit(allocator, cast_text_blob);
    try std.testing.expectEqualStrings("word", cast_text_blob.text);
    const cast_text_int = try core.cast_value(allocator, .{ .integer = -42 }, "TEXT");
    defer core.value_deinit(allocator, cast_text_int);
    try std.testing.expectEqualStrings("-42", cast_text_int.text);
    const cast_text_real = try core.cast_value(allocator, .{ .real = 2.5 }, "TEXT");
    defer core.value_deinit(allocator, cast_text_real);
    try std.testing.expectEqualStrings("2.5", cast_text_real.text);
    const cast_int_text = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "42.9") },
        "INTEGER",
    );
    try std.testing.expectEqual(@as(i64, 42), cast_int_text.integer);
    const cast_int_blob = try core.cast_value(
        allocator,
        .{ .blob = try allocator.dupe(u8, "-42x") },
        "INTEGER",
    );
    try std.testing.expectEqual(@as(i64, -42), cast_int_blob.integer);
    const cast_int_real = try core.cast_value(allocator, .{ .real = 42.9 }, "INTEGER");
    try std.testing.expectEqual(@as(i64, 42), cast_int_real.integer);
    const cast_real_text = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "42.5x") },
        "REAL",
    );
    try std.testing.expectEqual(@as(f64, 42.5), cast_real_text.real);
    const cast_real_int = try core.cast_value(allocator, .{ .integer = 42 }, "REAL");
    try std.testing.expectEqual(@as(f64, 42), cast_real_int.real);
    const cast_numeric_text = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "42x") },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(i64, 42), cast_numeric_text.integer);
    const cast_numeric_word = try core.cast_value(
        allocator,
        .{ .text = try allocator.dupe(u8, "word") },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(i64, 0), cast_numeric_word.integer);
    const cast_numeric_blob = try core.cast_value(
        allocator,
        .{ .blob = try allocator.dupe(u8, "4.5") },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(f64, 4.5), cast_numeric_blob.real);
    const cast_numeric_blob_word = try core.cast_value(
        allocator,
        .{ .blob = try allocator.dupe(u8, "word") },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(i64, 0), cast_numeric_blob_word.integer);
    const cast_numeric_real = try core.cast_value(
        allocator,
        .{ .real = 42 },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(i64, 42), cast_numeric_real.integer);
    const cast_numeric_int = try core.cast_value(
        allocator,
        .{ .integer = 42 },
        "NUMERIC",
    );
    try std.testing.expectEqual(@as(i64, 42), cast_numeric_int.integer);
}

//
// Checks error statements across the schema and data forms: wrong argument
// counts, unknown names, transaction state errors, view and index errors
// and unsupported statement forms, each with its code and message.
//
test "error statements cover schema data and transaction forms" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(a INTEGER PRIMARY KEY, b TEXT); CREATE VIEW v AS SELECT a FROM t",
    );
    const cases = [_][2][]const u8{
        .{ "SELECT length()", "wrong number of arguments to function length()" },
        .{ "SELECT length('a', 'b')", "wrong number of arguments to function length()" },
        .{ "SELECT coalesce(1)", "wrong number of arguments to function coalesce()" },
        .{ "SELECT ifnull(1)", "wrong number of arguments to function ifnull()" },
        .{ "SELECT nullif(1)", "wrong number of arguments to function nullif()" },
        .{ "SELECT iif(1)", "wrong number of arguments to function iif()" },
        .{ "SELECT substr('abc')", "wrong number of arguments to function substr()" },
        .{ "SELECT replace('a', 'b')", "wrong number of arguments to function replace()" },
        .{ "SELECT instr('a')", "wrong number of arguments to function instr()" },
        .{ "SELECT round()", "wrong number of arguments to function round()" },
        .{ "SELECT round(1, 2, 3)", "wrong number of arguments to function round()" },
        .{ "SELECT random(1)", "wrong number of arguments to function random()" },
        .{ "SELECT changes(1)", "wrong number of arguments to function changes()" },
        .{ "SELECT sum()", "wrong number of arguments to function sum()" },
        .{ "SELECT avg(1, 2)", "wrong number of arguments to function avg()" },
        .{ "SELECT group_concat()", "wrong number of arguments to function group_concat()" },
        .{ "SELECT string_agg('a')", "wrong number of arguments to function string_agg()" },
        .{ "SELECT * FROM missing", "no such table: missing" },
        .{ "SELECT missing FROM t", "no such column: missing" },
        .{ "SELECT t.missing FROM t", "no such column: t.missing" },
        .{ "INSERT INTO missing VALUES (1)", "no such table: missing" },
        .{ "UPDATE missing SET a = 1", "no such table: missing" },
        .{ "DELETE FROM missing", "no such table: missing" },
        .{ "DROP TABLE missing", "no such table: missing" },
        .{ "DROP INDEX missing", "no such index: missing" },
        .{ "DROP VIEW missing", "no such view: missing" },
        .{ "CREATE TABLE t(a)", "table t already exists" },
        .{ "CREATE VIEW v AS SELECT 1", "table v already exists" },
        .{ "CREATE TABLE w(a, a)", "duplicate column name: a" },
        .{ "CREATE INDEX i ON missing(a)", "no such table: missing" },
        .{ "CREATE INDEX i ON t(missing)", "no such column: missing" },
        .{ "CREATE INDEX i ON v(a)", "cannot index view v" },
        .{ "INSERT INTO v VALUES (1)", "cannot modify v because it is a view" },
        .{ "UPDATE v SET a = 1", "cannot modify v because it is a view" },
        .{ "DELETE FROM v", "cannot modify v because it is a view" },
        .{ "ALTER TABLE v ADD COLUMN c INT", "cannot alter view v" },
        .{ "COMMIT", "cannot commit - no transaction is active" },
        .{ "ROLLBACK", "cannot rollback - no transaction is active" },
        .{ "RELEASE missing", "no such savepoint: missing" },
        .{ "ROLLBACK TO missing", "no such savepoint: missing" },
        .{
            "CREATE TRIGGER trg AFTER INSERT ON t BEGIN SELECT 1; END",
            "triggers are not supported",
        },
        .{ "ATTACH 'x.db' AS x", "attached databases are not supported" },
        .{ "CREATE TABLE sqlite_x(a)", "object name reserved for internal use: sqlite_x" },
        .{ "ALTER TABLE t ADD COLUMN c INT PRIMARY KEY", "Cannot add a PRIMARY KEY column" },
        .{ "ALTER TABLE missing ADD COLUMN c INT", "no such table: missing" },
        .{ "REINDEX missing", "unable to identify the object to be reindexed" },
    };
    for (cases) |case| {
        try expect_exec_error(database, case[0], 1, case[1]);
    }
    try database.exec("BEGIN");
    try expect_exec_error(
        database,
        "BEGIN",
        1,
        "cannot start a transaction within a transaction",
    );
    try expect_exec_error(database, "VACUUM", 1, "cannot VACUUM from within a transaction");
    try database.exec("ROLLBACK");
    try expect_scalar(database, "SELECT count(*) FROM t", "0");
}

//
// Checks select and data edge forms over small tables: compound column
// counts, aggregate misuse, pattern escape errors, join column errors,
// generated column writes, null handling in unique columns and ordering
// with limits and offsets.
//
test "select and data edge forms cover their error branches" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "CREATE TABLE t(a INT, b TEXT, c INT GENERATED ALWAYS AS (a + 1) VIRTUAL);" ++
            "INSERT INTO t(a, b) VALUES (1, 'one'), (2, 'two'), (NULL, 'none')," ++
            " (2, 'also two')",
    );
    const error_cases = [_][2][]const u8{
        .{
            "SELECT a FROM t UNION SELECT a, b FROM t",
            "all SELECTs to the left and right of UNION do not have the same " ++
                "number of result columns",
        },
        .{
            "SELECT a FROM t INTERSECT SELECT a, b FROM t",
            "all SELECTs to the left and right of INTERSECT do not have the same " ++
                "number of result columns",
        },
        .{
            "SELECT a FROM t EXCEPT SELECT a, b FROM t",
            "all SELECTs to the left and right of EXCEPT do not have the same " ++
                "number of result columns",
        },
        .{
            "SELECT count(DISTINCT a, b) FROM t",
            "DISTINCT aggregates must have exactly one argument",
        },
        .{
            "SELECT abs(a) FILTER (WHERE a > 0) FROM t",
            "FILTER clause on non-aggregate abs()",
        },
        .{ "SELECT b FROM t WHERE sum(a) > 0", "misuse of aggregate: sum()" },
        .{
            "SELECT b FROM t WHERE b LIKE 'o%' ESCAPE 'xy'",
            "ESCAPE expression must be a single character",
        },
        .{
            "SELECT * FROM t JOIN t AS other USING (missing)",
            "cannot join using column missing - column not present in both tables",
        },
        .{
            "INSERT INTO t(a, c) VALUES (5, 6)",
            "cannot INSERT into generated column \"c\"",
        },
        .{ "UPDATE t SET c = 6", "cannot UPDATE generated column \"c\"" },
    };
    for (error_cases) |case| {
        try expect_exec_error(database, case[0], 1, case[1]);
    }
    try expect_scalar(database, "SELECT count(*) FROM t", "4");
    try expect_scalar(database, "SELECT count(a) FROM t", "3");
    try expect_scalar(database, "SELECT count(DISTINCT a) FROM t", "2");
    try expect_scalar(database, "SELECT sum(DISTINCT a) FROM t", "3");
    try expect_scalar(database, "SELECT count(*) FILTER (WHERE a = 2) FROM t", "2");
    try expect_scalar(database, "SELECT sum(a) FILTER (WHERE a > 1) FROM t", "4");
    try expect_rows(
        database,
        "SELECT a FROM t ORDER BY a ASC NULLS FIRST",
        &.{ "NULL", "1", "2", "2" },
    );
    try expect_rows(
        database,
        "SELECT a FROM t ORDER BY a DESC NULLS LAST",
        &.{ "2", "2", "1", "NULL" },
    );
    try expect_rows(
        database,
        "SELECT b FROM t ORDER BY a, b LIMIT 2 OFFSET 1",
        &.{ "one", "also two" },
    );
    try expect_rows(database, "SELECT b FROM t ORDER BY b LIMIT -1 OFFSET 3", &.{"two"});
    try expect_rows(database, "SELECT b FROM t ORDER BY b LIMIT 0", &.{});
    try expect_rows(
        database,
        "SELECT DISTINCT a FROM t ORDER BY a",
        &.{ "NULL", "1", "2" },
    );
    try expect_rows(
        database,
        "SELECT a, count(*) FROM t GROUP BY a ORDER BY a",
        &.{ "NULL|1", "1|1", "2|2" },
    );
    try expect_rows(
        database,
        "SELECT a FROM t GROUP BY a HAVING count(*) > 1",
        &.{"2"},
    );
    try database.exec("CREATE TABLE u(x TEXT UNIQUE)");
    try database.exec("INSERT INTO u VALUES (NULL), (NULL), ('a')");
    try expect_scalar(database, "SELECT count(*) FROM u", "3");
    try expect_exec_error(
        database,
        "INSERT INTO u VALUES ('a')",
        2067,
        "UNIQUE constraint failed: u.x",
    );
    try database.exec("CREATE TABLE p(a INT, b INT, UNIQUE(a, b))");
    try database.exec("INSERT INTO p VALUES (1, NULL), (1, NULL), (1, 2)");
    try expect_scalar(database, "SELECT count(*) FROM p", "3");
    try database.exec("CREATE INDEX partial_i ON t(a) WHERE a > 1");
    try database.exec("CREATE INDEX expr_i ON t(lower(b))");
    try expect_scalar(
        database,
        "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND tbl_name = 't'",
        "2",
    );
    try expect_rows(
        database,
        "SELECT b FROM t WHERE lower(b) = 'one'",
        &.{"one"},
    );
    try database.exec("DROP INDEX partial_i");
    try database.exec("DROP INDEX expr_i");
    try expect_scalar(
        database,
        "SELECT count(*) FROM sqlite_master WHERE type = 'index' AND tbl_name = 't'",
        "0",
    );
}

//
// Runs a statement that node's SQLite refuses, at prepare or at its first step, and fails
// the test when it runs through.
//
pub fn expect_prepare_or_exec_error(database: *core.Database, sql: []const u8) !void {
    const statement = database.prepare(sql) catch {
        if (database.take_error()) |info| allocator.free(info.message);
        return;
    };
    defer statement.destroy();
    _ = statement.step() catch {
        if (database.take_error()) |info| allocator.free(info.message);
        return;
    };
    return error.TestExpectedError;
}

test "sqlite schema text, alters, indexes, pragmas, foreign keys and upserts follow node's SQLite" {
    //
    // Each expectation is what node's SQLite gives for the same statements: the schema text
    // of generated columns, defaults and checks through drops and renames, partial and
    // expression indexes, the index and table pragmas, cascading foreign keys and upserts.
    //
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE g(a INTEGER, b TEXT, c AS (a * 2 + length(b)) STORED, d AS (CASE WHEN a > 1 THEN upper(b) ELSE lower(b) END), e INTEGER DEFAULT (abs(-3) + 1), f TEXT CHECK (f IS NULL OR f IN ('x', 'y')))");
    try database.exec("INSERT INTO g(a, b) VALUES (1, 'Ab'), (2, 'Cd')");
    try expect_rows(database, "SELECT a, b, c, d, e, f FROM g ORDER BY a", &.{
        "1|Ab|4|ab|4|NULL",
        "2|Cd|6|CD|4|NULL",
    });
    try database.exec("ALTER TABLE g DROP COLUMN f");
    try expect_rows(database, "SELECT sql FROM sqlite_schema WHERE name = 'g'", &.{"CREATE TABLE g(a INTEGER, b TEXT, c AS (a * 2 + length(b)) STORED, d AS (CASE WHEN a > 1 THEN upper(b) ELSE lower(b) END), e INTEGER DEFAULT (abs(-3) + 1))"});
    try database.exec("ALTER TABLE g ADD COLUMN h TEXT DEFAULT 'none'");
    try expect_rows(database, "SELECT a, h FROM g ORDER BY a", &.{
        "1|none",
        "2|none",
    });
    try database.exec("ALTER TABLE g RENAME COLUMN b TO bee");
    try expect_rows(database, "SELECT sql FROM sqlite_schema WHERE name = 'g'", &.{"CREATE TABLE g(a INTEGER, bee TEXT, c AS (a * 2 + length(bee)) STORED, d AS (CASE WHEN a > 1 THEN upper(bee) ELSE lower(bee) END), e INTEGER DEFAULT (abs(-3) + 1), h TEXT DEFAULT 'none')"});
    try database.exec("ALTER TABLE g RENAME TO g2");
    try expect_rows(database, "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name", &.{"g2"});
    try database.exec("CREATE TABLE p(x INTEGER PRIMARY KEY, y TEXT UNIQUE, z REAL CHECK (z >= 0) DEFAULT 1.5, w BLOB, v NUMERIC NOT NULL DEFAULT 0 COLLATE NOCASE)");
    try database.exec("CREATE INDEX p_yz ON p(y DESC, z) WHERE x > 1 AND y NOT LIKE 'q%'");
    try database.exec("CREATE UNIQUE INDEX p_expr ON p(lower(y), x + 1)");
    try database.exec("INSERT INTO p(x, y, z, w) VALUES (1, 'one', 2, x'0102'), (2, 'two', 3, NULL), (3, 'three', 4.5, x'ff')");
    try expect_rows(database, "SELECT name, sql FROM sqlite_schema WHERE tbl_name = 'p' ORDER BY name", &.{
        "p|CREATE TABLE p(x INTEGER PRIMARY KEY, y TEXT UNIQUE, z REAL CHECK (z >= 0) DEFAULT 1.5, w BLOB, v NUMERIC NOT NULL DEFAULT 0 COLLATE NOCASE)",
        "p_expr|CREATE UNIQUE INDEX p_expr ON p(lower(y), x + 1)",
        "p_yz|CREATE INDEX p_yz ON p(y DESC, z) WHERE x > 1 AND y NOT LIKE 'q%'",
        "sqlite_autoindex_p_1|NULL",
    });
    try expect_rows(database, "PRAGMA index_info(p_yz)", &.{
        "0|1|y",
        "1|2|z",
    });
    try expect_rows(database, "PRAGMA index_xinfo(p_yz)", &.{
        "0|1|y|1|BINARY|1",
        "1|2|z|0|BINARY|1",
        "2|-1|NULL|0|BINARY|0",
    });
    try expect_rows(database, "PRAGMA index_list(p)", &.{
        "0|p_expr|1|c|0",
        "1|p_yz|0|c|1",
        "2|sqlite_autoindex_p_1|1|u|0",
    });
    try expect_rows(database, "PRAGMA table_xinfo(g2)", &.{
        "0|a|INTEGER|0|NULL|0|0",
        "1|bee|TEXT|0|NULL|0|0",
        "2|c||0|NULL|0|3",
        "3|d||0|NULL|0|2",
        "4|e|INTEGER|0|abs(-3) + 1|0|0",
        "5|h|TEXT|0|'none'|0|0",
    });
    try expect_rows(database, "PRAGMA integrity_check", &.{"ok"});
    try expect_rows(database, "PRAGMA quick_check", &.{"ok"});
    try database.exec("CREATE TABLE parent(id INTEGER PRIMARY KEY, name TEXT)");
    try database.exec("CREATE TABLE child(id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parent(id) ON DELETE CASCADE ON UPDATE CASCADE, note TEXT)");
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec("INSERT INTO parent VALUES (1, 'a'), (2, 'b')");
    try database.exec("INSERT INTO child VALUES (10, 1, 'x'), (11, 2, 'y'), (12, 2, 'z')");
    try database.exec("UPDATE parent SET id = 5 WHERE id = 2");
    try expect_rows(database, "SELECT id, parent_id, note FROM child ORDER BY id", &.{
        "10|1|x",
        "11|5|y",
        "12|5|z",
    });
    try database.exec("DELETE FROM parent WHERE id = 1");
    try expect_rows(database, "SELECT count(*) FROM child", &.{"2"});
    try expect_rows(database, "PRAGMA foreign_key_list(child)", &.{"0|0|parent|parent_id|id|CASCADE|CASCADE|NONE"});
    try expect_rows(database, "PRAGMA foreign_key_check", &.{});
    try database.exec("CREATE TABLE u(k TEXT PRIMARY KEY, n INTEGER, m TEXT)");
    try database.exec("INSERT INTO u VALUES ('a', 1, 'first'), ('b', 2, 'second')");
    try database.exec("INSERT INTO u VALUES ('a', 10, 'again'), ('c', 3, 'third') ON CONFLICT(k) DO UPDATE SET n = n + excluded.n, m = m || '+' || excluded.m WHERE excluded.n > 5");
    try database.exec("INSERT INTO u VALUES ('b', 1, 'skip') ON CONFLICT DO NOTHING");
    try database.exec("INSERT OR REPLACE INTO u VALUES ('c', 30, 'replaced')");
    try expect_rows(database, "SELECT k, n, m FROM u ORDER BY k", &.{
        "a|11|first+again",
        "b|2|second",
        "c|30|replaced",
    });
    try expect_rows(database, "UPDATE u SET n = n * 2 WHERE k IN (SELECT k FROM u WHERE n > 2) RETURNING k, n", &.{
        "a|22",
        "c|60",
    });
    try expect_rows(database, "DELETE FROM u WHERE n > 40 RETURNING k", &.{"c"});
    try expect_rows(database, "SELECT k, n, m FROM u ORDER BY k", &.{
        "a|22|first+again",
        "b|2|second",
    });
}

test "sqlite aggregates, views, savepoints, common table expressions, dates and printf follow node's SQLite" {
    //
    // Each expectation is what node's SQLite gives for the same statements: grouped
    // aggregates in expressions and HAVING, a view over a common table expression, nested
    // savepoints rolled back and released, recursive and materialized CTEs, and the date,
    // strftime and printf formats.
    //
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE s(id INTEGER PRIMARY KEY, grp TEXT, amount INTEGER, label TEXT)");
    try database.exec("INSERT INTO s VALUES (1, 'a', 5, 'x'), (2, 'a', 7, NULL), (3, 'b', 2, 'y'), (4, 'b', 9, 'z'), (5, 'c', 4, NULL)");
    try expect_rows(database, "SELECT grp, sum(amount) * 2 + count(*), CASE WHEN max(amount) > 6 THEN 'big' ELSE 'small' END, coalesce(min(label), '-'), count(label), group_concat(id, ';') FROM s GROUP BY grp HAVING avg(amount) > 3 ORDER BY sum(amount) DESC", &.{
        "a|26|big|x|1|1;2",
        "b|24|big|y|2|3;4",
        "c|9|small|-|0|5",
    });
    try expect_rows(database, "SELECT grp, total(amount) > 10, max(amount) - min(amount), sum(amount) FILTER (WHERE amount > 4) FROM s GROUP BY 1 ORDER BY 1", &.{
        "a|1|2|12",
        "b|1|7|9",
        "c|0|0|NULL",
    });
    try expect_rows(database, "SELECT count(DISTINCT grp), sum(DISTINCT amount % 3), max(length(label)) FROM s", &.{"3|3|1"});
    try expect_rows(database, "SELECT grp, (SELECT count(*) FROM s AS t WHERE t.grp = s.grp AND t.amount > s.amount) FROM s ORDER BY id", &.{
        "a|1",
        "a|0",
        "b|1",
        "b|0",
        "c|0",
    });
    try database.exec("CREATE VIEW v AS WITH big(id, amount) AS (SELECT id, amount FROM s WHERE amount > 3) SELECT s.grp AS g, big.amount AS amt, CASE s.grp WHEN 'a' THEN 1 WHEN 'b' THEN 2 ELSE 3 END AS rank, s.label IS NOT NULL AS has_label FROM s JOIN big ON big.id = s.id WHERE s.grp IN (SELECT grp FROM s WHERE amount BETWEEN 4 AND 9) AND EXISTS (SELECT 1 FROM s AS t WHERE t.grp = s.grp) ORDER BY big.amount DESC LIMIT 4 OFFSET 0");
    try expect_rows(database, "SELECT g, amt, rank, has_label FROM v", &.{
        "b|9|2|1",
        "a|7|1|0",
        "a|5|1|1",
        "c|4|3|0",
    });
    try expect_rows(database, "SELECT sql FROM sqlite_schema WHERE name = 'v'", &.{"CREATE VIEW v AS WITH big(id, amount) AS (SELECT id, amount FROM s WHERE amount > 3) SELECT s.grp AS g, big.amount AS amt, CASE s.grp WHEN 'a' THEN 1 WHEN 'b' THEN 2 ELSE 3 END AS rank, s.label IS NOT NULL AS has_label FROM s JOIN big ON big.id = s.id WHERE s.grp IN (SELECT grp FROM s WHERE amount BETWEEN 4 AND 9) AND EXISTS (SELECT 1 FROM s AS t WHERE t.grp = s.grp) ORDER BY big.amount DESC LIMIT 4 OFFSET 0"});
    try database.exec("BEGIN");
    try database.exec("CREATE TABLE tx(a INTEGER)");
    try database.exec("CREATE INDEX tx_a ON tx(a)");
    try database.exec("INSERT INTO tx VALUES (1), (2)");
    try database.exec("SAVEPOINT one");
    try database.exec("INSERT INTO tx VALUES (3)");
    try database.exec("CREATE VIEW tv AS SELECT a * 10 AS b FROM tx WHERE a > 1");
    try database.exec("SAVEPOINT two");
    try database.exec("DELETE FROM tx");
    try database.exec("ROLLBACK TO two");
    try database.exec("RELEASE two");
    try expect_rows(database, "SELECT b FROM tv ORDER BY b", &.{
        "20",
        "30",
    });
    try database.exec("ROLLBACK TO one");
    try expect_rows(database, "SELECT count(*) FROM sqlite_schema WHERE name = 'tv'", &.{"0"});
    try database.exec("COMMIT");
    try expect_rows(database, "SELECT a FROM tx ORDER BY a", &.{
        "1",
        "2",
    });
    try database.exec("BEGIN");
    try database.exec("DROP TABLE tx");
    try database.exec("ROLLBACK");
    try expect_rows(database, "SELECT count(*) FROM tx", &.{"2"});
    try expect_rows(database, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 6), sq AS MATERIALIZED (SELECT i, i * i AS q FROM n), od(i) AS NOT MATERIALIZED (SELECT i FROM n WHERE i % 2 = 1) SELECT sq.i, q FROM sq JOIN od ON od.i = sq.i ORDER BY sq.i DESC", &.{
        "5|25",
        "3|9",
        "1|1",
    });
    try expect_rows(database, "SELECT a.grp, b.grp FROM (SELECT DISTINCT grp FROM s) AS a LEFT JOIN (SELECT grp FROM s WHERE amount > 8) AS b ON a.grp = b.grp ORDER BY a.grp", &.{
        "a|NULL",
        "b|b",
        "c|NULL",
    });
    try expect_rows(database, "SELECT id FROM s WHERE label LIKE 'x' ESCAPE '!' OR label GLOB '[yz]' ORDER BY id", &.{
        "1",
        "3",
        "4",
    });
    try expect_rows(database, "SELECT id FROM s WHERE id NOT IN (1, 2) AND amount NOT BETWEEN 3 AND 4 ORDER BY id", &.{
        "3",
        "4",
    });
    try expect_rows(database, "SELECT CAST(amount AS TEXT) || '!', CAST('12abc' AS INTEGER), typeof(CAST(3 AS REAL)), label COLLATE NOCASE = 'X' FROM s WHERE id = 1", &.{"5!|12|real|1"});
    try expect_rows(database, "SELECT strftime('%d', '2024-03-07 15:04:05'), strftime('%e', '2024-03-07 15:04:05'), strftime('%H', '2024-03-07 15:04:05'), strftime('%I', '2024-03-07 15:04:05'), strftime('%j', '2024-03-07 15:04:05'), strftime('%k', '2024-03-07 15:04:05'), strftime('%l', '2024-03-07 15:04:05'), strftime('%m', '2024-03-07 15:04:05'), strftime('%M', '2024-03-07 15:04:05'), strftime('%p', '2024-03-07 15:04:05'), strftime('%P', '2024-03-07 15:04:05'), strftime('%S', '2024-03-07 15:04:05'), strftime('%s', '2024-03-07 15:04:05'), strftime('%u', '2024-03-07 15:04:05'), strftime('%w', '2024-03-07 15:04:05'), strftime('%W', '2024-03-07 15:04:05'), strftime('%U', '2024-03-07 15:04:05'), strftime('%y', '2024-03-07 15:04:05'), strftime('%Y', '2024-03-07 15:04:05'), strftime('%%', '2024-03-07 15:04:05'), strftime('%C', '2024-03-07 15:04:05'), strftime('%D', '2024-03-07 15:04:05'), strftime('%h', '2024-03-07 15:04:05'), strftime('%n', '2024-03-07 15:04:05'), strftime('%r', '2024-03-07 15:04:05'), strftime('%t', '2024-03-07 15:04:05'), strftime('%x', '2024-03-07 15:04:05'), strftime('%X', '2024-03-07 15:04:05'), strftime('%Z', '2024-03-07 15:04:05'), strftime('%z', '2024-03-07 15:04:05'), strftime('%a', '2024-03-07 15:04:05'), strftime('%A', '2024-03-07 15:04:05'), strftime('%b', '2024-03-07 15:04:05'), strftime('%B', '2024-03-07 15:04:05'), strftime('%c', '2024-03-07 15:04:05')", &.{"07| 7|15|03|067|15| 3|03|04|PM|pm|05|1709823845|4|4|10|09|NULL|2024|%|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL|NULL"});
    try expect_rows(database, "SELECT strftime('%F %T %R %G %g %V %J', '2021-01-03 06:07:08')", &.{"2021-01-03 06:07:08 06:07 2020 20 53 2459217.754953704"});
    try expect_rows(database, "SELECT strftime('%f %H:%M', '2024-03-07 23:59:59.987', '+1 seconds')", &.{"00.987 00:00"});
    try expect_rows(database, "SELECT date('2024-03-07', 'start of day', '+1 month', '-1 day', 'weekday 3'), datetime('2024-03-07 10:00', '+3 hours', '-15 minutes', '+30 seconds'), date('2024-03-07', '-2 years', 'start of year'), unixepoch('2024-03-07', 'auto'), date(19785, 'unixepoch')", &.{"2024-04-10|2024-03-07 12:45:30|2022-01-01|1709769600|1970-01-01"});
    try expect_rows(database, "SELECT datetime('2024-03-07T10:00:00Z'), datetime('2024-03-07 10:00:00+02:00'), datetime('2024-03-07 10:00:00-01:30'), time('10:00', '+1:30'), date('2024-03-07', '+1.5 days')", &.{"2024-03-07 10:00:00|2024-03-07 08:00:00|2024-03-07 11:30:00|NULL|2024-03-08"});
    try expect_rows(database, "SELECT printf('%5.2e|%E|%g|%G|%c|%q|%Q|%w|%i|%u|%%', 12345.678, 0.000123, 1e20, 0.5, 'hello', 'it''s', NULL, 'a\"b', 42, 7)", &.{"1.23e+04|1.230000E-04|1e+20|0.5|h|it''s|NULL|a\"\"b|42|7|%"});
    try expect_rows(database, "SELECT printf('%+d|% d|%05d|%-5d|%,d|%x|%X|%o|%.3s|%!.3g', 42, 42, 42, 42, 1234567, 255, 255, 8, 'abcdef', 2.5)", &.{"+42| 42|00042|42   |1,234,567|ff|FF|10|abc|2.5"});
    try expect_rows(database, "SELECT printf('%z|%#x|%-8.3f|%08.3f|%.0f|%10s', 'zz', 16, 3.14159, -3.14159, 2.5, 'right')", &.{"zz|0x10|3.142   |-003.142|3|     right"});
    try expect_rows(database, "SELECT strftime('%I', '2023-12-31 00:30:00'), strftime('%l', '2023-12-31 00:30:00'), strftime('%p', '2023-12-31 00:30:00'), strftime('%P', '2023-12-31 00:30:00'), strftime('%j', '2023-12-31 00:30:00'), strftime('%u', '2023-12-31 00:30:00'), strftime('%w', '2023-12-31 00:30:00'), strftime('%W', '2023-12-31 00:30:00'), strftime('%U', '2023-12-31 00:30:00'), strftime('%V', '2023-12-31 00:30:00'), strftime('%G', '2023-12-31 00:30:00'), strftime('%g', '2023-12-31 00:30:00')", &.{"12|12|AM|am|365|7|0|52|53|52|2023|23"});
}


// Runs built-in functions, compound selects, conflict clauses and pragmas, each case
// checked against node:sqlite.
test "sqlite functions, compound selects, conflicts and pragmas follow node's SQLite" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE a(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, score REAL, tag TEXT COLLATE NOCASE)");
    try database.exec("INSERT INTO a(name, score, tag) VALUES ('x', 1.5, 'Red'), ('y', NULL, 'blue'), ('z', 3, 'RED'), ('w', 2, NULL)");
    try expect_rows(database, "SELECT name, seq FROM sqlite_sequence", &.{"a|4"});
    try database.exec("DELETE FROM a WHERE id = 4");
    try database.exec("INSERT INTO a(name, score, tag) VALUES ('v', 9, 'green')");
    try expect_rows(database, "SELECT id, name FROM a ORDER BY id", &.{
        "1|x",
        "2|y",
        "3|z",
        "5|v",
    });
    try expect_rows(database, "SELECT tag, count(*) FROM a GROUP BY tag ORDER BY tag", &.{
        "blue|1",
        "green|1",
        "Red|2",
    });
    try expect_rows(database, "SELECT name FROM a WHERE tag = 'red' ORDER BY name", &.{
        "x",
        "z",
    });
    try expect_rows(database, "SELECT name FROM a ORDER BY score DESC NULLS LAST, name", &.{
        "v",
        "z",
        "x",
        "y",
    });
    try expect_rows(database, "SELECT name FROM a ORDER BY score ASC NULLS LAST LIMIT 2 OFFSET 1", &.{
        "z",
        "v",
    });
    try expect_rows(database, "SELECT id FROM a UNION SELECT 10 UNION ALL SELECT 2 ORDER BY 1", &.{
        "1",
        "2",
        "2",
        "3",
        "5",
        "10",
    });
    try expect_rows(database, "SELECT id FROM a INTERSECT SELECT 3 UNION SELECT 7 EXCEPT SELECT 1 ORDER BY 1 DESC", &.{
        "7",
        "3",
    });
    try database.exec("CREATE TABLE b(k TEXT PRIMARY KEY, v INTEGER) WITHOUT ROWID");
    try database.exec("INSERT INTO b VALUES ('m', 1), ('a', 2), ('z', 3)");
    try expect_rows(database, "SELECT k, v FROM b", &.{
        "a|2",
        "m|1",
        "z|3",
    });
    try database.exec("INSERT OR IGNORE INTO b VALUES ('a', 20)");
    try database.exec("INSERT OR REPLACE INTO b VALUES ('z', 30)");
    try expect_rows(database, "SELECT k, v FROM b ORDER BY v", &.{
        "m|1",
        "a|2",
        "z|30",
    });
    try expect_rows(database, "UPDATE b SET v = v + a.id FROM a WHERE a.name = 'x' RETURNING k, v", &.{
        "a|3",
        "m|2",
        "z|31",
    });
    try database.exec("INSERT OR REPLACE INTO b SELECT name, id * 100 FROM a WHERE id > 2");
    try expect_rows(database, "SELECT count(*), sum(v) FROM b", &.{"4|805"});
    try expect_rows(database, "DELETE FROM b WHERE k IN (SELECT name FROM a WHERE score > 2) RETURNING k", &.{
        "v",
        "z",
    });
    try expect_rows(database, "SELECT x.k, (SELECT max(id) FROM a WHERE a.name < x.k) FROM b AS x ORDER BY x.k", &.{
        "a|NULL",
        "m|NULL",
    });
    try expect_rows(database, "SELECT * FROM (SELECT name, score * 2 AS d FROM a WHERE score IS NOT NULL) AS t WHERE d > 3 ORDER BY d", &.{
        "z|6.0",
        "v|18.0",
    });
    try expect_rows(database, "SELECT abs(-5), sign(-3), round(2.567, 2) || '', ceil(2.1), floor(-2.1), trunc(3.9), mod(7, 3), pow(2, 10), sqrt(16), exp(0), ln(1), log10(100), log(2, 8), pi() > 3", &.{"5|-1|2.57|3.0|-3.0|3.0|1.0|1024.0|4.0|1.0|0.0|2.0|3.0|1"});
    // node: no such function: soundex
    try expect_prepare_or_exec_error(database, "SELECT upper('abc'), lower('ABC'), length('héllo'), substr('abcdef', 2, 3), substr('abcdef', -2), replace('aXbX', 'X', '-'), instr('hello', 'll'), trim('  x  '), ltrim('xxa', 'x'), rtrim('ayy', 'y'), hex('ab'), unhex('6162'), quote('it''s'), quote(x'ff'), char(72, 105), unicode('A'), concat('a', NULL, 'b'), concat_ws('-', 'a', 'b', NULL, 'c'), format('%d-%s', 3, 'x'), soundex('Robert')");
    try expect_rows(database, "SELECT coalesce(NULL, NULL, 3), ifnull(NULL, 'x'), nullif(2, 2), iif(1 > 2, 'a', 'b'), typeof(1), typeof(1.5), typeof('x'), typeof(x'00'), typeof(NULL), likely(5), unlikely(6), min(3, 1, 2), max('a', 'c', 'b')", &.{"3|x|NULL|b|integer|real|text|blob|null|5|6|1|c"});
    // node: near "IS": syntax error
    try expect_prepare_or_exec_error(database, "SELECT 'abc' LIKE 'A%', 'abc' GLOB 'a*', 'a_c' LIKE 'a\\_c' ESCAPE '\\', 'abc' NOT LIKE '%z%', 'ABC' REGEXP_FREE IS NULL");
    // skipped, reals: SELECT 5 BETWEEN 1 AND 10, 3 IN (1, 2, 3), NULL IN (1), 1 IS NOT DISTINCT FROM 1, NULL IS DISTINCT FROM 1, ~5, 5 & 3, 5 | 3, 1 << 4, -16 >> 2, 7 / 2, 7 % 3, -7 / 2, 7.0 / 2 || ''
    try expect_rows(database, "SELECT CAST('3.7abc' AS REAL) || '', CAST(4.9 AS INTEGER), CAST(x'414243' AS TEXT), CAST('12' AS NUMERIC) + 1, CAST(NULL AS TEXT) IS NULL, CAST('-0' AS INTEGER)", &.{"3.7|4|ABC|13|1|0"});
    try expect_rows(database, "SELECT total_changes() > 0, changes() >= 0, last_insert_rowid() > 0, sqlite_version() IS NOT NULL, random() IS NOT NULL, length(randomblob(4)), zeroblob(3), typeof(zeroblob(2))", &.{"1|1|1|1|1|4|blob:000000|blob"});
    try expect_rows(database, "SELECT * FROM pragma_table_list ORDER BY schema, name", &.{
        "main|a|table|4|0|0",
        "main|b|table|2|1|0",
        "main|sqlite_schema|table|5|0|0",
        "main|sqlite_sequence|table|2|0|0",
        "temp|sqlite_temp_schema|table|5|0|0",
    });
    try database.exec("PRAGMA user_version = 7");
    try expect_rows(database, "PRAGMA user_version", &.{"7"});
    try database.exec("PRAGMA application_id = 42");
    try expect_rows(database, "PRAGMA application_id", &.{"42"});
    try expect_rows(database, "PRAGMA table_info(b)", &.{
        "0|k|TEXT|1|NULL|1",
        "1|v|INTEGER|0|NULL|0",
    });
    try database.exec("CREATE TABLE gv(a INTEGER, b INTEGER GENERATED ALWAYS AS (a * 3) VIRTUAL, c TEXT AS (printf('%03d', a)))");
    try database.exec("INSERT INTO gv(a) VALUES (1), (12)");
    try expect_rows(database, "SELECT a, b, c FROM gv ORDER BY a", &.{
        "1|3|001",
        "12|36|012",
    });
    try database.exec("CREATE TABLE ta AS SELECT name, score FROM a WHERE score IS NOT NULL");
    try expect_rows(database, "SELECT sql FROM sqlite_schema WHERE name = 'ta'", &.{"CREATE TABLE ta(name TEXT,score REAL)"});
    // skipped, reals: SELECT name, score FROM ta ORDER BY name
    try database.exec("CREATE TEMP TABLE tt(x)");
    try database.exec("INSERT INTO tt VALUES (1), (2)");
    try expect_rows(database, "SELECT sum(x) FROM temp.tt", &.{"3"});
    try expect_rows(database, "UPDATE a SET score = -1 WHERE name = 'q'", &.{});
    try expect_rows(database, "SELECT group_concat(name ORDER BY name DESC) FROM a", &.{"z,y,x,v"});
    try expect_rows(database, "SELECT string_agg(name, ',') FROM (SELECT name FROM a ORDER BY id)", &.{"x,y,z,v"});
    try expect_rows(database, "SELECT avg(score) IS NOT NULL, count(score), median(score) IS NULL FROM a", &.{"1|3|0"});
}

// Runs the math functions over numbers, number text, nulls and the arguments that give
// null, the tables CREATE TABLE AS makes, aggregates over ordered rows, the percentile
// aggregates and the text ADD COLUMN keeps, each case checked against node:sqlite.
test "sqlite math functions, CREATE TABLE AS and ordered aggregates follow node's SQLite" {
    const database = try open_database();
    defer database.destroy();
    try expect_rows(database, "SELECT ceil(-2.5), ceiling('3.2'), floor(4), trunc(-3.7), ceil('x'), floor(NULL), trunc(x'01')", &.{"-2.0|4.0|4|-3.0|NULL|NULL|NULL"});
    try expect_rows(database, "SELECT log(0), log(-1), ln(0), log(1, 8), log(0.5, 8), log('a'), log2(8), log10(1000), log(2, 0), log(10, 100)", &.{"NULL|NULL|NULL|NULL|NULL|NULL|3.0|3.0|NULL|2.0"});
    try expect_rows(database, "SELECT mod(7, 0) || '', mod(-7, 3) || '', mod(7.5, 2) || '', pow(2, -1) || '', power(0, 0) || '', atan2(0, -1) > 3, sqrt(-1) || '', acos(2) || '', degrees(pi()) || '', radians(180) > 3, mod('a', 2) || ''", &.{"NULL|-1.0|1.5|0.5|1.0|1|NULL|NULL|180.0|1|NULL"});
    try expect_rows(database, "SELECT round(sin(0), 6) || '', round(cos(0), 6) || '', round(tan(0), 6) || '', round(asin(1), 6) || '', round(atan(1), 6) || '', round(sinh(0), 6) || '', round(cosh(0), 6) || '', round(tanh(0), 6) || '', round(asinh(0), 6) || '', round(acosh(1), 6) || '', round(atanh(0), 6) || '', round(exp(1), 6) || ''", &.{"0.0|1.0|0.0|1.570796|0.785398|0.0|1.0|0.0|0.0|0.0|0.0|2.718282"});
    try expect_rows(database, "SELECT typeof(pi()), typeof(ceil(1)), typeof(ceil(1.5)), typeof(mod(4, 2)), typeof(sqrt('4')), sqrt(' 9 ')", &.{"real|integer|real|real|real|3.0"});
    try database.exec("CREATE TABLE src(n VARCHAR(10), s REAL, i INTEGER, b BLOB, x, d DECIMAL)");
    try database.exec("CREATE TABLE t AS SELECT n, s, i, b, x, d, s * 2 AS e, 1 AS one, 'q' AS q, n || 1 AS c, CAST(1 AS TEXT) AS ct, CAST(1 AS NUMERIC) AS cn FROM src");
    try database.exec("CREATE TABLE \"select\" AS SELECT 1 AS \"a b\", 2 AS short");
    try database.exec("CREATE TABLE wide AS SELECT 1 AS aVeryLongColumnNameNumberOne, 2 AS anotherQuiteLongColumnName");
    try expect_rows(database, "SELECT name, sql FROM sqlite_schema WHERE name IN ('t', 'select', 'wide') ORDER BY name", &.{
        "select|CREATE TABLE \"select\"(\"a b\",short)",
        "t|CREATE TABLE t(\n  n TEXT,\n  s REAL,\n  i INT,\n  b,\n  x,\n  d NUM,\n  e,\n  one,\n  q,\n  c,\n  ct TEXT,\n  cn NUM\n)",
        "wide|CREATE TABLE wide(\n  aVeryLongColumnNameNumberOne,\n  anotherQuiteLongColumnName\n)",
    });
    // node: table src already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE src(n VARCHAR(10), s REAL, i INTEGER, b BLOB, x, d DECIMAL)");
    // node: table t already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE t AS SELECT n, s, i, b, x, d, s * 2 AS e, CAST(1 AS TEXT) AS ct FROM src");
    try expect_rows(database, "SELECT name, type FROM pragma_table_info('t')", &.{
        "n|TEXT",
        "s|REAL",
        "i|INT",
        "b|",
        "x|",
        "d|NUM",
        "e|",
        "one|",
        "q|",
        "c|",
        "ct|TEXT",
        "cn|NUM",
    });
    try database.exec("CREATE TABLE g(k, v, w)");
    try database.exec("INSERT INTO g VALUES (1, 'b', 2), (1, 'a', 3), (2, 'c', 1), (1, 'c', 1), (2, NULL, 5)");
    try expect_rows(database, "SELECT k, group_concat(v ORDER BY v DESC), group_concat(v, '-' ORDER BY w), string_agg(v, '/' ORDER BY w DESC, v) FROM g GROUP BY k", &.{
        "1|c,b,a|c-b-a|a/b/c",
        "2|c|c|c",
    });
    // node: table g already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE g(k, v, w)");
    // node: ORDER BY may not be used with non-aggregate abs()
    try expect_prepare_or_exec_error(database, "SELECT abs(k ORDER BY k) FROM g");
    // node: table g already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE g(k, v, w)");
    // node: no such column: nope
    try expect_prepare_or_exec_error(database, "SELECT group_concat(v ORDER BY nope) FROM g");
    // node: table g already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE g(k, v, w)");
    // node: misuse of aggregate function count()
    try expect_prepare_or_exec_error(database, "SELECT group_concat(v ORDER BY count(*)) FROM g");
    // node: table g already exists
    try expect_prepare_or_exec_error(database, "CREATE TABLE g(k, v, w)");
    try database.exec("INSERT INTO g VALUES (1, 'b', 2), (1, 'a', 3)");
    try database.exec("CREATE VIEW gv AS SELECT group_concat(v ORDER BY w DESC) AS s FROM g");
    try expect_rows(database, "SELECT s FROM gv", &.{"a,a,b,b,c,c"});
    try database.exec("CREATE TABLE pa(x, p)");
    try database.exec("INSERT INTO pa VALUES (1, 50), (2, 50), (4, 50), (10, 50), (NULL, 50)");
    try expect_rows(database, "SELECT median(x) || '', percentile(x, 25) || '', percentile_cont(x, 0.25) || '', percentile_disc(x, 0.3) || '', percentile(x, p) || '', typeof(median(x)), percentile(1, '50') || '' FROM pa", &.{"3.0|1.75|1.75|1.0|3.0|real|1.0"});
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    try expect_rows(database, "SELECT median(x) FROM pa WHERE x > 100", &.{"NULL"});
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: the fraction argument to percentile() is not between 0.0 and 100.0
    try expect_prepare_or_exec_error(database, "SELECT percentile(x, 101) FROM pa");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: input to median() is not numeric
    try expect_prepare_or_exec_error(database, "SELECT median('a')");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: the fraction argument to percentile() is not the same for all input rows
    try expect_prepare_or_exec_error(database, "SELECT percentile(x, x) FROM pa");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: the fraction argument to percentile_cont() is not between 0.0 and 1.0
    try expect_prepare_or_exec_error(database, "SELECT percentile_cont(x, 2) FROM pa");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: wrong number of arguments to function median()
    try expect_prepare_or_exec_error(database, "SELECT median(x, 1) FROM pa");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: the fraction argument to percentile() is not between 0.0 and 100.0
    try expect_prepare_or_exec_error(database, "SELECT percentile(1, NULL)");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: Inf input to median()
    try expect_prepare_or_exec_error(database, "SELECT median(1e999)");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: input to median() is not numeric
    try expect_prepare_or_exec_error(database, "SELECT median(x'01')");
    try database.exec("CREATE TABLE IF NOT EXISTS pa(x, p)");
    // node: the fraction argument to percentile() is not between 0.0 and 100.0
    try expect_prepare_or_exec_error(database, "SELECT percentile(1, 'x')");
    try database.exec("CREATE TABLE ac(a)");
    try database.exec("ALTER TABLE ac ADD COLUMN   c  INTEGER   DEFAULT (1+2)  CHECK( c > 0 ) ;  ");
    try database.exec("ALTER TABLE ac ADD d TEXT COLLATE nocase /* x */");
    try database.exec("ALTER TABLE ac ADD COLUMN e AS (a * 2)");
    try database.exec("INSERT INTO ac(a) VALUES (4)");
    try expect_rows(database, "SELECT sql FROM sqlite_schema WHERE name = 'ac' UNION ALL SELECT a || c || coalesce(d, '-') || e FROM ac", &.{
        "CREATE TABLE ac(a, c  INTEGER   DEFAULT (1+2)  CHECK( c > 0 ), d TEXT COLLATE nocase /* x */, e AS (a * 2))",
        "43-8",
    });
}

// Runs table constraints, table and column renames, CTEs before data changes and the
// string functions over their edge arguments, each case checked against node:sqlite.
test "sqlite constraints, renames, statement CTEs and string functions follow node's SQLite" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE p(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT, CONSTRAINT pk_code UNIQUE (code), CONSTRAINT ck CHECK (length(code) < 10))");
    try database.exec("CREATE TABLE c(id INTEGER, pid INTEGER, note TEXT DEFAULT 'n', CONSTRAINT fk FOREIGN KEY (pid) REFERENCES p(id) ON DELETE CASCADE ON UPDATE SET NULL, PRIMARY KEY (id), CHECK (note <> 'bad'))");
    try database.exec("INSERT INTO p(code) VALUES ('a'), ('b')");
    try database.exec("INSERT INTO c VALUES (1, 1, 'x'), (2, 2, 'y')");
    try database.exec("ALTER TABLE p RENAME TO parent");
    try database.exec("ALTER TABLE c RENAME COLUMN pid TO parent_id");
    try database.exec("ALTER TABLE c RENAME COLUMN note TO memo");
    try expect_rows(database, "SELECT type, name, tbl_name, sql FROM sqlite_schema ORDER BY name", &.{
        "table|c|c|CREATE TABLE c(id INTEGER, parent_id INTEGER, memo TEXT DEFAULT 'n', CONSTRAINT fk FOREIGN KEY (parent_id) REFERENCES \"parent\"(id) ON DELETE CASCADE ON UPDATE SET NULL, PRIMARY KEY (id), CHECK (memo <> 'bad'))",
        "table|parent|parent|CREATE TABLE \"parent\"(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT, CONSTRAINT pk_code UNIQUE (code), CONSTRAINT ck CHECK (length(code) < 10))",
        "index|sqlite_autoindex_parent_1|parent|NULL",
        "table|sqlite_sequence|sqlite_sequence|CREATE TABLE sqlite_sequence(name,seq)",
    });
    try database.exec("CREATE TABLE p(id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT)");
    try database.exec("INSERT INTO p(code) VALUES ('a')");
    try database.exec("ALTER TABLE p RENAME TO q");
    try expect_rows(database, "SELECT name, seq FROM sqlite_sequence", &.{
        "parent|2",
        "q|1",
    });
    try database.exec("CREATE TABLE r1(a, b CHECK (b > 0))");
    try database.exec("ALTER TABLE r1 RENAME COLUMN b TO bb");
    // node: CHECK constraint failed: bb > 0
    try expect_prepare_or_exec_error(database, "INSERT INTO r1 VALUES (1, -1)");
    try database.exec("CREATE TABLE r2(a, b)");
    // node: error in table r2 after rename: duplicate column name: b
    try expect_prepare_or_exec_error(database, "ALTER TABLE r2 RENAME COLUMN a TO b");
    try database.exec("CREATE TABLE r3(a, b)");
    // node: there is already another table or index with this name: r3
    try expect_prepare_or_exec_error(database, "ALTER TABLE r3 RENAME TO r3");
    try database.exec("CREATE TABLE r4(a, b)");
    try database.exec("CREATE TABLE s4(x)");
    // node: there is already another table or index with this name: s4
    try expect_prepare_or_exec_error(database, "ALTER TABLE r4 RENAME TO s4");
    try database.exec("CREATE TABLE r5(a, b)");
    // node: duplicate column name: a
    try expect_prepare_or_exec_error(database, "ALTER TABLE r5 ADD COLUMN a INT");
    try database.exec("CREATE TABLE r6(a, b)");
    try database.exec("INSERT INTO r6 VALUES (1, 2)");
    // node: Cannot add a NOT NULL column with default value NULL
    try expect_prepare_or_exec_error(database, "ALTER TABLE r6 ADD COLUMN z NOT NULL");
    try database.exec("CREATE TABLE r7(a, b)");
    // node: Cannot add a UNIQUE column
    try expect_prepare_or_exec_error(database, "ALTER TABLE r7 ADD COLUMN z UNIQUE");
    try database.exec("CREATE TABLE r8(a, b)");
    try expect_rows(database, "ALTER TABLE r8 ADD COLUMN z DEFAULT (random())", &.{});
    try database.exec("CREATE TABLE r9(a, b)");
    try database.exec("INSERT INTO r9 VALUES (1, 2)");
    // node: Cannot add a column with non-constant default
    try expect_prepare_or_exec_error(database, "ALTER TABLE r9 ADD COLUMN z DEFAULT CURRENT_TIMESTAMP");
    try database.exec("CREATE TABLE r10(a, b)");
    try database.exec("ALTER TABLE r10 ADD COLUMN z INT NOT NULL DEFAULT 3");
    try database.exec("INSERT INTO r10(a) VALUES (1)");
    try expect_rows(database, "SELECT a, b, z FROM r10", &.{"1|NULL|3"});
    try database.exec("CREATE TABLE w(id INTEGER PRIMARY KEY, v)");
    try database.exec("INSERT INTO w VALUES (1, 'a'), (2, 'b'), (3, 'c')");
    try database.exec("WITH t(k) AS (SELECT 2) UPDATE w SET v = v || '!' WHERE id IN (SELECT k FROM t)");
    try database.exec("WITH t(k) AS (VALUES (3)) DELETE FROM w WHERE id = (SELECT k FROM t)");
    try database.exec("WITH t AS (SELECT 9 AS id, 'z' AS v) INSERT INTO w SELECT * FROM t");
    try expect_rows(database, "SELECT id, v FROM w ORDER BY id", &.{
        "1|a",
        "2|b!",
        "9|z",
    });
    try expect_rows(database, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5), m AS (SELECT i * i AS sq FROM n) SELECT group_concat(sq) FROM m", &.{"1,4,9,16,25"});
    try expect_rows(database, "SELECT replace('aXbXc', 'X', '--'), replace('abc', '', 'z'), replace(NULL, 'a', 'b'), replace('abc', 'b', NULL), typeof(replace(x'616263', x'62', x'7a')), hex(replace(x'616263', 'b', 'z'))", &.{"a--b--c|abc|NULL|NULL|text|617A63"});
    try expect_rows(database, "SELECT trim('  a  '), ltrim('xxaxx', 'x'), rtrim('xxaxx', 'x'), trim('abcba', 'ab'), trim(NULL), trim('a', NULL), hex(trim(x'00610000', x'00'))", &.{"a|axx|xxa|c|NULL|NULL|00610000"});
    try expect_rows(database, "SELECT instr('hello', 'l'), instr('hello', ''), instr(NULL, 'a'), instr(x'0102', x'02'), instr('abc', 'z'), substr('hello', -3, 2), substr('hello', 0, 2), substr('hello', 2), substr(x'01020304', 2, 2) = x'0203', substring('abc', 2, -1)", &.{"3|1|NULL|2|0|ll|h|ello|1|a"});
    try expect_rows(database, "SELECT char(72, 105), char(), unicode('A'), unicode(''), hex('é'), lower('ÄB'), upper('äb'), length('héllo'), length(x'0102'), octet_length('héllo'), quote('it''s'), quote(x'0a'), quote(1.5), quote(NULL)", &.{"Hi||65|NULL|C3A9|Äb|äB|5|2|6|'it''s'|X'0A'|1.5|NULL"});
    try expect_rows(database, "SELECT unhex('4142'), unhex('41 42', ' '), unhex('4'), unhex('zz'), typeof(zeroblob(3)), length(randomblob(4)), hex(zeroblob(2)), iif(1, 'y', 'n'), iif(0, 'y'), nullif(1, 1), nullif(1, 2), ifnull(NULL, 3), coalesce(NULL, NULL, 'c')", &.{"blob:4142|blob:4142|NULL|NULL|blob|4|0000|y|NULL|NULL|1|3|c"});
    try expect_rows(database, "SELECT like('a%', 'ABC'), like('a\\%', 'a%', '\\'), glob('a*', 'abc'), glob('[a-c]?', 'bz'), 'abc' LIKE 'A_C', 'abc' GLOB 'A*', 'a_c' LIKE 'a\\_c' ESCAPE '\\', likely(1), unlikely(0), likelihood(1, 0.5)", &.{"1|1|1|1|1|0|1|1|0|1"});
    try expect_rows(database, "SELECT abs(-9223372036854775807), sign('x'), sign('3'), sign(-0.5), abs('-3'), abs(NULL), round(-2.5), round(2.5), round(1.005, 2) || '', round(123.456, -1) || ''", &.{"9223372036854775807|NULL|1|-1|3.0|NULL|-3.0|3.0|1.0|123.0"});
    // node: integer overflow
    try expect_prepare_or_exec_error(database, "SELECT abs(-9223372036854775808)");
    try expect_rows(database, "SELECT printf('%5s|%-5s|%05d|%+d|%x|%X|%o|%c|%%|%.3s|%q|%Q|%w', 'ab', 'cd', 42, 7, 255, 255, 8, 'z', 'abcdef', 'it''s', NULL, 'a\"b')", &.{"   ab|cd   |00042|+7|ff|FF|10|z|%|abc|it''s|NULL|a\"\"b"});
    try expect_rows(database, "SELECT format('%e|%.2e|%g|%10.3f|%-10d|', 1234.5, 0.000123, 1e20, 3.14159, 5), printf('%s'), printf('%d', 'abc'), printf('%lld', 9007199254740993), printf('%,d', 1234567)", &.{"1.234500e+03|1.23e-04|1e+20|     3.142|5         |||0|9007199254740993|1,234,567"});
    try expect_rows(database, "SELECT typeof(replace(5, '', 'x')), typeof(replace(x'01', '', 'x')), replace('abc', '', NULL), typeof(replace(5, '5', '6'))", &.{"text|text|abc|text"});
    try expect_rows(database, "SELECT typeof(trim(x'61')), hex(trim('éa', 'è')), trim('éaé', 'é'), hex(trim(x'20610020')), typeof(ltrim(5)), rtrim('abcab', 'ba')", &.{"text|C3A961|a|6100|text|abc"});
}

test "sqlite views, checks and indexes keep every expression kind across a rollback" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE t(a INTEGER, b TEXT COLLATE NOCASE DEFAULT ('x' || 'y'), c REAL DEFAULT (-1.5), d DEFAULT (CAST('7' AS INTEGER)), CHECK (a IS NOT NULL AND a BETWEEN -100 AND 100), CHECK (b NOT LIKE '%!%%' ESCAPE '!'), CHECK (CASE WHEN a > 50 THEN c > 0 ELSE 1 END), CHECK (a NOT IN (13, 66)), CHECK (coalesce(c, 0) >= -10), CHECK (+a = a AND ~a = -a - 1), CHECK (b GLOB '*' OR b IS NULL), CHECK (typeof(d) IN ('integer','null','text','real')))");
    try database.exec("CREATE TABLE u(k INTEGER PRIMARY KEY, v)");
    try database.exec("INSERT INTO u VALUES (1, 'one'), (2, 'two'), (3, 'three')");
    try database.exec("INSERT INTO t(a, b, c) VALUES (1, 'p', 2.5), (2, 'Q', NULL), (60, 'r', 1)");
    try database.exec("CREATE VIEW v1 AS SELECT t.a, u.v, (SELECT count(*) FROM u WHERE u.k <= t.a) AS n, EXISTS (SELECT 1 FROM u WHERE u.k = t.a) AS e FROM t LEFT JOIN u ON u.k = t.a WHERE t.a IN (SELECT k FROM u UNION SELECT 60) ORDER BY t.a DESC LIMIT 5 OFFSET 0");
    try database.exec("CREATE VIEW v2 AS WITH w(x) AS (SELECT k * 2 FROM u) SELECT x, CASE x WHEN 2 THEN 'two' ELSE 'other' END AS label FROM w UNION ALL SELECT * FROM (VALUES (100, 'hundred'))");
    try database.exec("CREATE VIEW v3 AS SELECT d, group_concat(DISTINCT b ORDER BY b) AS bs, sum(a) FILTER (WHERE a > 1) AS s, count(*) FROM t GROUP BY d HAVING count(*) > 0");
    try database.exec("CREATE VIEW v4 AS SELECT a FROM t INTERSECT SELECT k FROM u EXCEPT SELECT 3");
    try database.exec("CREATE VIEW v5 AS SELECT x.k, y.v FROM u AS x JOIN u AS y USING (k) NATURAL JOIN (SELECT k, v FROM u) AS z WHERE x.k IS NOT 2 AND y.v COLLATE NOCASE <> 'ONE'");
    try database.exec("CREATE INDEX ti ON t(b COLLATE NOCASE DESC, a) WHERE a > 0");
    try database.exec("CREATE INDEX te ON t(a + 1, lower(b))");
    try database.exec("BEGIN");
    try database.exec("INSERT INTO t(a, b, c) VALUES (5, 'z', 1)");
    try database.exec("SAVEPOINT s1");
    try database.exec("DELETE FROM u WHERE k = 1");
    try database.exec("ROLLBACK TO s1");
    try database.exec("RELEASE s1");
    try database.exec("ROLLBACK");
    try expect_rows(database, "SELECT (SELECT group_concat(a || ':' || v || ':' || n || ':' || e, ',') FROM v1) || '|' || (SELECT group_concat(x || label, ',') FROM v2) || '|' || (SELECT group_concat(coalesce(d,'n') || bs || coalesce(s,'n'), ',') FROM v3) || '|' || (SELECT group_concat(a, ',') FROM v4) || '|' || (SELECT group_concat(k || v, ',') FROM v5) || '|' || (SELECT count(*) FROM t)", &.{"2:two:2:1,1:one:1:1|2two,4other,6other,100hundred|7p,Q,r62|1,2|3three|3"});
    try database.exec("CREATE TABLE t2(a INTEGER CHECK (a > 0), b)");
    try database.exec("CREATE VIEW w2 AS SELECT a, b, a % 3 AS m, a / 2 AS h, a << 1 AS s, a & 1 AS n, a | 4 AS o, -a AS neg, NOT a AS na, a IS NULL AS isn, a NOTNULL AS nn, b ISNULL AS bn, substr(b, 2) AS sb FROM t2");
    try database.exec("INSERT INTO t2 VALUES (5, 'hello'), (8, NULL)");
    try database.exec("BEGIN");
    try database.exec("UPDATE t2 SET a = a + 1");
    try database.exec("ROLLBACK");
    try expect_rows(database, "SELECT group_concat(a || m || h || s || n || o || neg || na || isn || nn || bn || coalesce(sb, '-'), ',') FROM w2", &.{"5221015-50010ello,82416012-80011-"});
    try database.exec("CREATE TABLE p(id INTEGER PRIMARY KEY)");
    try database.exec("CREATE TABLE c(pid REFERENCES p(id) ON DELETE CASCADE DEFERRABLE INITIALLY DEFERRED, note TEXT DEFAULT CURRENT_DATE, CHECK (pid > 0))");
    try database.exec("PRAGMA foreign_keys = ON");
    try database.exec("INSERT INTO p VALUES (1), (2)");
    try database.exec("INSERT INTO c(pid) VALUES (1), (2)");
    try database.exec("SAVEPOINT a");
    try database.exec("DELETE FROM p WHERE id = 1");
    try database.exec("SAVEPOINT b");
    try database.exec("DELETE FROM p WHERE id = 2");
    try database.exec("ROLLBACK TO a");
    try database.exec("RELEASE a");
    try expect_rows(database, "SELECT (SELECT count(*) FROM c) || ',' || (SELECT count(*) FROM p)", &.{"2,2"});
    try database.exec("CREATE TABLE xa(k,v)");
    try database.exec("CREATE TABLE ya(k,v)");
    try database.exec("CREATE TABLE za(k,v)");
    try database.exec("INSERT INTO xa VALUES (1,'a')");
    try database.exec("INSERT INTO ya VALUES (1,'b')");
    try database.exec("INSERT INTO za VALUES (1,'a'),(1,'b')");
    // node: ambiguous column name: v
    try expect_prepare_or_exec_error(database, "SELECT k || v FROM xa JOIN ya USING (k) NATURAL JOIN za");
    // node: ambiguous column name: v
    try expect_prepare_or_exec_error(database, "SELECT xa.v || ya.v || v FROM xa, ya JOIN za USING (v)");
    try expect_rows(database, "SELECT count(*) FROM xa JOIN ya ON 1 JOIN za USING (v)", &.{"1"});
}

test "sqlite updates, drops, upserts, dates and printf follow node's SQLite" {
    const database = try open_database();
    defer database.destroy();
    try database.exec("CREATE TABLE q1(id INTEGER PRIMARY KEY, u UNIQUE, w)");
    try database.exec("INSERT INTO q1 VALUES (1, 'a', 1), (2, 'b', 2), (3, 'c', 3)");
    // node: datatype mismatch
    try expect_prepare_or_exec_error(database, "UPDATE q1 SET id = NULL WHERE id = 1");
    try database.exec("UPDATE q1 SET id = '7' WHERE id = 1");
    // node: datatype mismatch
    try expect_prepare_or_exec_error(database, "UPDATE q1 SET id = 'x' WHERE id = 2");
    try database.exec("UPDATE OR IGNORE q1 SET u = 'c' WHERE id = 7");
    try database.exec("UPDATE OR REPLACE q1 SET u = 'c' WHERE id = 7");
    // node: UNIQUE constraint failed: q1.u
    try expect_prepare_or_exec_error(database, "UPDATE OR FAIL q1 SET u = 'b'");
    // node: UNIQUE constraint failed: q1.u
    try expect_prepare_or_exec_error(database, "UPDATE OR ABORT q1 SET u = 'b'");
    // node: UNIQUE constraint failed: q1.u
    try expect_prepare_or_exec_error(database, "UPDATE OR ROLLBACK q1 SET u = 'b'");
    try database.exec("UPDATE q1 SET rowid = 20 WHERE u = 'b' RETURNING id, u");
    try database.exec("UPDATE q1 SET (u, w) = ('z', 9) WHERE id = 20");
    try expect_rows(database, "SELECT group_concat(id || u || w, ',') FROM (SELECT * FROM q1 ORDER BY id)", &.{"7c1,20z9"});
    try database.exec("CREATE TABLE q2(id INTEGER PRIMARY KEY AUTOINCREMENT, u)");
    try database.exec("CREATE INDEX q2u ON q2(u)");
    try database.exec("CREATE INDEX q2v ON q2(u, id)");
    try database.exec("INSERT INTO q2(u) VALUES ('a')");
    try database.exec("DROP TABLE q2");
    try database.exec("SELECT count(*) FROM sqlite_sequence");
    try database.exec("SELECT count(*) FROM sqlite_schema WHERE tbl_name = 'q2'");
    try database.exec("DROP INDEX IF EXISTS nope");
    // node: no such index: nope
    try expect_prepare_or_exec_error(database, "DROP INDEX nope");
    // node: table sqlite_master may not be dropped
    try expect_prepare_or_exec_error(database, "DROP TABLE sqlite_schema");
    try database.exec("DROP TABLE IF EXISTS nope");
    try database.exec("DROP VIEW IF EXISTS nope");
    // node: no such view: nope
    try expect_prepare_or_exec_error(database, "DROP VIEW nope");
    // node: no such table: main.nope
    try expect_prepare_or_exec_error(database, "DROP TABLE main.nope");
    try database.exec("CREATE VIEW q2view AS SELECT 1");
    // node: use DROP VIEW to delete view q2view
    try expect_prepare_or_exec_error(database, "DROP TABLE q2view");
    try database.exec("CREATE TABLE q2t(a)");
    // node: use DROP TABLE to delete table q2t
    try expect_prepare_or_exec_error(database, "DROP VIEW q2t");
    // node: index associated with UNIQUE or PRIMARY KEY constraint cannot be dropped
    try expect_prepare_or_exec_error(database, "DROP INDEX sqlite_autoindex_q1_1");
    try expect_rows(database, "SELECT 1", &.{"1"});
    try database.exec("CREATE TABLE q3(id INTEGER PRIMARY KEY, a UNIQUE, b, c, UNIQUE (b, c))");
    try database.exec("INSERT INTO q3 VALUES (1, 'x', 1, 1)");
    try database.exec("INSERT INTO q3 VALUES (1, 'y', 2, 2) ON CONFLICT (id) DO UPDATE SET a = excluded.a || q3.a RETURNING *");
    // node: UNIQUE constraint failed: q3.a
    try expect_prepare_or_exec_error(database, "INSERT INTO q3 VALUES (5, 'yx', 3, 3) ON CONFLICT (rowid) DO NOTHING");
    try database.exec("INSERT INTO q3 VALUES (6, 'yx', 3, 3) ON CONFLICT (a) DO UPDATE SET b = b + 10 WHERE excluded.c > 0 RETURNING id, b");
    try database.exec("INSERT INTO q3 VALUES (7, 'new', 11, 1) ON CONFLICT (c, b) DO UPDATE SET a = 'pair'");
    // node: UNIQUE constraint failed: q3.b, q3.c
    try expect_prepare_or_exec_error(database, "INSERT INTO q3 VALUES (8, 'zz', 11, 1) ON CONFLICT (a) DO UPDATE SET a = 'never'");
    // node: ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint
    try expect_prepare_or_exec_error(database, "INSERT INTO q3 VALUES (9, 'pair', 50, 50) ON CONFLICT (b) DO NOTHING");
    try database.exec("INSERT INTO q3 VALUES (9, 'pair', 50, 50) ON CONFLICT (a) DO UPDATE SET id = 1");
    // node: no such column: nosuch
    try expect_prepare_or_exec_error(database, "INSERT INTO q3 VALUES (9, 'pair', 50, 50) ON CONFLICT (a) DO UPDATE SET nosuch = 1");
    try database.exec("INSERT INTO q3 VALUES (9, 'pair', 50, 50) ON CONFLICT (a) DO UPDATE SET b = 1 WHERE 0");
    try database.exec("INSERT INTO q3 VALUES (1, 'pair', 60, 60) ON CONFLICT (a) DO NOTHING ON CONFLICT DO UPDATE SET b = 70");
    try database.exec("INSERT INTO q3 VALUES (10, 'q', 1, 1), (11, 'q', 2, 2) ON CONFLICT DO NOTHING");
    try expect_rows(database, "SELECT group_concat(id || a || b || c, ',') FROM (SELECT * FROM q3 ORDER BY id)", &.{"1pair111,10q11"});
    try database.exec("SELECT date('2024-03-15 10:20:30', 'start of year') || date('2024-03-15', 'start of month') || datetime('2024-03-15 10:20:30', 'start of day') || datetime('2024-03-15 10:20:30', '+1 hours', '-30 minutes', '+15 seconds') || date('2024-03-15', 'weekday 0') || date('2024-03-15', 'weekday 5') || datetime('2024-03-15 10:00', '+02:30') || datetime('2024-03-15 10:00', '-01:15:30.5') || datetime('2024-03-15 10:00', '+1 year', '-2 months', '+3 days')");
    try database.exec("SELECT datetime(1700000000, 'unixepoch') || datetime(2460000.5) || datetime(2460000.5, 'julianday') || datetime(1700000000, 'auto') || datetime(2460000.5, 'auto') || coalesce(datetime('x'), 'n') || coalesce(datetime('2024-13-01'), 'n') || coalesce(time('25:00'), 'n') || time('12:34') || time('12:34:56.789') || time('12:34:56.789', 'subsec') || coalesce(time('1:2'), 'n') || coalesce(time('12:3'), 'n') || coalesce(date('2024-03-15', 'nonsense'), 'n') || coalesce(date('2024-03-15', '+x days'), 'n') || unixepoch('2024-03-15') || julianday('2024-03-15') || strftime('%Y %m %d %H %M %S %f %j %w %u %s %J %%', '2024-03-15 10:20:30.25')");
    try expect_rows(database, "SELECT coalesce(date('2024-03-15', '+25:00'), 'n') || coalesce(date('2024-03-15', '+12:61'), 'n') || datetime('2024-03-15T10:20:30Z') || datetime('2024-03-15 10:20:30+05:30') || datetime('2024-03-15 10:20:30-0130') || datetime('10:20') || date('2024-03-15', 'ceiling') || date('2024-01-31', '+1 month', 'floor') || date('2024-01-31', '+1 month', 'ceiling') || timediff('2024-03-15', '2023-01-01') || datetime('2024-03-15 10:20:30.5', 'subsecond')", &.{"NULL"});
    try database.exec("SELECT printf('%g|%g|%g|%g|%e|%E|%10.3e|%G', 0.0001, 123456789.0, 1e-10, 100.0, 12345.678, 0.000123, 9.5, 1e20)");
    try database.exec("SELECT printf('%q|%Q|%Q|%w|%c|%5c|%-5s|%05d|%+d|% d|%,d|%x|%X|%o|%#x|%#o|%.3s|%!.3s|%10.4f|%-10.2f|%z', 'it''s', 'it''s', NULL, 'a\"b', 'xyz', 'q', 'ab', 42, 42, 42, 1234567, 255, 255, 8, 255, 8, 'abcdef', 'ábcdef', 3.14159, 2.5, 'zz')");
    try database.exec("SELECT printf('%lld|%lli|%llu|%u|%p|%n|%*d|%.*f|%s', 1, 2, -1, -1, 255, 1, 6, 7, 2, 3.14159, 'end')");
    try expect_rows(database, "SELECT printf('%.0f|%.1f|%.20f|%5.1g|%#g|%.0e|%r|%r|%r|%r|%05r|%+r|%-5r|%r|%r|%p|%#p|%n%d|%u|%T and the rest', 2.5, 0.05, 1.0/3, 123.0, 1.0, 15.0, 1, 2, 3, 11, 3, 3, 3, -12, 112, 255, 255, 5, -5)", &.{"3|0.1|0.33333333333333330000|1e+02|1.00000|2e+01|1st|2nd|3rd|11th|003rd|+3rd|3rd  |-12th|112th|FF|0xFF|5|18446744073709551611|"});
    try database.exec("CREATE TABLE rv(a,b,c)");
    try database.exec("INSERT INTO rv VALUES (1,2,3)");
    // node: 2 columns assigned 3 values
    try expect_prepare_or_exec_error(database, "UPDATE rv SET (a,b) = (5,6,7)");
    // node: 2 columns assigned 1 values
    try expect_prepare_or_exec_error(database, "UPDATE rv SET (a,b) = 5");
    try database.exec("UPDATE rv SET (a) = (4)");
    try database.exec("UPDATE rv SET (a,b) = (b, a), c = 0");
    try database.exec("UPDATE rv SET c = 1, (a,b) = ((a + 10),(2))");
    try expect_rows(database, "SELECT a || b || c FROM rv", &.{"1221"});
    try database.exec("CREATE TABLE up(id INTEGER PRIMARY KEY, a UNIQUE, b)");
    try database.exec("INSERT INTO up VALUES (1,'x',0),(2,'y',0)");
    try database.exec("INSERT INTO up VALUES (1,'z',5) ON CONFLICT DO UPDATE SET b = 10");
    try database.exec("INSERT INTO up VALUES (3,'x',5) ON CONFLICT DO UPDATE SET b = b + 1");
    try database.exec("INSERT INTO up VALUES (2,'x',5) ON CONFLICT DO UPDATE SET b = b + 100");
    // node: near "ON": syntax error
    try expect_prepare_or_exec_error(database, "INSERT INTO up VALUES (1,'q',5) ON CONFLICT DO NOTHING ON CONFLICT (a) DO NOTHING");
    try database.exec("INSERT INTO up VALUES (2,'x',5) ON CONFLICT (a) DO UPDATE SET b = 7 ON CONFLICT (id) DO UPDATE SET b = 8");
    try database.exec("INSERT INTO up VALUES (2,'w',5) ON CONFLICT (a) DO UPDATE SET b = 7 ON CONFLICT (id) DO UPDATE SET b = 8");
    // node: 1st ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint
    try expect_prepare_or_exec_error(database, "INSERT INTO up VALUES (9,'w',5) ON CONFLICT (b) DO NOTHING ON CONFLICT DO NOTHING");
    // node: 2nd ON CONFLICT clause does not match any PRIMARY KEY or UNIQUE constraint
    try expect_prepare_or_exec_error(database, "INSERT INTO up VALUES (9,'w',5) ON CONFLICT (a) DO NOTHING ON CONFLICT (b) DO NOTHING");
    try database.exec("INSERT INTO up VALUES (1,'y',5) ON CONFLICT (a) DO UPDATE SET b = 50 ON CONFLICT DO UPDATE SET b = 60");
    // node: UNIQUE constraint failed: up.id
    try expect_prepare_or_exec_error(database, "INSERT INTO up VALUES (1,'v',5) ON CONFLICT (a) DO UPDATE SET b = 50 ON CONFLICT (a) DO NOTHING");
    try database.exec("SELECT group_concat(id || a || b, ',') FROM (SELECT * FROM up ORDER BY id)");
    try expect_rows(database, "SELECT printf('a%Fb') || printf('a%yb') || printf('x%') || printf('x%5') || printf('%-') || printf('%r', 'x') || printf('%r', 2.7)", &.{"aax%x0th2nd"});
}

//
// Grouped queries whose expressions hold aggregates inside other expressions, subqueries,
// CTEs and joins of subqueries, collated grouping, a union,
// printf's fixed and exponent forms, index pragmas, nested savepoints, foreign key update
// cascades and drops, each checked against the rows SQLite 3.45 gives.
//
const sqlite_cases = [_]struct { sql: []const u8, rows: []const []const u8 }{
    .{ .sql = "SELECT a, (SELECT count(*) FROM t AS u WHERE u.a = t.a) + count(*), EXISTS (SELECT 1 FROM t AS u WHERE u.a = t.a AND u.b > 15), count(*) IN (SELECT id FROM t), sum(b) || '!', abs(-sum(b)), typeof(total(b)), max(b) IS NOT NULL FROM t GROUP BY a HAVING count(*) >= 1 ORDER BY sum(b) DESC, a", .rows = &.{ "Z|2|1|1|40!|40|real|1", "x|4|1|1|40!|40|real|1", "y|2|1|1|20!|20|real|1" } },
    .{ .sql = "SELECT a, max(b) FROM t GROUP BY a COLLATE NOCASE ORDER BY 1", .rows = &.{ "Z|40", "x|30", "y|20" } },
    .{ .sql = "SELECT a FROM t UNION SELECT c FROM t ORDER BY 1", .rows = &.{ "NULL", "Z", "p", "r", "s", "x", "y" } },
    .{ .sql = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5) SELECT group_concat(i, ',') FROM n", .rows = &.{ "1,2,3,4,5" } },
    .{ .sql = "WITH s AS (SELECT a, sum(b) AS total FROM t GROUP BY a) SELECT a, total FROM s WHERE total > (SELECT avg(total) FROM s) ORDER BY a", .rows = &.{ "Z|40", "x|40" } },
    .{ .sql = "SELECT x.a, y.n FROM (SELECT a FROM t WHERE b > 15) AS x JOIN (SELECT a, count(*) AS n FROM t GROUP BY a) AS y ON x.a = y.a ORDER BY 1", .rows = &.{ "Z|1", "x|2", "y|1" } },
    .{ .sql = "SELECT printf('%.25f', 0.1), printf('%.3e', 12345.678), printf('%20.10f', 3.5), printf('%-8s|', 'ab'), printf('%05d', 42), printf('%x %X %o', 255, 255, 8), printf('%c', 'hello'), printf('%q', 'it''s'), printf('%.30f', 1e-5)", .rows = &.{ "0.1000000000000000000000000|1.235e+04|        3.5000000000|ab      ||00042|ff FF 10|h|it''s|0.000010000000000000000000000000" } },
    .{ .sql = "SELECT round(2.5), round(-2.5), round(1.23456, 3), trim('  a  '), ltrim('xxa', 'x'), rtrim('axx', 'x'), replace('abcabc', 'b', 'Z'), substr('hello', -3, 2), instr('hello', 'll'), hex('ab'), unicode('A'), char(72, 105), quote(X'0A'), zeroblob(2), length(X'0102'), likely(1), nullif(1, 1), iif(1, 'y', 'n')", .rows = &.{ "3.0|-3.0|1.235|a|a|a|aZcaZc|ll|3|6162|65|Hi|X'0A'|blob:0000|2|1|NULL|y" } },
    .{ .sql = "PRAGMA index_info(i_ab)", .rows = &.{ "0|1|a", "1|2|b" } },
    .{ .sql = "PRAGMA index_xinfo(i_ab)", .rows = &.{ "0|1|a|0|BINARY|1", "1|2|b|1|BINARY|1", "2|-1|NULL|0|BINARY|0" } },
    .{ .sql = "PRAGMA index_list(t)", .rows = &.{ "0|i_c|1|c|1", "1|i_ab|0|c|0" } },
    .{ .sql = "SAVEPOINT s1", .rows = &.{  } },
    .{ .sql = "INSERT INTO t VALUES (9,'q',90,'w')", .rows = &.{  } },
    .{ .sql = "SAVEPOINT s2", .rows = &.{  } },
    .{ .sql = "DELETE FROM t WHERE id < 3", .rows = &.{  } },
    .{ .sql = "ROLLBACK TO s2", .rows = &.{  } },
    .{ .sql = "SELECT count(*) FROM t", .rows = &.{ "5" } },
    .{ .sql = "ROLLBACK TO s1", .rows = &.{  } },
    .{ .sql = "RELEASE s1", .rows = &.{  } },
    .{ .sql = "SELECT count(*) FROM t", .rows = &.{ "4" } },
    .{ .sql = "UPDATE parent SET k = 'c' WHERE id = 1", .rows = &.{  } },
    .{ .sql = "SELECT id, pk FROM child ORDER BY id", .rows = &.{ "1|c", "2|b", "3|c" } },
    .{ .sql = "DELETE FROM parent WHERE id = 2", .rows = &.{  } },
    .{ .sql = "SELECT id, pk FROM child ORDER BY id", .rows = &.{ "1|c", "2|NULL", "3|c" } },
    .{ .sql = "INSERT INTO t VALUES (7,'q',70,NULL)", .rows = &.{  } },
    .{ .sql = "DROP INDEX i_ab", .rows = &.{  } },
    .{ .sql = "DROP TABLE child", .rows = &.{  } },
    .{ .sql = "SELECT count(*) FROM sqlite_master", .rows = &.{ "5" } },
};

test "grouped expressions, subqueries, savepoints, cascades and drops give SQLite's rows" {
    const database = try open_database();
    defer database.destroy();
    try database.exec(
        "PRAGMA foreign_keys = ON;" ++
            "CREATE TABLE t(id INTEGER PRIMARY KEY, a TEXT, b INT, c TEXT);" ++
            "INSERT INTO t VALUES (1,'x',10,'p'),(2,'y',20,NULL),(3,'x',30,'r'),(4,'Z',40,'s');" ++
            "CREATE INDEX i_ab ON t(a, b DESC);" ++
            "CREATE UNIQUE INDEX i_c ON t(c) WHERE c IS NOT NULL;" ++
            "CREATE TABLE parent(id INTEGER PRIMARY KEY, k TEXT UNIQUE);" ++
            "CREATE TABLE child(id INTEGER PRIMARY KEY, pk TEXT REFERENCES parent(k) ON UPDATE CASCADE ON DELETE SET NULL);" ++
            "INSERT INTO parent VALUES (1,'a'),(2,'b');" ++
            "INSERT INTO child VALUES (1,'a'),(2,'b'),(3,'a');" ++
            "CREATE TABLE t2(v); INSERT INTO t2 VALUES (1),(3);",
    );
    var failures: usize = 0;
    for (sqlite_cases) |case| {
        expect_rows(database, case.sql, case.rows) catch |err| {
            std.debug.print("{s}: {s}\n", .{ case.sql, @errorName(err) });
            failures += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 0), failures);
}

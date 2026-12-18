
//
// Tests for the SQLite core: values and records, expressions and functions, schema and data
// statements, transactions, pragmas, registered functions and file images, including an
// image Node produced and embedded below as bytes.
//

const std = @import("std");
const core = @import("node-sqlite-core.zig");

const allocator = std.testing.allocator;

//
// Opens an empty database on the testing allocator.
//
pub fn open_database() !*core.Database {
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

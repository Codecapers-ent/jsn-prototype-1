//
// Tests node-sqlite.zig: the constants and limits tables, the errstr texts,
// path reading, the SQL text helpers, the changeset varint and value
// encoding, and the classes over a full runtime: construction, CRUD with
// positional and named parameters, the error codes, user functions and
// aggregates, sessions and applyChangeset, the tag store and the limits
// checks. The SQL engine itself is node-sqlite-core.zig's to test.
//

const std = @import("std");
const array_module = @import("../array.zig");
const bigint_module = @import("../bigint.zig");
const core = @import("node-sqlite-core.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const node_sqlite = @import("node-sqlite.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Calls method `name` of `target` with `arguments`.
//
fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// The fileURLToPath the tests give the module: the pathname of the URL it
// is handed, which is enough for the path reading tests here.
//
fn file_url_to_path_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const url = define.argument(call, 0);
    return node_shared.property(rt, url, "pathname");
}

//
// Makes the shared state the module's classes hold, with the real
// ERR_CONSTRUCT_CALL_REQUIRED from node:internal/errors and the test
// fileURLToPath, and creates the classes in it.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const construct = try node_shared.state_get(
        rt,
        errors_state,
        "ERR_CONSTRUCT_CALL_REQUIRED",
    );
    node_shared.state_set(rt, state, "ERR_CONSTRUCT_CALL_REQUIRED", construct);
    const convert = node_shared.make_plain_function(
        rt,
        file_url_to_path_body,
        "fileURLToPath",
        1,
        state,
    );
    node_shared.state_set(rt, state, "fileURLToPath", convert);
    _ = try node_sqlite.create_sqlite(rt, state);
    return state;
}

//
// Makes a memory database through the Database class in the state.
//
fn make_database(rt: *Runtime, state: Value) !Value {
    const database_class = try node_shared.state_get(rt, state, "Database");
    return function.construct(
        rt,
        database_class,
        &.{text(rt, ":memory:")},
        database_class,
    );
}

//
// Checks the constants table holds node's 45 entries in node's order with
// node's values, and the limits table node's names and defaults.
//
test "the constants and limits tables hold node's entries" {
    //
    // The first, a middle and the last constant are checked with the count,
    // and each limit default with its name.
    //
    try testing.expectEqual(@as(usize, 45), node_sqlite.constants_table.len);
    try testing.expectEqualStrings(
        "SQLITE_CHANGESET_OMIT",
        node_sqlite.constants_table[0].name,
    );
    try testing.expectEqual(@as(i32, 0), node_sqlite.constants_table[0].value);
    try testing.expectEqualStrings("SQLITE_OK", node_sqlite.constants_table[8].name);
    try testing.expectEqualStrings("SQLITE_INSERT", node_sqlite.constants_table[28].name);
    try testing.expectEqual(@as(i32, 18), node_sqlite.constants_table[28].value);
    try testing.expectEqualStrings(
        "SQLITE_RECURSIVE",
        node_sqlite.constants_table[44].name,
    );
    try testing.expectEqual(@as(i32, 33), node_sqlite.constants_table[44].value);
    try testing.expectEqual(@as(usize, 11), node_sqlite.limit_table.len);
    try testing.expectEqualStrings("length", node_sqlite.limit_table[0].name);
    try testing.expectEqual(@as(i32, 1000000000), node_sqlite.limit_table[0].value);
    try testing.expectEqualStrings("column", node_sqlite.limit_table[2].name);
    try testing.expectEqual(@as(i32, 2000), node_sqlite.limit_table[2].value);
    try testing.expectEqualStrings("triggerDepth", node_sqlite.limit_table[10].name);
}

//
// Checks the errstr texts of the primary codes and of an extended code.
//
test "errstr gives the SQLite text of a code" {
    try testing.expectEqualStrings("SQL logic error", node_sqlite.errstr_of(1));
    try testing.expectEqualStrings(
        "attempt to write a readonly database",
        node_sqlite.errstr_of(8),
    );
    try testing.expectEqualStrings(
        "unable to open database file",
        node_sqlite.errstr_of(14),
    );
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(2067));
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(787));
    try testing.expectEqualStrings("file is not a database", node_sqlite.errstr_of(26));
}

//
// Checks the SQL text helpers: a statement is told from comments and
// semicolons, the first keyword is read past comments, and a writing
// statement is told from a reading one.
//
test "the SQL text helpers read statements and keywords" {
    try testing.expect(!node_sqlite.sql_has_statement(""));
    try testing.expect(!node_sqlite.sql_has_statement("  -- note\n /* more */ ; "));
    try testing.expect(node_sqlite.sql_has_statement("SELECT 1"));
    try testing.expectEqualStrings("SELECT", node_sqlite.first_keyword(" -- x\n SELECT 1"));
    try testing.expectEqualStrings("", node_sqlite.first_keyword(" ; "));
    try testing.expect(node_sqlite.sql_writes("INSERT INTO t VALUES (1)"));
    try testing.expect(node_sqlite.sql_writes("SELECT 1; DELETE FROM t"));
    try testing.expect(!node_sqlite.sql_writes("SELECT * FROM t"));
    try testing.expect(!node_sqlite.sql_writes("PRAGMA foreign_keys"));
    try testing.expect(node_sqlite.sql_writes("PRAGMA foreign_keys=ON"));
    const with_delete = "WITH x AS (SELECT 1) DELETE FROM t";
    try testing.expect(node_sqlite.contains_keyword(with_delete, "delete"));
    try testing.expect(!node_sqlite.contains_keyword("SELECT deleted FROM t", "delete"));
}

//
// Checks path text reading: memory, temporary, a file path and a file URI
// with its options.
//
test "path text is read as SQLite reads it" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var memory = try node_sqlite.parse_path_text(rt, ":memory:");
    defer node_sqlite.path_arg_deinit(rt, &memory);
    try testing.expectEqual(node_sqlite.PathKind.memory, memory.kind);
    var temporary = try node_sqlite.parse_path_text(rt, "");
    defer node_sqlite.path_arg_deinit(rt, &temporary);
    try testing.expectEqual(node_sqlite.PathKind.temporary, temporary.kind);
    var file = try node_sqlite.parse_path_text(rt, "data/app.db");
    defer node_sqlite.path_arg_deinit(rt, &file);
    try testing.expectEqual(node_sqlite.PathKind.file, file.kind);
    try testing.expectEqualStrings("data/app.db", file.path);
    try testing.expect(!file.read_only);
    var uri = try node_sqlite.parse_path_text(rt, "file:/tmp/a%20b.db?mode=ro");
    defer node_sqlite.path_arg_deinit(rt, &uri);
    try testing.expectEqualStrings("/tmp/a b.db", uri.path);
    try testing.expect(uri.read_only);
    var uri_memory = try node_sqlite.parse_path_text(rt, "file::memory:?cache=shared");
    defer node_sqlite.path_arg_deinit(rt, &uri_memory);
    try testing.expectEqual(node_sqlite.PathKind.memory, uri_memory.kind);
}

//
// Checks the changeset varint and value encoding against the bytes node
// gives for an insert, and reading them back.
//
test "changeset values encode and read back" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = node_sqlite.allocator_of(rt);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    node_sqlite.append_varint(rt, &out, 300);
    try testing.expectEqualSlices(u8, &.{ 0x82, 0x2c }, out.items);
    out.clearRetainingCapacity();
    node_sqlite.append_changeset_value(rt, &out, .{ .integer = 1 });
    node_sqlite.append_changeset_value(rt, &out, .{ .text = @constCast("hi") });
    node_sqlite.append_changeset_value(rt, &out, .null);
    node_sqlite.append_changeset_value(rt, &out, null);
    try testing.expectEqualSlices(
        u8,
        &.{ 1, 0, 0, 0, 0, 0, 0, 0, 1, 3, 2, 'h', 'i', 5, 0 },
        out.items,
    );
    var reader: node_sqlite.ChangesetReader = .{ .bytes = out.items, .at = 0 };
    var is_undefined = false;
    const integer = node_sqlite.read_changeset_value(rt, &reader, &is_undefined).?;
    try testing.expectEqual(@as(i64, 1), integer.integer);
    const held_text = node_sqlite.read_changeset_value(rt, &reader, &is_undefined).?;
    defer core.value_deinit(gpa, held_text);
    try testing.expectEqualStrings("hi", held_text.text);
    const null_held = node_sqlite.read_changeset_value(rt, &reader, &is_undefined).?;
    try testing.expect(null_held == .null);
    try testing.expect(!is_undefined);
    _ = node_sqlite.read_changeset_value(rt, &reader, &is_undefined).?;
    try testing.expect(is_undefined);
    try testing.expectEqual(out.items.len, reader.at);
}

//
// Checks a BigInt converts to an i64 inside the range and not outside it.
//
test "a BigInt converts to an i64 within the range" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(
        @as(?i64, 42),
        node_sqlite.bigint_to_i64(bigint_module.from_integer(rt, 42)),
    );
    try testing.expectEqual(
        @as(?i64, std.math.minInt(i64)),
        node_sqlite.bigint_to_i64(bigint_module.from_integer(rt, std.math.minInt(i64))),
    );
    const huge = bigint_module.from_text(rt, "18446744073709551616").?;
    try testing.expectEqual(@as(?i64, null), node_sqlite.bigint_to_i64(huge));
}

//
// Checks the classes: names, lengths, enumerable methods in node's order,
// the illegal constructors and the construct-call error.
//
test "the classes have node's names, lengths and methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    try expect_text(rt, try property(rt, database, "name"), "Database");
    try expect_number(try property(rt, database, "length"), 0);
    const prototype = try property(rt, database, "prototype");
    const keys = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "keys",
        &.{prototype},
    );
    try testing.expectEqual(@as(u64, 17), array_module.length_of(keys));
    const first = try object.get_property(rt, keys, object.index_key(0));
    try expect_text(rt, first, "open");
    const prepare = try property(rt, prototype, "prepare");
    try expect_number(try property(rt, prepare, "length"), 0);
    const statement = try node_shared.state_get(rt, state, "Statement");
    const failed = function.construct(rt, statement, &.{}, statement);
    try testing.expectError(error.Thrown, failed);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_ILLEGAL_CONSTRUCTOR");
    const called = function.call(rt, database, undefined_value, &.{text(rt, ":memory:")});
    try testing.expectError(error.Thrown, called);
    const call_thrown = promise.take_exception(rt);
    try expect_text(
        rt,
        try property(rt, call_thrown, "code"),
        "ERR_CONSTRUCT_CALL_REQUIRED",
    );
}

//
// Checks the basic flow: create, insert with positional and named
// parameters, read rows back, columns, and the closed database errors.
//
test "a memory database inserts and reads rows" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, db, "isOpen"),
    );
    try testing.expectEqual(value_module.null_value, try call_method(rt, db, "location", &.{}));
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT)"),
    });
    const insert = try call_method(rt, db, "prepare", &.{
        text(rt, "INSERT INTO t(name) VALUES (?)"),
    });
    const ran = try call_method(rt, insert, "run", &.{text(rt, "alice")});
    try expect_number(try property(rt, ran, "changes"), 1);
    try expect_number(try property(rt, ran, "lastInsertRowid"), 1);
    const named = try call_method(rt, db, "prepare", &.{
        text(rt, "INSERT INTO t(name) VALUES ($name)"),
    });
    const parameters = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        parameters,
        "name",
        text(rt, "bob"),
        property_table.attribute.default_data,
    );
    _ = try call_method(rt, named, "run", &.{parameters});
    const query = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT id, name FROM t ORDER BY id"),
    });
    const rows = try call_method(rt, query, "all", &.{});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(rows));
    const first_row = try object.get_property(rt, rows, object.index_key(0));
    try expect_text(rt, try property(rt, first_row, "name"), "alice");
    const columns = try call_method(rt, query, "columns", &.{});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(columns));
    const first_column = try object.get_property(rt, columns, object.index_key(0));
    try expect_text(rt, try property(rt, first_column, "name"), "id");
    try expect_text(rt, try property(rt, first_column, "table"), "t");
    try expect_text(rt, try property(rt, query, "sourceSQL"), "SELECT id, name FROM t ORDER BY id");
    _ = try call_method(rt, db, "close", &.{});
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, db, "isOpen"),
    );
    const failed = call_method(rt, db, "exec", &.{text(rt, "SELECT 1")});
    try testing.expectError(error.Thrown, failed);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_STATE");
    try expect_text(rt, try property(rt, thrown, "message"), "database is not open");
}

//
// Checks the SQLite error form and the argument validation messages.
//
test "errors carry node's codes and messages" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const failed = call_method(rt, db, "prepare", &.{text(rt, "SELEC 1")});
    try testing.expectError(error.Thrown, failed);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_SQLITE_ERROR");
    try expect_number(try property(rt, thrown, "errcode"), 1);
    try expect_text(rt, try property(rt, thrown, "errstr"), "SQL logic error");
    const empty = call_method(rt, db, "prepare", &.{text(rt, "  ")});
    try testing.expectError(error.Thrown, empty);
    const empty_thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, empty_thrown, "code"), "ERR_INVALID_ARG_VALUE");
    const wrong_type = call_method(rt, db, "prepare", &.{value_module.from_number(42)});
    try testing.expectError(error.Thrown, wrong_type);
    const type_thrown = promise.take_exception(rt);
    try expect_text(
        rt,
        try property(rt, type_thrown, "message"),
        "The \"sql\" argument must be a string.",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks a session changeset against the bytes node gives for one insert,
// and applying it to another database.
//
test "a session changeset matches node's bytes and applies" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b)"),
    });
    const session = try call_method(rt, db, "createSession", &.{});
    _ = try call_method(rt, db, "exec", &.{text(rt, "INSERT INTO t VALUES (1, 'hi')")});
    const changeset = try call_method(rt, session, "changeset", &.{});
    try testing.expect(node_sqlite.is_uint8_array(changeset));
    const bytes = node_sqlite.uint8_bytes(rt, changeset);
    defer node_sqlite.allocator_of(rt).free(bytes);
    try testing.expectEqualSlices(
        u8,
        &.{ 84, 2, 1, 0, 't', 0, 18, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 3, 2, 'h', 'i' },
        bytes,
    );
    const other = try make_database(rt, state);
    _ = try call_method(rt, other, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b)"),
    });
    const applied = try call_method(rt, other, "applyChangeset", &.{changeset});
    try testing.expectEqual(value_module.true_value, applied);
    const query = try call_method(rt, other, "prepare", &.{text(rt, "SELECT b FROM t")});
    const row = try call_method(rt, query, "get", &.{});
    try expect_text(rt, try property(rt, row, "b"), "hi");
    _ = try call_method(rt, session, "close", &.{});
    _ = try call_method(rt, db, "close", &.{});
    _ = try call_method(rt, other, "close", &.{});
}

//
// Checks the limits object: the defaults, a checked assignment and the
// errors a bad assignment gives.
//
test "the limits object checks assignments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const limits = try property(rt, db, "limits");
    try expect_number(try property(rt, limits, "column"), 2000);
    try node_shared.set_property(rt, limits, "column", value_module.from_number(10));
    try expect_number(try property(rt, limits, "column"), 10);
    const failed = node_shared.set_property(
        rt,
        limits,
        "column",
        value_module.from_number(-1),
    );
    try testing.expectError(error.Thrown, failed);
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), "ERR_OUT_OF_RANGE");
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks the pending exception has node's code, and returns it.
//
fn expect_thrown_code(rt: *Runtime, code: []const u8) !Value {
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), code);
    return thrown;
}

//
// Makes a plain object holding one data property per name and value pair.
//
fn make_object(rt: *Runtime, names: []const []const u8, values: []const Value) Value {
    const made = object.create_plain_object(rt);
    for (names, values) |name, value| {
        node_shared.define_data(
            rt,
            made,
            name,
            value,
            property_table.attribute.default_data,
        );
    }
    return made;
}

//
// A user function body doubling its number argument.
//
fn double_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    const value = value_module.to_number_unchecked(define.argument(call, 0));
    return value_module.from_number(value * 2);
}

//
// A user function body throwing a coded error, to check it propagates.
//
fn throw_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return node_sqlite.throw_coded(rt, "RangeError", "ERR_TEST", "kaboom");
}

//
// An aggregate step body adding its value argument to the accumulator.
//
fn step_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    const acc = value_module.to_number_unchecked(define.argument(call, 0));
    const value = value_module.to_number_unchecked(define.argument(call, 1));
    return value_module.from_number(acc + value);
}

//
// An aggregate result body multiplying the accumulator by ten.
//
fn result_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    const acc = value_module.to_number_unchecked(define.argument(call, 0));
    return value_module.from_number(acc * 10);
}

//
// An authorizer body denying every action.
//
fn deny_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

//
// An authorizer body allowing every action.
//
fn allow_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(0);
}

//
// An onConflict body answering omit.
//
fn omit_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(0);
}

//
// A filter body refusing every table.
//
fn refuse_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// Checks the pure helpers: hex digits, percent decoding, parameter
// prefixes, quoted identifiers, authorizer actions and value equality.
//
test "the pure helpers read text and compare values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = node_sqlite.allocator_of(rt);
    try testing.expectEqual(@as(?u8, 15), node_sqlite.hex_digit('f'));
    try testing.expectEqual(@as(?u8, 9), node_sqlite.hex_digit('9'));
    try testing.expectEqual(@as(?u8, null), node_sqlite.hex_digit('z'));
    const decoded = node_sqlite.percent_decode(rt, "a%20b%zz");
    defer gpa.free(decoded);
    try testing.expectEqualStrings("a b%zz", decoded);
    try testing.expectEqualStrings("name", node_sqlite.strip_parameter_prefix("$name"));
    try testing.expectEqualStrings("name", node_sqlite.strip_parameter_prefix("name"));
    const quoted = node_sqlite.quoted_identifier(rt, "a\"b");
    defer gpa.free(quoted);
    try testing.expectEqualStrings("\"a\"\"b\"", quoted);
    const action = node_sqlite.authorizer_action_for("INSERT INTO t VALUES (1)").?;
    try testing.expectEqual(@as(i32, 18), action.action);
    try testing.expectEqualStrings("t", action.first.?);
    try testing.expect(node_sqlite.authorizer_action_for(" ; ") == null);
    try testing.expect(node_sqlite.core_values_equal(.{ .integer = 2 }, .{ .real = 2 }));
    try testing.expect(!node_sqlite.core_values_equal(.null, .{ .integer = 0 }));
}

//
// Checks integer conversion past the safe range gives node's RangeError,
// and readBigInts gives a BigInt.
//
test "integer conversion checks the safe range" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const failed = node_sqlite.integer_to_js(rt, 9007199254740993, false);
    try testing.expectError(error.Thrown, failed);
    _ = try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    const held = try node_sqlite.integer_to_js(rt, 9007199254740993, true);
    try testing.expect(value_module.is_bigint(held));
    try expect_number(try node_sqlite.integer_to_js(rt, 7, false), 7);
}

//
// Checks construction: bad paths and options, open false then open, a
// transaction flag, foreign keys on by default and off by option.
//
test "construction checks paths and options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    const bad_path = function.construct(
        rt,
        database,
        &.{value_module.from_number(42)},
        database,
    );
    try testing.expectError(error.Thrown, bad_path);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const options = make_object(
        rt,
        &.{"readOnly"},
        &.{text(rt, "yes")},
    );
    const bad_option = function.construct(
        rt,
        database,
        &.{ text(rt, ":memory:"), options },
        database,
    );
    try testing.expectError(error.Thrown, bad_option);
    const thrown = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try property(rt, thrown, "message"),
        "The \"options.readOnly\" argument must be a boolean.",
    );
    const closed_options = make_object(
        rt,
        &.{"open"},
        &.{value_module.false_value},
    );
    const db = try function.construct(
        rt,
        database,
        &.{ text(rt, ":memory:"), closed_options },
        database,
    );
    try testing.expectEqual(value_module.false_value, try property(rt, db, "isOpen"));
    _ = try call_method(rt, db, "open", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, db, "isOpen"));
    const again = call_method(rt, db, "open", &.{});
    try testing.expectError(error.Thrown, again);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    _ = try call_method(rt, db, "exec", &.{text(rt, "BEGIN")});
    try testing.expectEqual(value_module.true_value, try property(rt, db, "isTransaction"));
    _ = try call_method(rt, db, "exec", &.{text(rt, "COMMIT")});
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, db, "isTransaction"),
    );
    const pragma = try call_method(rt, db, "prepare", &.{
        text(rt, "PRAGMA foreign_keys"),
    });
    const row = try call_method(rt, pragma, "get", &.{});
    try expect_number(try property(rt, row, "foreign_keys"), 1);
    _ = try call_method(rt, db, "close", &.{});
    const off_options = make_object(
        rt,
        &.{"enableForeignKeyConstraints"},
        &.{value_module.false_value},
    );
    const off_db = try function.construct(
        rt,
        database,
        &.{ text(rt, ":memory:"), off_options },
        database,
    );
    const off_pragma = try call_method(rt, off_db, "prepare", &.{
        text(rt, "PRAGMA foreign_keys"),
    });
    const off_row = try call_method(rt, off_pragma, "get", &.{});
    try expect_number(try property(rt, off_row, "foreign_keys"), 0);
    _ = try call_method(rt, off_db, "close", &.{});
}

//
// Checks statement behaviour: binding types and errors, missing and extra
// parameters, unknown named parameters, the setters, return arrays,
// iterate invalidation, statistics, expanded SQL and finalization.
//
test "statements bind, iterate and finalize" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a, b)")});
    const insert = try call_method(rt, db, "prepare", &.{
        text(rt, "INSERT INTO t VALUES (?, ?)"),
    });
    _ = try call_method(rt, insert, "run", &.{
        value_module.from_number(1),
        text(rt, "one"),
    });
    const missing = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT ? AS x, ? AS y"),
    });
    const missing_row = try call_method(rt, missing, "get", &.{
        value_module.from_number(10),
    });
    try expect_number(try property(rt, missing_row, "x"), 10);
    try testing.expectEqual(
        value_module.null_value,
        try property(rt, missing_row, "y"),
    );
    const extra = call_method(rt, missing, "get", &.{
        value_module.from_number(1),
        value_module.from_number(2),
        value_module.from_number(3),
    });
    try testing.expectError(error.Thrown, extra);
    const extra_thrown = try expect_thrown_code(rt, "ERR_SQLITE_ERROR");
    try expect_number(try property(rt, extra_thrown, "errcode"), 25);
    const named = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT $a AS v"),
    });
    const unknown = make_object(rt, &.{"$b"}, &.{value_module.from_number(1)});
    const unknown_failed = call_method(rt, named, "get", &.{unknown});
    try testing.expectError(error.Thrown, unknown_failed);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    _ = try call_method(rt, named, "setAllowUnknownNamedParameters", &.{
        value_module.true_value,
    });
    const allowed_row = try call_method(rt, named, "get", &.{unknown});
    try testing.expectEqual(
        value_module.null_value,
        try property(rt, allowed_row, "v"),
    );
    const bad_setter = call_method(rt, named, "setReadBigInts", &.{
        text(rt, "yes"),
    });
    try testing.expectError(error.Thrown, bad_setter);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const arrays = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT 1 AS x, 2 AS y"),
    });
    _ = try call_method(rt, arrays, "setReturnArrays", &.{value_module.true_value});
    const array_row = try call_method(rt, arrays, "get", &.{});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(array_row));
    const query = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT a FROM t"),
    });
    const iterator = try call_method(rt, query, "iterate", &.{});
    const first = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(
        value_module.false_value,
        try property(rt, first, "done"),
    );
    _ = try call_method(rt, query, "all", &.{});
    const invalidated = call_method(rt, iterator, "next", &.{});
    try testing.expectError(error.Thrown, invalidated);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    const run_stat = try call_method(rt, query, "stat", &.{text(rt, "run")});
    try testing.expect(value_module.to_number_unchecked(run_stat) > 0);
    _ = try call_method(rt, query, "resetStats", &.{});
    try expect_number(try call_method(rt, query, "stat", &.{text(rt, "run")}), 0);
    const bad_stat = call_method(rt, query, "stat", &.{text(rt, "nope")});
    try testing.expectError(error.Thrown, bad_stat);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_VALUE");
    const expanded = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT ? AS v"),
    });
    _ = try call_method(rt, expanded, "get", &.{text(rt, "hi")});
    try expect_text(
        rt,
        try property(rt, expanded, "expandedSQL"),
        "SELECT 'hi' AS v",
    );
    _ = try call_method(rt, expanded, "close", &.{});
    const finalized = call_method(rt, expanded, "get", &.{});
    try testing.expectError(error.Thrown, finalized);
    const finalized_thrown = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    try expect_text(
        rt,
        try property(rt, finalized_thrown, "message"),
        "statement has been finalized",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks user functions and aggregates: registration validation, calling,
// a thrown callback error, and the aggregate start, step and result.
//
test "user functions and aggregates run" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const double = node_shared.make_plain_function(rt, double_body, "double_it", 1, state);
    _ = try call_method(rt, db, "function", &.{ text(rt, "double_it"), double });
    const query = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT double_it(21) AS v"),
    });
    const row = try call_method(rt, query, "get", &.{});
    try expect_number(try property(rt, row, "v"), 42);
    const bad_name = call_method(rt, db, "function", &.{
        value_module.from_number(1),
        double,
    });
    try testing.expectError(error.Thrown, bad_name);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const bad_fn = call_method(rt, db, "function", &.{
        text(rt, "x"),
        value_module.from_number(1),
    });
    try testing.expectError(error.Thrown, bad_fn);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const thrower = node_shared.make_plain_function(rt, throw_body, "boom", 0, state);
    _ = try call_method(rt, db, "function", &.{ text(rt, "boom"), thrower });
    const boom = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT boom() AS v"),
    });
    const boom_failed = call_method(rt, boom, "get", &.{});
    try testing.expectError(error.Thrown, boom_failed);
    _ = try expect_thrown_code(rt, "ERR_TEST");
    const step = node_shared.make_plain_function(rt, step_body, "step", 2, state);
    const result = node_shared.make_plain_function(rt, result_body, "result", 1, state);
    const aggregate_options = make_object(
        rt,
        &.{ "start", "step", "result" },
        &.{ value_module.from_number(0), step, result },
    );
    _ = try call_method(rt, db, "aggregate", &.{
        text(rt, "total"),
        aggregate_options,
    });
    const total = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT total(a) AS v FROM (SELECT 1 AS a UNION SELECT 2)"),
    });
    const total_row = try call_method(rt, total, "get", &.{});
    try expect_number(try property(rt, total_row, "v"), 30);
    const bad_aggregate = call_method(rt, db, "aggregate", &.{
        text(rt, "bad"),
        make_object(rt, &.{"step"}, &.{step}),
    });
    try testing.expectError(error.Thrown, bad_aggregate);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks the authorizer, extension and module methods: validation,
// denial, and the not-implemented refusals after node's checks.
//
test "authorizer and extension methods check and refuse" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const bad_authorizer = call_method(rt, db, "setAuthorizer", &.{
        value_module.from_number(1),
    });
    try testing.expectError(error.Thrown, bad_authorizer);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const deny = node_shared.make_plain_function(rt, deny_body, "deny", 5, state);
    const set_result = try call_method(rt, db, "setAuthorizer", &.{deny});
    try testing.expectEqual(undefined_value, set_result);
    const denied = call_method(rt, db, "prepare", &.{text(rt, "SELECT 1")});
    try testing.expectError(error.Thrown, denied);
    const denied_thrown = try expect_thrown_code(rt, "ERR_SQLITE_ERROR");
    try expect_number(try property(rt, denied_thrown, "errcode"), 23);
    const allow = node_shared.make_plain_function(rt, allow_body, "allow", 5, state);
    _ = try call_method(rt, db, "setAuthorizer", &.{allow});
    _ = try call_method(rt, db, "prepare", &.{text(rt, "SELECT 1")});
    _ = try call_method(rt, db, "setAuthorizer", &.{value_module.null_value});
    const enable_failed = call_method(rt, db, "enableLoadExtension", &.{
        value_module.true_value,
    });
    try testing.expectError(error.Thrown, enable_failed);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    _ = try call_method(rt, db, "enableLoadExtension", &.{value_module.false_value});
    const load_failed = call_method(rt, db, "loadExtension", &.{text(rt, "x.so")});
    try testing.expectError(error.Thrown, load_failed);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    const defensive = try call_method(rt, db, "enableDefensive", &.{
        value_module.true_value,
    });
    try testing.expectEqual(undefined_value, defensive);
    const module_failed = call_method(rt, db, "createModule", &.{
        text(rt, "mod"),
        make_object(rt, &.{}, &.{}),
    });
    try testing.expectError(error.Thrown, module_failed);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks serialize and deserialize: a round trip, and the argument errors.
//
test "serialize and deserialize round trip" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a)")});
    _ = try call_method(rt, db, "exec", &.{text(rt, "INSERT INTO t VALUES (7)")});
    const image = try call_method(rt, db, "serialize", &.{});
    try testing.expect(node_sqlite.is_uint8_array(image));
    const copy = try make_database(rt, state);
    _ = try call_method(rt, copy, "deserialize", &.{image});
    const query = try call_method(rt, copy, "prepare", &.{text(rt, "SELECT a FROM t")});
    const row = try call_method(rt, query, "get", &.{});
    try expect_number(try property(rt, row, "a"), 7);
    const bad = call_method(rt, copy, "deserialize", &.{text(rt, "nope")});
    try testing.expectError(error.Thrown, bad);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    _ = try call_method(rt, db, "close", &.{});
    _ = try call_method(rt, copy, "close", &.{});
}

//
// Checks sessions beyond one insert: update and delete records, patchset,
// a table filter, conflict answers and the closed session errors.
//
test "sessions record updates and deletes and conflicts answer" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b)"),
    });
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "INSERT INTO t VALUES (1, 'one'), (2, 'two')"),
    });
    const session = try call_method(rt, db, "createSession", &.{});
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "UPDATE t SET b = 'uno' WHERE a = 1"),
    });
    _ = try call_method(rt, db, "exec", &.{text(rt, "DELETE FROM t WHERE a = 2")});
    const changeset = try call_method(rt, session, "changeset", &.{});
    const patchset = try call_method(rt, session, "patchset", &.{});
    try testing.expect(node_sqlite.is_uint8_array(patchset));
    const patch_bytes = node_sqlite.uint8_bytes(rt, patchset);
    defer node_sqlite.allocator_of(rt).free(patch_bytes);
    try testing.expectEqual(@as(u8, 'P'), patch_bytes[0]);
    const target = try make_database(rt, state);
    _ = try call_method(rt, target, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b)"),
    });
    _ = try call_method(rt, target, "exec", &.{
        text(rt, "INSERT INTO t VALUES (1, 'one'), (2, 'two')"),
    });
    const applied = try call_method(rt, target, "applyChangeset", &.{changeset});
    try testing.expectEqual(value_module.true_value, applied);
    const count = try call_method(rt, target, "prepare", &.{
        text(rt, "SELECT count(*) AS c FROM t"),
    });
    try expect_number(
        try property(rt, try call_method(rt, count, "get", &.{}), "c"),
        1,
    );
    const again = try call_method(rt, target, "applyChangeset", &.{changeset});
    try testing.expectEqual(value_module.false_value, again);
    const omit = node_shared.make_plain_function(rt, omit_body, "omit", 1, state);
    const omit_options = make_object(rt, &.{"onConflict"}, &.{omit});
    const omitted = try call_method(rt, target, "applyChangeset", &.{
        changeset,
        omit_options,
    });
    try testing.expectEqual(value_module.true_value, omitted);
    const refuse = node_shared.make_plain_function(rt, refuse_body, "refuse", 1, state);
    const filter_options = make_object(rt, &.{"filter"}, &.{refuse});
    const filtered = try call_method(rt, target, "applyChangeset", &.{
        changeset,
        filter_options,
    });
    try testing.expectEqual(value_module.true_value, filtered);
    const bad_changeset = call_method(rt, target, "applyChangeset", &.{
        text(rt, "nope"),
    });
    try testing.expectError(error.Thrown, bad_changeset);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const close_result = try call_method(rt, session, "close", &.{});
    try testing.expectEqual(undefined_value, close_result);
    const closed_failed = call_method(rt, session, "changeset", &.{});
    try testing.expectError(error.Thrown, closed_failed);
    _ = try expect_thrown_code(rt, "ERR_INVALID_STATE");
    _ = try call_method(rt, db, "close", &.{});
    _ = try call_method(rt, target, "close", &.{});
}

//
// Checks the tag store: capacity validation, the template forms, size and
// clear, and the non-template error.
//
test "the tag store caches and clears" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const bad_capacity = call_method(rt, db, "createTagStore", &.{
        value_module.from_number(0),
    });
    try testing.expectError(error.Thrown, bad_capacity);
    _ = try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    const store = try call_method(rt, db, "createTagStore", &.{
        value_module.from_number(2),
    });
    try expect_number(try property(rt, store, "capacity"), 2);
    try expect_number(try property(rt, store, "size"), 0);
    const parts = array_module.create_array(rt, 2);
    _ = try object.set_property(
        rt,
        parts,
        object.index_key(0),
        text(rt, "SELECT "),
    );
    _ = try object.set_property(
        rt,
        parts,
        object.index_key(1),
        text(rt, " AS v"),
    );
    const row = try call_method(rt, store, "get", &.{
        parts,
        value_module.from_number(42),
    });
    try expect_number(try property(rt, row, "v"), 42);
    try expect_number(try property(rt, store, "size"), 1);
    const bad_template = call_method(rt, store, "get", &.{text(rt, "SELECT 1")});
    try testing.expectError(error.Thrown, bad_template);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const cleared = try call_method(rt, store, "clear", &.{});
    try testing.expectEqual(undefined_value, cleared);
    try expect_number(try property(rt, store, "size"), 0);
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks backup argument validation, which node does synchronously, and
// the constants object and backup length in the state.
//
test "backup validates synchronously and constants are complete" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const backup = try node_shared.state_get(rt, state, "backup");
    try expect_number(try property(rt, backup, "length"), 2);
    const bad_source = function.call(rt, backup, undefined_value, &.{
        value_module.from_number(1),
        text(rt, "x.db"),
    });
    try testing.expectError(error.Thrown, bad_source);
    _ = try expect_thrown_code(rt, "ERR_INVALID_ARG_TYPE");
    const db = try make_database(rt, state);
    const bad_rate = function.call(rt, backup, undefined_value, &.{
        db,
        text(rt, "x.db"),
        make_object(rt, &.{"rate"}, &.{value_module.from_number(0)}),
    });
    try testing.expectError(error.Thrown, bad_rate);
    _ = try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    const constants = try node_shared.state_get(rt, state, "constants");
    try expect_number(try property(rt, constants, "SQLITE_OK"), 0);
    try expect_number(try property(rt, constants, "SQLITE_RECURSIVE"), 33);
    const keys = try node_shared.call_method(
        rt,
        try node_shared.read_global(rt, "Object"),
        "keys",
        &.{constants},
    );
    try testing.expectEqual(@as(u64, 45), array_module.length_of(keys));
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks a file database persists across close and reopen, reports its
// location, and refuses writes when read-only.
//
test "a file database persists and read-only refuses writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    const path = "tmp/node-sqlite-unit.db";
    _ = platform_module.file_unlink(&rt.platform, path);
    defer _ = platform_module.file_unlink(&rt.platform, path);
    const db = try function.construct(rt, database, &.{text(rt, path)}, database);
    const location = try call_method(rt, db, "location", &.{});
    try testing.expect(value_module.is_string(location));
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a)")});
    _ = try call_method(rt, db, "exec", &.{text(rt, "INSERT INTO t VALUES (3)")});
    _ = try call_method(rt, db, "close", &.{});
    const read_options = make_object(
        rt,
        &.{"readOnly"},
        &.{value_module.true_value},
    );
    const reopened = try function.construct(
        rt,
        database,
        &.{ text(rt, path), read_options },
        database,
    );
    const query = try call_method(rt, reopened, "prepare", &.{
        text(rt, "SELECT a FROM t"),
    });
    const row = try call_method(rt, query, "get", &.{});
    try expect_number(try property(rt, row, "a"), 3);
    const write_failed = call_method(rt, reopened, "exec", &.{
        text(rt, "INSERT INTO t VALUES (4)"),
    });
    try testing.expectError(error.Thrown, write_failed);
    const write_thrown = try expect_thrown_code(rt, "ERR_SQLITE_ERROR");
    try expect_number(try property(rt, write_thrown, "errcode"), 8);
    _ = try call_method(rt, reopened, "close", &.{});
}

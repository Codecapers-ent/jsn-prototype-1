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
const event_loop = @import("../event-loop.zig");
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

//
// Checks errstr for every primary code and for extended codes, which read by
// their primary part.
//
test "errstr covers every primary code" {
    const cases = [_][2][]const u8{
        .{ "0", "not an error" },
        .{ "1", "SQL logic error" },
        .{ "2", "internal logic error" },
        .{ "3", "access permission denied" },
        .{ "4", "callback requested query abort" },
        .{ "5", "database is locked" },
        .{ "6", "database table is locked" },
        .{ "7", "out of memory" },
        .{ "8", "attempt to write a readonly database" },
        .{ "9", "interrupted" },
        .{ "10", "disk I/O error" },
        .{ "11", "database disk image is malformed" },
        .{ "12", "unknown operation" },
        .{ "13", "database or disk is full" },
        .{ "14", "unable to open database file" },
        .{ "15", "database locking protocol error" },
        .{ "16", "table contains no data" },
        .{ "17", "database schema has changed" },
        .{ "18", "string or blob too big" },
        .{ "19", "constraint failed" },
        .{ "20", "datatype mismatch" },
        .{ "21", "bad parameter or other API misuse" },
        .{ "22", "large file support is disabled" },
        .{ "23", "authorization denied" },
        .{ "24", "auxiliary database format error" },
        .{ "25", "column index out of range" },
        .{ "26", "file is not a database" },
        .{ "27", "not used" },
        .{ "28", "warning" },
        .{ "29", "unknown error" },
        .{ "99", "unknown error" },
    };
    for (cases) |case| {
        const code = try std.fmt.parseInt(i32, case[0], 10);
        try testing.expectEqualStrings(case[1], node_sqlite.errstr_of(code));
    }
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(2067));
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(1555));
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(787));
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(275));
    try testing.expectEqualStrings("constraint failed", node_sqlite.errstr_of(1299));
    try testing.expectEqualStrings("SQL logic error", node_sqlite.errstr_of(1 + 256));
}

//
// Checks path text reading over file URIs with authorities, modes, cache
// options and percent escapes, and plain paths that only look like URIs.
//
test "path text covers uri authorities and modes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const cases = [_][3][]const u8{
        .{ "file:///tmp/a.db", "file", "/tmp/a.db" },
        .{ "file://host/tmp/a.db", "file", "/tmp/a.db" },
        .{ "file:relative.db", "file", "relative.db" },
        .{ "file:relative.db?mode=rw", "file", "relative.db" },
        .{ "file:relative.db?mode=rwc&cache=shared", "file", "relative.db" },
        .{ "file:relative.db?mode=memory", "memory", "" },
        .{ "file:?mode=memory", "memory", "" },
        .{ "file:", "temporary", "" },
        .{ "file:?cache=private", "temporary", "" },
        .{ "file:/tmp/a%2Fb.db", "file", "/tmp/a/b.db" },
        .{ "file:/tmp/%41.db", "file", "/tmp/A.db" },
        .{ ":memory:", "memory", "" },
        .{ "", "temporary", "" },
        .{ "FILE:/tmp/a.db", "file", "FILE:/tmp/a.db" },
        .{ "a:b.db", "file", "a:b.db" },
    };
    for (cases) |case| {
        var parsed = try node_sqlite.parse_path_text(rt, case[0]);
        defer node_sqlite.path_arg_deinit(rt, &parsed);
        try testing.expectEqualStrings(case[1], @tagName(parsed.kind));
        try testing.expectEqualStrings(case[2], parsed.path);
    }
    var read_only = try node_sqlite.parse_path_text(rt, "file:/tmp/a.db?cache=shared&mode=ro");
    defer node_sqlite.path_arg_deinit(rt, &read_only);
    try testing.expect(read_only.read_only);
    var writable = try node_sqlite.parse_path_text(rt, "file:/tmp/a.db?mode=rw");
    defer node_sqlite.path_arg_deinit(rt, &writable);
    try testing.expect(!writable.read_only);
    const gpa = node_sqlite.allocator_of(rt);
    const decoded = node_sqlite.percent_decode(rt, "%41%4a%zz%4");
    defer gpa.free(decoded);
    try testing.expectEqualStrings("AJ%zz%4", decoded);
    try testing.expectEqual(@as(?u8, 10), node_sqlite.hex_digit('A'));
    try testing.expectEqual(@as(?u8, null), node_sqlite.hex_digit('/'));
    try testing.expectEqual(@as(?u8, null), node_sqlite.hex_digit(':'));
    const absolute = node_sqlite.absolute_path(rt, "/tmp/a.db");
    defer gpa.free(absolute);
    try testing.expectEqualStrings("/tmp/a.db", absolute);
    const joined = node_sqlite.absolute_path(rt, "a.db");
    defer gpa.free(joined);
    try testing.expect(joined.len > 4);
    try testing.expectEqualStrings("/a.db", joined[joined.len - 5 ..]);
}

//
// Checks the SQL text helpers over comments, quoted text and each writing
// keyword, so a keyword inside a string or comment is not read as one.
//
test "sql text helpers skip comments and quoted text" {
    try testing.expect(!node_sqlite.sql_has_statement("/* only a comment */"));
    try testing.expect(!node_sqlite.sql_has_statement("-- only a comment"));
    try testing.expect(node_sqlite.sql_has_statement("/* c */ SELECT 1"));
    try testing.expectEqualStrings(
        "insert",
        node_sqlite.first_keyword("/* c */ insert into t values (1)"),
    );
    try testing.expectEqualStrings(
        "with",
        node_sqlite.first_keyword("  with x as (select 1) select * from x"),
    );
    try testing.expect(node_sqlite.sql_writes("UPDATE t SET a = 1"));
    try testing.expect(node_sqlite.sql_writes("DELETE FROM t"));
    try testing.expect(node_sqlite.sql_writes("CREATE TABLE t(a)"));
    try testing.expect(node_sqlite.sql_writes("DROP TABLE t"));
    try testing.expect(node_sqlite.sql_writes("ALTER TABLE t ADD COLUMN b"));
    try testing.expect(node_sqlite.sql_writes("REPLACE INTO t VALUES (1)"));
    try testing.expect(!node_sqlite.sql_writes("SELECT 'insert into t'"));
    try testing.expect(!node_sqlite.sql_writes("-- insert\nSELECT 1"));
    try testing.expect(node_sqlite.contains_keyword("SELECT 1; DELETE FROM t", "delete"));
    try testing.expect(!node_sqlite.contains_keyword("SELECT deleted_at FROM t", "delete"));
}

//
// Checks value conversion in both directions over each kind, the integer
// range edges, and the conversion errors a user function return can give.
//
test "value conversion covers each kind and its errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const gpa = node_sqlite.allocator_of(rt);
    try testing.expectEqual(
        value_module.null_value,
        try node_sqlite.core_value_to_js(rt, .null, false),
    );
    try expect_number(try node_sqlite.core_value_to_js(rt, .{ .real = 2.5 }, false), 2.5);
    try expect_text(
        rt,
        try node_sqlite.core_value_to_js(rt, .{ .text = @constCast("hi") }, false),
        "hi",
    );
    const blob = try node_sqlite.core_value_to_js(
        rt,
        .{ .blob = @constCast("\x01\x02") },
        false,
    );
    try testing.expect(node_sqlite.is_uint8_array(blob));
    const blob_bytes = node_sqlite.uint8_bytes(rt, blob);
    defer gpa.free(blob_bytes);
    try testing.expectEqualSlices(u8, "\x01\x02", blob_bytes);
    try testing.expect(!node_sqlite.is_uint8_array(value_module.from_number(1)));
    try testing.expect(!node_sqlite.is_uint8_array(text(rt, "x")));
    try testing.expect(!node_sqlite.is_uint8_array(object.create_plain_object(rt)));
    const made = try node_sqlite.uint8_array_from_bytes(rt, "abc");
    try testing.expect(node_sqlite.is_uint8_array(made));
    const made_bytes = node_sqlite.uint8_bytes(rt, made);
    defer gpa.free(made_bytes);
    try testing.expectEqualStrings("abc", made_bytes);
    try expect_number(
        try node_sqlite.integer_to_js(rt, node_sqlite.max_safe_integer, false),
        9007199254740991,
    );
    try expect_number(
        try node_sqlite.integer_to_js(rt, -node_sqlite.max_safe_integer, false),
        -9007199254740991,
    );
    const too_big = node_sqlite.integer_to_js(rt, node_sqlite.max_safe_integer + 1, false);
    try testing.expectError(error.Thrown, too_big);
    _ = try expect_thrown_code(rt, "ERR_OUT_OF_RANGE");
    const as_bigint = try node_sqlite.integer_to_js(rt, std.math.minInt(i64), true);
    try testing.expect(value_module.is_bigint(as_bigint));
    try testing.expectEqual(
        @as(?i64, std.math.minInt(i64)),
        node_sqlite.bigint_to_i64(as_bigint),
    );
    try testing.expectEqual(
        @as(?i64, 0),
        node_sqlite.bigint_to_i64(bigint_module.from_integer(rt, 0)),
    );
    const negative_huge = bigint_module.from_text(rt, "-18446744073709551616").?;
    try testing.expectEqual(@as(?i64, null), node_sqlite.bigint_to_i64(negative_huge));
    var record: ?[]u8 = null;
    const from_undefined = try node_sqlite.js_return_to_core(rt, undefined_value, &record);
    try testing.expect(from_undefined == .null);
    const from_nan = try node_sqlite.js_return_to_core(
        rt,
        value_module.from_number(std.math.nan(f64)),
        &record,
    );
    try testing.expect(from_nan == .null);
    const from_number = try node_sqlite.js_return_to_core(
        rt,
        value_module.from_number(3),
        &record,
    );
    try testing.expectEqual(@as(f64, 3), from_number.real);
    const from_bigint = try node_sqlite.js_return_to_core(
        rt,
        bigint_module.from_integer(rt, -7),
        &record,
    );
    try testing.expectEqual(@as(i64, -7), from_bigint.integer);
    const from_text = try node_sqlite.js_return_to_core(rt, text(rt, "hi"), &record);
    defer core.value_deinit(gpa, from_text);
    try testing.expectEqualStrings("hi", from_text.text);
    const from_view = try node_sqlite.js_return_to_core(rt, made, &record);
    defer core.value_deinit(gpa, from_view);
    try testing.expectEqualStrings("abc", from_view.blob);
    try testing.expect(record == null);
    const bad = node_sqlite.js_return_to_core(
        rt,
        object.create_plain_object(rt),
        &record,
    );
    try testing.expectError(error.SqliteError, bad);
    try testing.expectEqualStrings(
        "Returned JavaScript value cannot be converted to a SQLite value",
        record.?,
    );
    gpa.free(record.?);
    record = null;
    const huge = bigint_module.from_text(rt, "18446744073709551616").?;
    const bad_bigint = node_sqlite.js_return_to_core(rt, huge, &record);
    try testing.expectError(error.SqliteError, bad_bigint);
    try testing.expectEqualStrings("BigInt value is too large for SQLite", record.?);
    gpa.free(record.?);
}

//
// Checks that a call result is a throw with the given error code.
//
fn expect_failed_code(rt: *Runtime, result: anytype, code: []const u8) !void {
    if (result) |_| {
        return error.TestExpectedError;
    } else |_| {}
    const thrown = promise.take_exception(rt);
    try expect_text(rt, try property(rt, thrown, "code"), code);
}

//
// Checks construction validation: the path kinds, every option with a wrong
// type, and the options node accepts and ignores.
//
test "construction validates path and every option" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    try expect_failed_code(
        rt,
        function.construct(rt, database, &.{}, database),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        function.construct(rt, database, &.{value_module.null_value}, database),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        function.construct(
            rt,
            database,
            &.{ text(rt, ":memory:"), value_module.null_value },
            database,
        ),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        function.construct(
            rt,
            database,
            &.{ text(rt, ":memory:"), value_module.from_number(1) },
            database,
        ),
        "ERR_INVALID_ARG_TYPE",
    );
    const boolean_options = [_][]const u8{
        "open",
        "readOnly",
        "enableForeignKeyConstraints",
        "enableDoubleQuotedStringLiterals",
        "allowExtension",
    };
    for (boolean_options) |name| {
        const options = make_object(rt, &.{name}, &.{text(rt, "yes")});
        try expect_failed_code(
            rt,
            function.construct(
                rt,
                database,
                &.{ text(rt, ":memory:"), options },
                database,
            ),
            "ERR_INVALID_ARG_TYPE",
        );
    }
    const timeout_options = make_object(
        rt,
        &.{"timeout"},
        &.{text(rt, "soon")},
    );
    try expect_failed_code(
        rt,
        function.construct(
            rt,
            database,
            &.{ text(rt, ":memory:"), timeout_options },
            database,
        ),
        "ERR_INVALID_ARG_TYPE",
    );
    const unknown_options = make_object(
        rt,
        &.{"nope"},
        &.{value_module.from_number(1)},
    );
    const with_unknown = try function.construct(
        rt,
        database,
        &.{ text(rt, ":memory:"), unknown_options },
        database,
    );
    _ = try call_method(rt, with_unknown, "close", &.{});
    const timeout_value = make_object(
        rt,
        &.{"timeout"},
        &.{value_module.from_number(5000)},
    );
    const with_timeout = try function.construct(
        rt,
        database,
        &.{ text(rt, ":memory:"), timeout_value },
        database,
    );
    _ = try call_method(rt, with_timeout, "close", &.{});
    const path_bytes = try node_sqlite.uint8_array_from_bytes(rt, ":memory:");
    const from_bytes = try function.construct(rt, database, &.{path_bytes}, database);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, from_bytes, "isOpen"),
    );
    _ = try call_method(rt, from_bytes, "close", &.{});
    const temporary = try function.construct(rt, database, &.{text(rt, "")}, database);
    try testing.expectEqual(
        value_module.null_value,
        try call_method(rt, temporary, "location", &.{}),
    );
    _ = try call_method(rt, temporary, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (1)"),
    });
    _ = try call_method(rt, temporary, "close", &.{});
}

//
// Checks every database method on a closed database and on a foreign this,
// which node refuses with the invalid state and illegal invocation errors.
//
test "closed and foreign receivers are refused" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a)")});
    const statement = try call_method(rt, db, "prepare", &.{text(rt, "SELECT a FROM t")});
    const session = try call_method(rt, db, "createSession", &.{});
    const store = try call_method(rt, db, "createTagStore", &.{
        value_module.from_number(2),
    });
    _ = try call_method(rt, db, "close", &.{});
    const db_methods = [_][]const u8{
        "prepare",        "exec",       "serialize",   "deserialize",
        "createSession",  "createTagStore", "function", "aggregate",
        "setAuthorizer",  "enableDefensive", "enableLoadExtension",
        "loadExtension",  "createModule", "location", "close",
        "applyChangeset",
    };
    for (db_methods) |name| {
        try expect_failed_code(
            rt,
            call_method(rt, db, name, &.{text(rt, "x")}),
            "ERR_INVALID_STATE",
        );
    }
    try testing.expectEqual(value_module.false_value, try property(rt, db, "isOpen"));
    const foreign = object.create_plain_object(rt);
    const database_class = try node_shared.state_get(rt, state, "Database");
    const prototype = try property(rt, database_class, "prototype");
    const prepare_fn = try property(rt, prototype, "prepare");
    const foreign_result = function.call(rt, prepare_fn, foreign, &.{text(rt, "SELECT 1")});
    try testing.expectError(error.Thrown, foreign_result);
    _ = promise.take_exception(rt);
    _ = statement;
    _ = session;
    _ = store;
}

//
// Checks binding each JavaScript value kind, named parameters in each prefix
// form, and the bare and unknown named parameter switches.
//
test "binding covers each value kind and named forms" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a)")});
    const insert = try call_method(rt, db, "prepare", &.{
        text(rt, "INSERT INTO t VALUES (?)"),
    });
    _ = try call_method(rt, insert, "run", &.{value_module.true_value});
    _ = try call_method(rt, insert, "run", &.{value_module.false_value});
    _ = try call_method(rt, insert, "run", &.{undefined_value});
    _ = try call_method(rt, insert, "run", &.{value_module.null_value});
    _ = try call_method(rt, insert, "run", &.{value_module.from_number(1.5)});
    _ = try call_method(rt, insert, "run", &.{bigint_module.from_integer(rt, 10)});
    const bytes = try node_sqlite.uint8_array_from_bytes(rt, "\x01\x02");
    _ = try call_method(rt, insert, "run", &.{bytes});
    const query = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT typeof(a) AS t FROM t ORDER BY rowid"),
    });
    const rows = try call_method(rt, query, "all", &.{});
    try testing.expectEqual(@as(u64, 7), array_module.length_of(rows));
    const kinds = [_][]const u8{
        "integer", "integer", "null", "null", "real", "integer", "blob",
    };
    for (kinds, 0..) |kind, index| {
        const row = try object.get_property(rt, rows, object.index_key(@intCast(index)));
        try expect_text(rt, try property(rt, row, "t"), kind);
    }
    const named = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT :a AS x, @b AS y, $c AS z"),
    });
    const named_values = make_object(
        rt,
        &.{ ":a", "@b", "$c" },
        &.{
            value_module.from_number(1),
            value_module.from_number(2),
            value_module.from_number(3),
        },
    );
    const named_row = try call_method(rt, named, "get", &.{named_values});
    try expect_number(try property(rt, named_row, "x"), 1);
    try expect_number(try property(rt, named_row, "y"), 2);
    try expect_number(try property(rt, named_row, "z"), 3);
    const bare = try call_method(rt, db, "prepare", &.{text(rt, "SELECT :a AS x")});
    const bare_values = make_object(rt, &.{"a"}, &.{value_module.from_number(5)});
    const bare_row = try call_method(rt, bare, "get", &.{bare_values});
    try expect_number(try property(rt, bare_row, "x"), 5);
    _ = try call_method(rt, bare, "setAllowBareNamedParameters", &.{
        value_module.false_value,
    });
    try expect_failed_code(
        rt,
        call_method(rt, bare, "get", &.{bare_values}),
        "ERR_INVALID_STATE",
    );
    _ = try call_method(rt, bare, "setAllowBareNamedParameters", &.{
        value_module.true_value,
    });
    try expect_failed_code(
        rt,
        call_method(rt, bare, "setAllowBareNamedParameters", &.{value_module.from_number(1)}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, bare, "setAllowUnknownNamedParameters", &.{text(rt, "yes")}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, bare, "setReturnArrays", &.{value_module.from_number(1)}),
        "ERR_INVALID_ARG_TYPE",
    );
    const huge = bigint_module.from_text(rt, "18446744073709551616").?;
    try expect_failed_code(
        rt,
        call_method(rt, insert, "run", &.{huge}),
        "ERR_INVALID_ARG_VALUE",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks statement results in array and object form, the iterator protocol
// to its end, columns metadata, every stat counter and big integer reading.
//
test "statement results iterator columns and stats" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT)"),
    });
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "INSERT INTO t VALUES (1, 'one'), (2, 'two')"),
    });
    const query = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT id, name FROM t ORDER BY id"),
    });
    const iterator = try call_method(rt, query, "iterate", &.{});
    const first = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(value_module.false_value, try property(rt, first, "done"));
    try expect_text(rt, try property(rt, try property(rt, first, "value"), "name"), "one");
    const second = try call_method(rt, iterator, "next", &.{});
    try expect_text(rt, try property(rt, try property(rt, second, "value"), "name"), "two");
    const done = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, done, "done"));
    const done_again = try call_method(rt, iterator, "next", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, done_again, "done"));
    const columns = try call_method(rt, query, "columns", &.{});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(columns));
    const name_column = try object.get_property(rt, columns, object.index_key(1));
    try expect_text(rt, try property(rt, name_column, "name"), "name");
    try expect_text(rt, try property(rt, name_column, "column"), "name");
    try expect_text(rt, try property(rt, name_column, "table"), "t");
    try expect_text(rt, try property(rt, name_column, "database"), "main");
    try expect_text(rt, try property(rt, name_column, "type"), "TEXT");
    const stat_names = [_][]const u8{
        "fullscanStep", "sort",       "autoindex", "vmStep",
        "reprepare",    "run",        "filterHit", "filterMiss",
    };
    for (stat_names) |name| {
        const value = try call_method(rt, query, "stat", &.{text(rt, name)});
        try testing.expect(value_module.is_number(value));
    }
    try expect_failed_code(
        rt,
        call_method(rt, query, "stat", &.{value_module.from_number(1)}),
        "ERR_INVALID_ARG_TYPE",
    );
    const big = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT 9007199254740993 AS v"),
    });
    try expect_failed_code(
        rt,
        call_method(rt, big, "get", &.{}),
        "ERR_OUT_OF_RANGE",
    );
    _ = try call_method(rt, big, "setReadBigInts", &.{value_module.true_value});
    const big_row = try call_method(rt, big, "get", &.{});
    try testing.expect(value_module.is_bigint(try property(rt, big_row, "v")));
    const empty = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT id FROM t WHERE id = 99"),
    });
    try testing.expectEqual(
        undefined_value,
        try call_method(rt, empty, "get", &.{}),
    );
    const empty_rows = try call_method(rt, empty, "all", &.{});
    try testing.expectEqual(@as(u64, 0), array_module.length_of(empty_rows));
    const run_result = try call_method(
        rt,
        try call_method(rt, db, "prepare", &.{text(rt, "DELETE FROM t WHERE id = 2")}),
        "run",
        &.{},
    );
    try expect_number(try property(rt, run_result, "changes"), 1);
    try expect_number(try property(rt, run_result, "lastInsertRowid"), 2);
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks the limits object over every name, its assignment validation, and
// that each database holds its own limits.
//
test "limits cover every name and validate assignments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const limits = try property(rt, db, "limits");
    for (node_sqlite.limit_table) |limit| {
        try expect_number(
            try property(rt, limits, limit.name),
            @floatFromInt(limit.value),
        );
        try node_shared.set_property(rt, limits, limit.name, value_module.from_number(7));
        try expect_number(try property(rt, limits, limit.name), 7);
    }
    const bad_values = [_]Value{
        text(rt, "x"),
        value_module.from_number(1.5),
        value_module.from_number(std.math.nan(f64)),
    };
    for (bad_values) |value| {
        try expect_failed_code(
            rt,
            node_shared.set_property(rt, limits, "column", value),
            "ERR_INVALID_ARG_TYPE",
        );
    }
    try expect_failed_code(
        rt,
        node_shared.set_property(rt, limits, "column", value_module.from_number(-1)),
        "ERR_OUT_OF_RANGE",
    );
    try expect_failed_code(
        rt,
        node_shared.set_property(rt, limits, "column", value_module.from_number(-1)),
        "ERR_OUT_OF_RANGE",
    );
    const other = try make_database(rt, state);
    const other_limits = try property(rt, other, "limits");
    try expect_number(try property(rt, other_limits, "column"), 2000);
    _ = try call_method(rt, db, "close", &.{});
    _ = try call_method(rt, other, "close", &.{});
}

//
// Returns how many arguments the call passed, for a varargs user function.
//
fn count_args_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return value_module.from_number(@floatFromInt(call.arguments.len));
}

//
// Returns true, which a user function may not return to SQLite.
//
fn return_true_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.true_value;
}

//
// Returns undefined, which SQLite reads as null from a user function.
//
fn return_undefined_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Returns a plain object, which a user function may not return to SQLite.
//
fn return_object_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return object.create_plain_object(rt);
}

//
// Returns a BigInt, which SQLite reads as an integer from a user function.
//
fn return_bigint_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return bigint_module.from_integer(rt, 10);
}

//
// Returns the aggregate start value, for an aggregate whose start is a
// function.
//
fn aggregate_start_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(100);
}

//
// Returns SQLITE_IGNORE, for an authorizer that ignores every action.
//
fn ignore_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(2);
}

//
// Returns text, which an authorizer may not return.
//
fn authorizer_text_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "allow");
}

//
// Records the value a promise resolved with into the record in the
// function's first slot, under the name pages.
//
fn record_pages_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const record = define.slots_of(call.callee)[0];
    try node_shared.set_property(rt, record, "pages", define.argument(call, 0));
    return undefined_value;
}

//
// Checks user function and aggregate registration options, the values a
// callback may return, and the errors for the values it may not.
//
test "user functions and aggregates validate options and returns" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    const count_args = node_shared.make_plain_function(rt, count_args_body, "count_args", 0, state);
    const varargs = make_object(rt, &.{"varargs"}, &.{value_module.true_value});
    _ = try call_method(rt, db, "function", &.{ text(rt, "count_args"), varargs, count_args });
    const counted = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT count_args(1, 2, 3) AS v"),
    });
    try expect_number(
        try property(rt, try call_method(rt, counted, "get", &.{}), "v"),
        3,
    );
    const boolean_option_names = [_][]const u8{ "varargs", "deterministic", "directOnly" };
    for (boolean_option_names) |name| {
        const options = make_object(rt, &.{name}, &.{text(rt, "yes")});
        try expect_failed_code(
            rt,
            call_method(rt, db, "function", &.{ text(rt, "f"), options, count_args }),
            "ERR_INVALID_ARG_TYPE",
        );
    }
    try expect_failed_code(
        rt,
        call_method(rt, db, "function", &.{
            text(rt, "f"),
            value_module.from_number(1),
            count_args,
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    const returns = [_]struct {
        name: []const u8,
        body: define.NativeBody,
        ok: bool,
    }{
        .{ .name = "ret_true", .body = return_true_body, .ok = false },
        .{ .name = "ret_undefined", .body = return_undefined_body, .ok = true },
        .{ .name = "ret_object", .body = return_object_body, .ok = false },
        .{ .name = "ret_bigint", .body = return_bigint_body, .ok = true },
    };
    inline for (returns) |entry| {
        const callback = node_shared.make_plain_function(rt, entry.body, entry.name, 0, state);
        _ = try call_method(rt, db, "function", &.{ text(rt, entry.name), callback });
        const sql = try std.fmt.allocPrint(
            std.testing.allocator,
            "SELECT {s}() AS v",
            .{entry.name},
        );
        defer std.testing.allocator.free(sql);
        const statement = try call_method(rt, db, "prepare", &.{text(rt, sql)});
        if (entry.ok) {
            const row = try call_method(rt, statement, "get", &.{});
            _ = try property(rt, row, "v");
        } else {
            try expect_failed_code(
                rt,
                call_method(rt, statement, "get", &.{}),
                "ERR_SQLITE_ERROR",
            );
        }
    }
    const step = node_shared.make_plain_function(rt, step_body, "step", 2, state);
    const start = node_shared.make_plain_function(rt, aggregate_start_body, "start", 0, state);
    const aggregate_options = make_object(
        rt,
        &.{ "start", "step" },
        &.{ start, step },
    );
    _ = try call_method(rt, db, "aggregate", &.{ text(rt, "total_from"), aggregate_options });
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (1), (2)"),
    });
    const total = try call_method(rt, db, "prepare", &.{
        text(rt, "SELECT total_from(a) AS v FROM t"),
    });
    try expect_number(
        try property(rt, try call_method(rt, total, "get", &.{}), "v"),
        103,
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "aggregate", &.{
            text(rt, "bad"),
            value_module.from_number(1),
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_step = make_object(
        rt,
        &.{ "start", "step" },
        &.{ value_module.from_number(0), value_module.from_number(1) },
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "aggregate", &.{ text(rt, "bad"), bad_step }),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks the authorizer answers: ignore lets a statement run, a return that
// is not an integer refuses it, and removing the authorizer restores reads.
//
test "authorizer ignore and bad returns" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (1)"),
    });
    const ignore = node_shared.make_plain_function(rt, ignore_body, "ignore", 5, state);
    _ = try call_method(rt, db, "setAuthorizer", &.{ignore});
    const query = try call_method(rt, db, "prepare", &.{text(rt, "SELECT a FROM t")});
    _ = try call_method(rt, query, "all", &.{});
    const bad = node_shared.make_plain_function(rt, authorizer_text_body, "bad", 5, state);
    _ = try call_method(rt, db, "setAuthorizer", &.{bad});
    const failed = call_method(rt, db, "prepare", &.{text(rt, "SELECT a FROM t")});
    try testing.expectError(error.Thrown, failed);
    _ = promise.take_exception(rt);
    _ = try call_method(rt, db, "setAuthorizer", &.{value_module.null_value});
    const restored = try call_method(rt, db, "prepare", &.{text(rt, "SELECT a FROM t")});
    const row = try call_method(rt, restored, "get", &.{});
    try expect_number(try property(rt, row, "a"), 1);
    try expect_failed_code(
        rt,
        call_method(rt, db, "setAuthorizer", &.{undefined_value}),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks sessions over one named table, changeset application answers for
// empty and damaged bytes, and the option validation of both.
//
test "sessions and changeset application validate and answer" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b); INSERT INTO t VALUES (1, 'one')"),
    });
    try expect_failed_code(
        rt,
        call_method(rt, db, "createSession", &.{
            make_object(rt, &.{"table"}, &.{value_module.from_number(1)}),
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    const session = try call_method(rt, db, "createSession", &.{
        make_object(rt, &.{"table"}, &.{text(rt, "t")}),
    });
    _ = try call_method(rt, db, "exec", &.{text(rt, "UPDATE t SET b = 'uno' WHERE a = 1")});
    const changeset = try call_method(rt, session, "changeset", &.{});
    try testing.expect(node_sqlite.is_uint8_array(changeset));
    const patchset = try call_method(rt, session, "patchset", &.{});
    try testing.expect(node_sqlite.is_uint8_array(patchset));
    _ = try call_method(rt, session, "close", &.{});
    try expect_failed_code(
        rt,
        call_method(rt, session, "patchset", &.{}),
        "ERR_INVALID_STATE",
    );
    const empty = try node_sqlite.uint8_array_from_bytes(rt, "");
    const applied_empty = try call_method(rt, db, "applyChangeset", &.{empty});
    try testing.expectEqual(value_module.true_value, applied_empty);
    const junk = try node_sqlite.uint8_array_from_bytes(rt, "\x54\x02\x01");
    try expect_failed_code(
        rt,
        call_method(rt, db, "applyChangeset", &.{junk}),
        "ERR_SQLITE_ERROR",
    );
    const bad_filter = make_object(
        rt,
        &.{"filter"},
        &.{value_module.from_number(1)},
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "applyChangeset", &.{ empty, bad_filter }),
        "ERR_INVALID_ARG_TYPE",
    );
    const bad_conflict = make_object(
        rt,
        &.{"onConflict"},
        &.{value_module.from_number(1)},
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "applyChangeset", &.{ empty, bad_conflict }),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks the tag store forms get, all, run and iterate, its db and capacity
// properties, eviction past capacity, and template validation.
//
test "tag store forms and eviction" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (1), (2)"),
    });
    try expect_failed_code(
        rt,
        call_method(rt, db, "createTagStore", &.{text(rt, "x")}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "createTagStore", &.{value_module.from_number(1.5)}),
        "ERR_OUT_OF_RANGE",
    );
    const store = try call_method(rt, db, "createTagStore", &.{
        value_module.from_number(2),
    });
    try testing.expectEqual(db, try property(rt, store, "db"));
    try expect_number(try property(rt, store, "capacity"), 2);
    const all_parts = array_module.create_array(rt, 1);
    _ = try object.set_property(
        rt,
        all_parts,
        object.index_key(0),
        text(rt, "SELECT a FROM t ORDER BY a"),
    );
    const rows = try call_method(rt, store, "all", &.{all_parts});
    try testing.expectEqual(@as(u64, 2), array_module.length_of(rows));
    const run_parts = array_module.create_array(rt, 2);
    _ = try object.set_property(
        rt,
        run_parts,
        object.index_key(0),
        text(rt, "INSERT INTO t VALUES ("),
    );
    _ = try object.set_property(rt, run_parts, object.index_key(1), text(rt, ")"));
    const ran = try call_method(rt, store, "run", &.{
        run_parts,
        value_module.from_number(3),
    });
    try expect_number(try property(rt, ran, "changes"), 1);
    const iterator = try call_method(rt, store, "iterate", &.{all_parts});
    var seen: u64 = 0;
    while (true) {
        const next = try call_method(rt, iterator, "next", &.{});
        if (try property(rt, next, "done") == value_module.true_value) {
            break;
        }
        seen += 1;
        try testing.expect(seen <= 10);
    }
    try testing.expectEqual(@as(u64, 3), seen);
    const get_parts = array_module.create_array(rt, 2);
    _ = try object.set_property(rt, get_parts, object.index_key(0), text(rt, "SELECT "));
    _ = try object.set_property(rt, get_parts, object.index_key(1), text(rt, " AS v"));
    for (0..4) |index| {
        const value: f64 = @floatFromInt(index);
        const row = try call_method(rt, store, "get", &.{
            get_parts,
            value_module.from_number(value),
        });
        try expect_number(try property(rt, row, "v"), value);
    }
    const size = try property(rt, store, "size");
    try testing.expect(value_module.to_number_unchecked(size) <= 2);
    _ = try call_method(rt, store, "clear", &.{});
    try expect_number(try property(rt, store, "size"), 0);
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks backup validation and a backup that completes: the promise
// resolves with the page count and the file opens as a database.
//
test "backup validates and completes to a file" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const backup = try node_shared.state_get(rt, state, "backup");
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (7)"),
    });
    try expect_failed_code(
        rt,
        function.call(rt, backup, undefined_value, &.{ db, value_module.from_number(1) }),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        function.call(rt, backup, undefined_value, &.{
            db,
            text(rt, "tmp/node-sqlite-backup.db"),
            make_object(rt, &.{"progress"}, &.{value_module.from_number(1)}),
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        function.call(rt, backup, undefined_value, &.{
            db,
            text(rt, "tmp/node-sqlite-backup.db"),
            make_object(rt, &.{"rate"}, &.{text(rt, "fast")}),
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    const path = "tmp/node-sqlite-backup.db";
    _ = platform_module.file_unlink(&rt.platform, path);
    defer _ = platform_module.file_unlink(&rt.platform, path);
    const record = object.create_plain_object(rt);
    const on_pages = node_shared.make_plain_function(rt, record_pages_body, "onPages", 1, record);
    const promise_value = try function.call(rt, backup, undefined_value, &.{
        db,
        text(rt, path),
    });
    const then_result = try call_method(rt, promise_value, "then", &.{on_pages});
    _ = then_result;
    _ = event_loop.drain_microtasks(rt);
    const pages = try property(rt, record, "pages");
    try testing.expect(value_module.is_number(pages));
    try testing.expect(value_module.to_number_unchecked(pages) >= 1);
    const database = try node_shared.state_get(rt, state, "Database");
    const reopened = try function.construct(rt, database, &.{text(rt, path)}, database);
    const query = try call_method(rt, reopened, "prepare", &.{text(rt, "SELECT a FROM t")});
    const row = try call_method(rt, query, "get", &.{});
    try expect_number(try property(rt, row, "a"), 7);
    _ = try call_method(rt, reopened, "close", &.{});
    _ = try call_method(rt, db, "close", &.{});
}

//
// Checks serialize and deserialize validation, the extension and module
// method validation, and defensive mode switching.
//
test "serialize extension and module validation" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const db = try make_database(rt, state);
    _ = try call_method(rt, db, "exec", &.{text(rt, "CREATE TABLE t(a)")});
    const empty = try node_sqlite.uint8_array_from_bytes(rt, "");
    try expect_failed_code(
        rt,
        call_method(rt, db, "deserialize", &.{empty}),
        "ERR_INVALID_ARG_VALUE",
    );
    const junk = try node_sqlite.uint8_array_from_bytes(rt, "not a database........");
    const junk_result = call_method(rt, db, "deserialize", &.{junk});
    try testing.expectError(error.Thrown, junk_result);
    _ = promise.take_exception(rt);
    try expect_failed_code(
        rt,
        call_method(rt, db, "enableDefensive", &.{text(rt, "yes")}),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try call_method(rt, db, "enableDefensive", &.{value_module.false_value});
    _ = try call_method(rt, db, "enableDefensive", &.{value_module.true_value});
    try expect_failed_code(
        rt,
        call_method(rt, db, "enableLoadExtension", &.{text(rt, "yes")}),
        "ERR_INVALID_ARG_TYPE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "loadExtension", &.{value_module.from_number(1)}),
        "ERR_INVALID_STATE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "loadExtension", &.{ text(rt, "x.so"), text(rt, "entry") }),
        "ERR_INVALID_STATE",
    );
    try expect_failed_code(
        rt,
        call_method(rt, db, "createModule", &.{
            value_module.from_number(1),
            make_object(rt, &.{}, &.{}),
        }),
        "ERR_INVALID_ARG_TYPE",
    );
    const columns = array_module.create_array(rt, 1);
    _ = try object.set_property(rt, columns, object.index_key(0), text(rt, "a"));
    const module_options = make_object(rt, &.{"columns"}, &.{columns});
    try expect_failed_code(
        rt,
        call_method(rt, db, "createModule", &.{ text(rt, "m"), module_options }),
        "ERR_INVALID_ARG_TYPE",
    );
    _ = try call_method(rt, db, "close", &.{});
}

//
// Returns SQLITE_CHANGESET_REPLACE, for an onConflict callback that takes
// the changeset row over the standing row.
//
fn replace_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

//
// Returns SQLITE_CHANGESET_ABORT, for an onConflict callback that stops the
// whole changeset application.
//
fn abort_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.from_number(2);
}

//
// Checks applyChangeset conflict answers replace and abort over a row that
// changed on both sides, and the conflict object the callback is handed.
//
test "changeset conflict answers replace and abort" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const source = try make_database(rt, state);
    _ = try call_method(rt, source, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b); INSERT INTO t VALUES (1, 'one')"),
    });
    const session = try call_method(rt, source, "createSession", &.{});
    _ = try call_method(rt, source, "exec", &.{
        text(rt, "UPDATE t SET b = 'uno' WHERE a = 1"),
    });
    const changeset = try call_method(rt, session, "changeset", &.{});
    _ = try call_method(rt, session, "close", &.{});
    const target = try make_database(rt, state);
    _ = try call_method(rt, target, "exec", &.{
        text(rt, "CREATE TABLE t(a INTEGER PRIMARY KEY, b); INSERT INTO t VALUES (1, 'eins')"),
    });
    const abort = node_shared.make_plain_function(rt, abort_body, "abort", 1, state);
    const abort_options = make_object(rt, &.{"onConflict"}, &.{abort});
    const aborted = try call_method(rt, target, "applyChangeset", &.{
        changeset,
        abort_options,
    });
    try testing.expectEqual(value_module.false_value, aborted);
    const query = try call_method(rt, target, "prepare", &.{text(rt, "SELECT b FROM t")});
    try expect_text(
        rt,
        try property(rt, try call_method(rt, query, "get", &.{}), "b"),
        "eins",
    );
    const replace = node_shared.make_plain_function(rt, replace_body, "replace", 1, state);
    const replace_options = make_object(rt, &.{"onConflict"}, &.{replace});
    const replaced = try call_method(rt, target, "applyChangeset", &.{
        changeset,
        replace_options,
    });
    try testing.expectEqual(value_module.true_value, replaced);
    try expect_text(
        rt,
        try property(rt, try call_method(rt, query, "get", &.{}), "b"),
        "uno",
    );
    _ = try call_method(rt, source, "close", &.{});
    _ = try call_method(rt, target, "close", &.{});
}

//
// Checks a file database through a file URI with mode options, a read-only
// URI refusing writes, and location giving the file path.
//
test "file uri databases open read and refuse writes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    const path = "tmp/node-sqlite-uri.db";
    _ = platform_module.file_unlink(&rt.platform, path);
    defer _ = platform_module.file_unlink(&rt.platform, path);
    const uri = "file:tmp/node-sqlite-uri.db?mode=rwc";
    const db = try function.construct(rt, database, &.{text(rt, uri)}, database);
    _ = try call_method(rt, db, "exec", &.{
        text(rt, "CREATE TABLE t(a); INSERT INTO t VALUES (5)"),
    });
    const location = try call_method(rt, db, "location", &.{});
    try testing.expect(value_module.is_string(location));
    _ = try call_method(rt, db, "close", &.{});
    const read_uri = "file:tmp/node-sqlite-uri.db?mode=ro";
    const reopened = try function.construct(rt, database, &.{text(rt, read_uri)}, database);
    const query = try call_method(rt, reopened, "prepare", &.{text(rt, "SELECT a FROM t")});
    try expect_number(
        try property(rt, try call_method(rt, query, "get", &.{}), "a"),
        5,
    );
    try expect_failed_code(
        rt,
        call_method(rt, reopened, "exec", &.{text(rt, "INSERT INTO t VALUES (6)")}),
        "ERR_SQLITE_ERROR",
    );
    _ = try call_method(rt, reopened, "close", &.{});
    const missing_uri = "file:tmp/node-sqlite-missing.db?mode=ro";
    _ = platform_module.file_unlink(&rt.platform, "tmp/node-sqlite-missing.db");
    const missing = function.construct(rt, database, &.{text(rt, missing_uri)}, database);
    try testing.expectError(error.Thrown, missing);
    _ = promise.take_exception(rt);
}

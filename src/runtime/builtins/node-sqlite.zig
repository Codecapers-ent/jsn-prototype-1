//
// Implements node:sqlite in Zig: the DatabaseSync, StatementSync and Session
// classes, the constants object and the backup function, following the
// behaviour of node v26.15.0. The SQL engine and the database file format are
// in node-sqlite-core.zig; this file is the JavaScript surface node gives,
// with node's names, lengths, check order and errors, plus the file
// persistence the core leaves to its caller: a file database is read into the
// core on open and its image is written back after a change outside a
// transaction. Sessions are kept here by comparing a snapshot of the tables
// taken when the session starts with the tables when a changeset is asked
// for, and changesets use the SQLite session format. docs/sqlite.md explains
// the design and the places where this layer cannot match node.
//

const std = @import("std");
const array_module = @import("../array.zig");
const bigint_module = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const core = @import("node-sqlite-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const proxy = @import("../proxy.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

const make_record = node_crypto.make_record;
const field = node_crypto.field;
const set_field = node_crypto.set_field;
const field_bool = node_crypto.field_bool;
const set_field_bool = node_crypto.set_field_bool;
const field_number = node_crypto.field_number;
const set_field_number = node_crypto.set_field_number;
const property = node_crypto.property;
const set_property = node_crypto.set_property;
const call_value = node_crypto.call_value;
const is_function = node_crypto.is_function;
const make_closure = node_crypto.make_closure;
const held_of = node_crypto.held_of;
const out_of_memory = node_crypto.out_of_memory;
const text = node_crypto.text;
const text_bytes = node_crypto.text_bytes;

//
// The names node:sqlite exports besides the default export, in the order the
// default export object holds them.
//
pub const export_names = [_][]const u8{
    "Database", "DatabaseSync", "Statement", "StatementSync",
    "Session",  "constants",    "backup",
};

//
// One entry of the constants object: the name node gives it and its value.
//
pub const Constant = struct {
    //
    // The constant's name, such as SQLITE_OK.
    //
    name: []const u8,

    //
    // The constant's value, the SQLite code of that name.
    //
    value: i32,
};

//
// The constants object node:sqlite gives, in node's order: the changeset
// conflict answers, the changeset conflict kinds, the authorizer answers and
// the authorizer action codes.
//
pub const constants_table = [_]Constant{
    .{ .name = "SQLITE_CHANGESET_OMIT", .value = 0 },
    .{ .name = "SQLITE_CHANGESET_REPLACE", .value = 1 },
    .{ .name = "SQLITE_CHANGESET_ABORT", .value = 2 },
    .{ .name = "SQLITE_CHANGESET_DATA", .value = 1 },
    .{ .name = "SQLITE_CHANGESET_NOTFOUND", .value = 2 },
    .{ .name = "SQLITE_CHANGESET_CONFLICT", .value = 3 },
    .{ .name = "SQLITE_CHANGESET_CONSTRAINT", .value = 4 },
    .{ .name = "SQLITE_CHANGESET_FOREIGN_KEY", .value = 5 },
    .{ .name = "SQLITE_OK", .value = 0 },
    .{ .name = "SQLITE_DENY", .value = 1 },
    .{ .name = "SQLITE_IGNORE", .value = 2 },
    .{ .name = "SQLITE_CREATE_INDEX", .value = 1 },
    .{ .name = "SQLITE_CREATE_TABLE", .value = 2 },
    .{ .name = "SQLITE_CREATE_TEMP_INDEX", .value = 3 },
    .{ .name = "SQLITE_CREATE_TEMP_TABLE", .value = 4 },
    .{ .name = "SQLITE_CREATE_TEMP_TRIGGER", .value = 5 },
    .{ .name = "SQLITE_CREATE_TEMP_VIEW", .value = 6 },
    .{ .name = "SQLITE_CREATE_TRIGGER", .value = 7 },
    .{ .name = "SQLITE_CREATE_VIEW", .value = 8 },
    .{ .name = "SQLITE_DELETE", .value = 9 },
    .{ .name = "SQLITE_DROP_INDEX", .value = 10 },
    .{ .name = "SQLITE_DROP_TABLE", .value = 11 },
    .{ .name = "SQLITE_DROP_TEMP_INDEX", .value = 12 },
    .{ .name = "SQLITE_DROP_TEMP_TABLE", .value = 13 },
    .{ .name = "SQLITE_DROP_TEMP_TRIGGER", .value = 14 },
    .{ .name = "SQLITE_DROP_TEMP_VIEW", .value = 15 },
    .{ .name = "SQLITE_DROP_TRIGGER", .value = 16 },
    .{ .name = "SQLITE_DROP_VIEW", .value = 17 },
    .{ .name = "SQLITE_INSERT", .value = 18 },
    .{ .name = "SQLITE_PRAGMA", .value = 19 },
    .{ .name = "SQLITE_READ", .value = 20 },
    .{ .name = "SQLITE_SELECT", .value = 21 },
    .{ .name = "SQLITE_TRANSACTION", .value = 22 },
    .{ .name = "SQLITE_UPDATE", .value = 23 },
    .{ .name = "SQLITE_ATTACH", .value = 24 },
    .{ .name = "SQLITE_DETACH", .value = 25 },
    .{ .name = "SQLITE_ALTER_TABLE", .value = 26 },
    .{ .name = "SQLITE_REINDEX", .value = 27 },
    .{ .name = "SQLITE_ANALYZE", .value = 28 },
    .{ .name = "SQLITE_CREATE_VTABLE", .value = 29 },
    .{ .name = "SQLITE_DROP_VTABLE", .value = 30 },
    .{ .name = "SQLITE_FUNCTION", .value = 31 },
    .{ .name = "SQLITE_SAVEPOINT", .value = 32 },
    .{ .name = "SQLITE_COPY", .value = 0 },
    .{ .name = "SQLITE_RECURSIVE", .value = 33 },
};

//
// The names of the limits a database holds, in node's order, with the value
// each starts at, which is the SQLite default for that limit.
//
pub const limit_table = [_]Constant{
    .{ .name = "length", .value = 1000000000 },
    .{ .name = "sqlLength", .value = 1000000000 },
    .{ .name = "column", .value = 2000 },
    .{ .name = "exprDepth", .value = 1000 },
    .{ .name = "compoundSelect", .value = 500 },
    .{ .name = "vdbeOp", .value = 250000000 },
    .{ .name = "functionArg", .value = 1000 },
    .{ .name = "attach", .value = 10 },
    .{ .name = "likePatternLength", .value = 50000 },
    .{ .name = "variableNumber", .value = 32766 },
    .{ .name = "triggerDepth", .value = 1000 },
};

//
// The statistic names StatementSync.stat takes, in the order of the counters
// a statement holder keeps.
//
pub const stat_names = [_][]const u8{
    "fullscanStep", "sort",       "autoindex", "vmStep",
    "reprepare",    "run",        "filterHit", "filterMiss",
};

//
// Where a database's content lives: in memory alone, in a temporary database
// the program cannot name again, or in the file its path names. The first
// two behave the same here; the kind is kept so location and persistence
// read as node's do.
//
pub const PathKind = enum {
    memory,
    temporary,
    file,
};

//
// The native state of one DatabaseSync instance. The JavaScript values it
// needs, such as the authorizer and the statement holders, are fields of the
// holder record this state is kept beside, so the garbage collector traces
// them; this struct holds only what JavaScript cannot hold.
//
pub const DbNative = struct {
    //
    // The core database while the database is open, and null while it is
    // closed, which is what isOpen reports.
    //
    core_db: ?*core.Database,

    //
    // Where the content lives, from the path the constructor was given.
    //
    path_kind: PathKind,

    //
    // The file path bytes for a file database, owned, and empty otherwise.
    //
    path: []u8,

    //
    // The absolute path location() gives for a file database, owned, and
    // null for a memory or temporary database.
    //
    location: ?[]u8,

    //
    // Whether the database was opened read-only, so writes are refused and
    // the file is never written.
    //
    read_only: bool,

    //
    // Whether foreign key constraints are enforced, from the constructor
    // option, applied to the core each time the database opens.
    //
    foreign_keys: bool,

    //
    // Whether double-quoted string literals were asked for. The core does
    // not offer the choice, so this records the option and docs/sqlite.md
    // records that it has no effect.
    //
    double_quoted_strings: bool,

    //
    // Whether extension loading was allowed at creation, which
    // enableLoadExtension and loadExtension check.
    //
    allow_extension: bool,

    //
    // Whether extension loading is currently enabled.
    //
    extension_enabled: bool,

    //
    // Whether defensive mode is on, as enableDefensive set it. The core has
    // no defensive switch, so this records the setting alone.
    //
    defensive: bool,

    //
    // The busy timeout in milliseconds from the constructor option. One
    // connection over an in-memory image never waits on a lock, so the
    // value is kept and not used.
    //
    timeout: i64,

    //
    // Whether statements of this database start with readBigInts on, from
    // the constructor option.
    //
    read_bigints: bool,

    //
    // The current limit values, in limit_table order. The core does not
    // take limits from this layer, so the values are reported and checked
    // as node's are and do not change what the core accepts.
    //
    limits: [limit_table.len]i64,

    //
    // The contexts of the user functions and aggregates registered on the
    // open core database, freed when it closes.
    //
    function_contexts: std.ArrayList(*FunctionContext),

    //
    // The native state of every statement prepared from this database whose own native state
    // is still held, so releasing the database can finalize them and tell each one it is gone.
    //
    statements: std.ArrayList(*StatementNative),

    //
    // Gives back what the database holds when its native resource is released, which the
    // collector does once the program drops the database: the core statements of its live
    // statements, which are told the database is gone, the user function contexts, the core
    // database and the paths.
    //
    pub fn release_native(self: *DbNative, rt: *Runtime) void {
        const gpa = allocator_of(rt);
        for (self.statements.items) |stmt| {
            if (stmt.core_stmt) |core_stmt| {
                core_stmt.destroy();
                stmt.core_stmt = null;
            }
            stmt.detached = true;
        }
        self.statements.deinit(gpa);
        for (self.function_contexts.items) |context| {
            gpa.destroy(context);
        }
        self.function_contexts.deinit(gpa);
        if (self.core_db) |core_db| {
            core_db.destroy();
            self.core_db = null;
        }
        gpa.free(self.path);
        if (self.location) |location| {
            gpa.free(location);
        }
    }
};

//
// The native state of one StatementSync instance.
//
pub const StatementNative = struct {
    //
    // The core statement, and null once the statement is finalized by its
    // own close or by its database closing.
    //
    core_stmt: ?*core.Statement,

    //
    // The native state of the database the statement was prepared from.
    //
    db: *DbNative,

    //
    // Whether integer values come back as BigInts, as setReadBigInts set it.
    //
    read_bigints: bool,

    //
    // Whether rows come back as arrays, as setReturnArrays set it.
    //
    return_arrays: bool,

    //
    // Whether a named parameter may be given without its prefix, as
    // setAllowBareNamedParameters set it. Node starts with this on.
    //
    allow_bare_named: bool,

    //
    // Whether a named parameter the statement does not hold is ignored, as
    // setAllowUnknownNamedParameters set it.
    //
    allow_unknown_named: bool,

    //
    // A count that rises each time the statement runs, so an iterator from
    // an earlier run can tell it was invalidated.
    //
    generation: u64,

    //
    // The statistic counters stat() reports, in stat_names order. The core
    // keeps no counters, so run, vmStep and fullscanStep count what this
    // layer steps and the rest stay at zero.
    //
    stats: [stat_names.len]i64,

    //
    // Whether the database's native state was released first, which finalized the core
    // statement, so `db` no longer points at anything.
    //
    detached: bool = false,

    //
    // Gives back the core statement when the statement's native resource is released, which the
    // collector does once the program drops the statement, and takes the statement off its
    // database's list, unless the database went first.
    //
    pub fn release_native(self: *StatementNative, rt: *Runtime) void {
        _ = rt;
        if (self.detached) {
            return;
        }
        if (self.core_stmt) |core_stmt| {
            core_stmt.destroy();
            self.core_stmt = null;
        }
        const list = &self.db.statements;
        for (list.items, 0..) |stmt, index| {
            if (stmt == self) {
                _ = list.swapRemove(index);
                break;
            }
        }
    }
};

//
// The native state of one Session instance: the snapshot its changeset is
// worked out from.
//
pub const SessionNative = struct {
    //
    // The native state of the database the session watches.
    //
    db: *DbNative,

    //
    // The one table the session watches, owned, or null for every table.
    //
    table_filter: ?[]u8,

    //
    // Whether the session watches the temporary schema, from the db option.
    //
    temporary: bool,

    //
    // Whether close() has run, after which the session refuses work.
    //
    closed: bool,

    //
    // The tables as they were when the session started.
    //
    snapshot: Snapshot,

    //
    // Gives back the snapshot, unless close already did, and the table filter, when the
    // session's native resource is released, which the collector does once the program drops
    // the session.
    //
    pub fn release_native(self: *SessionNative, rt: *Runtime) void {
        if (!self.closed) {
            snapshot_deinit(rt, &self.snapshot);
            self.closed = true;
        }
        if (self.table_filter) |held| {
            allocator_of(rt).free(held);
            self.table_filter = null;
        }
    }
};

//
// The native state of one SQLTagStore: how many prepared statements it keeps
// at most. The cache itself is a Map in the holder record.
//
pub const TagStoreNative = struct {
    //
    // The native state of the database the store prepares on.
    //
    db: *DbNative,

    //
    // The most statements the cache holds, from createTagStore.
    //
    capacity: u64,
};

//
// The context a user function or aggregate registered with the core carries:
// what its callback needs when the core calls it during a step. The record
// holds the JavaScript callback and the database holder, so both stay alive
// while the core can call.
//
pub const FunctionContext = struct {
    //
    // The runtime the callback runs on.
    //
    rt: *Runtime,

    //
    // The record holding the callback, the database holder and the pending
    // exception a callback threw, under callback, dbHolder and pending.
    //
    record: Value,

    //
    // Whether integer arguments reach the callback as BigInts.
    //
    use_bigint_arguments: bool,

    //
    // The next accumulator identifier an aggregate hands out, so each
    // accumulator value the core carries names one JavaScript value in the
    // record's accumulators array.
    //
    next_accumulator: u64,
};

//
// One column of a table in a session snapshot: its name and its place in the
// primary key, zero when it is not part of the key.
//
pub const SnapshotColumn = struct {
    //
    // The column name, owned.
    //
    name: []u8,

    //
    // The column's one-based place in the primary key, or zero.
    //
    pk_index: u32,
};

//
// One table in a session snapshot: its columns and its rows, each row one
// owned core value per column.
//
pub const SnapshotTable = struct {
    //
    // The table name, owned.
    //
    name: []u8,

    //
    // The table's columns in table order.
    //
    columns: []SnapshotColumn,

    //
    // The table's rows when the snapshot was taken.
    //
    rows: [][]core.Value,
};

//
// A snapshot of the tables a session watches, taken through the core when
// the session starts and again when a changeset is asked for.
//
pub const Snapshot = struct {
    //
    // The tables that hold a primary key, since a session records no change
    // to a table without one, as node's does not.
    //
    tables: []SnapshotTable,
};

//
// Returns the allocator native state is made on, which is the runtime's
// system allocator, the same one the core database is created on so core
// values and this layer's copies share it.
//
pub fn allocator_of(rt: *Runtime) std.mem.Allocator {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    return runtime_state.system_allocator(rt);
}

//
// Makes an error of the kind `kind` names with node's `code` and `message`
// and throws it, as the C++ side of node:sqlite throws its validation
// errors with the message written out in full.
//
pub fn throw_coded(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(kind.len > 0);
    assert(code.len > 0);
    const made = try node_crypto.make_coded_error(rt, kind, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_INVALID_ARG_TYPE error whose message node writes for an
// argument of the wrong kind, such as the sql argument of prepare.
//
pub fn throw_invalid_arg_type(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    return throw_coded(rt, "TypeError", "ERR_INVALID_ARG_TYPE", message);
}

//
// Throws the ERR_INVALID_STATE error with node's message for the state, such
// as a database that is not open.
//
pub fn throw_invalid_state(rt: *Runtime, message: []const u8) Thrown {
    assert(message.len > 0);
    return throw_coded(rt, "Error", "ERR_INVALID_STATE", message);
}

//
// Throws the TypeError a method throws on a `this` its class did not make,
// which node gives without a code.
//
pub fn throw_illegal_invocation(rt: *Runtime) Thrown {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    return errors.throw_type_error(rt, "Illegal invocation");
}

//
// Returns the errstr text SQLite gives the primary result code, which node
// puts on its ERR_SQLITE_ERROR errors beside the code.
//
pub fn errstr_of(code: i32) []const u8 {
    const primary = code & 0xff;
    assert(primary >= 0);
    assert(primary < 128);
    return switch (primary) {
        0 => "not an error",
        1 => "SQL logic error",
        2 => "internal logic error",
        3 => "access permission denied",
        4 => "callback requested query abort",
        5 => "database is locked",
        6 => "database table is locked",
        7 => "out of memory",
        8 => "attempt to write a readonly database",
        9 => "interrupted",
        10 => "disk I/O error",
        11 => "database disk image is malformed",
        12 => "unknown operation",
        13 => "database or disk is full",
        14 => "unable to open database file",
        15 => "database locking protocol error",
        16 => "table contains no data",
        17 => "database schema has changed",
        18 => "string or blob too big",
        19 => "constraint failed",
        20 => "datatype mismatch",
        21 => "bad parameter or other API misuse",
        22 => "large file support is disabled",
        23 => "authorization denied",
        24 => "auxiliary database format error",
        25 => "column index out of range",
        26 => "file is not a database",
        27 => "not used",
        28 => "warning",
        else => "unknown error",
    };
}

//
// Makes the ERR_SQLITE_ERROR error node throws for a core failure, with the
// code, the errstr and the message the core recorded, and returns it without
// throwing, for the backup promise to reject with.
//
pub fn make_sqlite_error(rt: *Runtime, code: i32, message: []const u8) Thrown!Value {
    assert(code != 0);
    assert(message.len > 0);
    const made = try node_crypto.make_coded_error(rt, "Error", "ERR_SQLITE_ERROR", message);
    try set_property(rt, made, "errcode", value_module.from_number(@floatFromInt(code)));
    try set_property(rt, made, "errstr", text(rt, errstr_of(code)));
    assert(value_module.is_object(made));
    return made;
}

//
// Throws the ERR_SQLITE_ERROR for the failure the core database recorded,
// taking its error info so a later failure does not read it again. A core
// failure with no info recorded is reported as a logic error.
//
pub fn throw_core_error(rt: *Runtime, db: *DbNative) Thrown {
    assert(db.core_db != null);
    const core_db = db.core_db.?;
    if (core_db.take_error()) |info| {
        defer allocator_of(rt).free(info.message);
        const made = try make_sqlite_error(rt, info.code, info.message);
        return runtime_state.throw_value(rt, made);
    }
    const made = try make_sqlite_error(rt, 1, "SQL logic error");
    return runtime_state.throw_value(rt, made);
}

//
// Throws the ERR_SQLITE_ERROR with the code and message given, for the
// failures this layer detects itself, such as a write to a read-only
// database or a file that cannot be opened.
//
pub fn throw_sqlite(rt: *Runtime, code: i32, message: []const u8) Thrown {
    assert(code != 0);
    assert(message.len > 0);
    const made = try make_sqlite_error(rt, code, message);
    return runtime_state.throw_value(rt, made);
}

//
// Returns whether `value` is a Uint8Array, a Buffer included, which is the
// byte form the path, deserialize and changeset arguments take. Another
// typed array or a DataView is not one, as node's checks tell them apart.
//
pub fn is_uint8_array(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    if (object_layout.class_of(value) != .typed_array) {
        return false;
    }
    const typed_array = typed_array_object.typed_array_of(value);
    return typed_array_object.element_type_of(typed_array) == .uint8;
}

//
// Returns the bytes a Uint8Array holds, borrowed from the value, which the
// caller copies before JavaScript can run again.
//
pub fn uint8_bytes(rt: *Runtime, value: Value) []const u8 {
    assert(is_uint8_array(value));
    const held = node_crypto.copy_view_bytes(rt, value);
    assert(held != null);
    var bytes = held.?;
    defer bytes.deinit(allocator_of(rt));
    const gpa = allocator_of(rt);
    const copied = gpa.dupe(u8, bytes.items) catch out_of_memory(rt);
    assert(copied.len == bytes.items.len);
    return copied;
}

//
// Makes a Uint8Array holding `bytes`, as serialize, changeset and a blob
// column give, never a Buffer.
//
pub fn uint8_array_from_bytes(rt: *Runtime, bytes: []const u8) Thrown!Value {
    assert(bytes.len <= 0x7fff_ffff);
    const buffer = try node_crypto.array_buffer_from_bytes(rt, bytes);
    const prototype = runtime_state.intrinsic(rt, .uint8_array_prototype);
    const made = typed_array_object.create_typed_array(
        rt,
        prototype,
        .uint8,
        buffer,
        0,
        bytes.len,
        false,
    );
    assert(is_uint8_array(made));
    return made;
}

//
// Returns the i64 a BigInt holds, or null when it is outside the i64 range
// SQLite integers hold.
//
pub fn bigint_to_i64(value: Value) ?i64 {
    assert(value_module.is_bigint(value));
    const number = bigint_module.const_of(value);
    if (number.eqlZero()) {
        return 0;
    }
    if (number.limbs.len != 1) {
        return null;
    }
    const magnitude = number.limbs[0];
    if (number.positive) {
        if (magnitude > std.math.maxInt(i64)) {
            return null;
        }
        return @intCast(magnitude);
    }
    if (magnitude > @as(u64, 1) << 63) {
        return null;
    }
    if (magnitude == @as(u64, 1) << 63) {
        return std.math.minInt(i64);
    }
    const positive: i64 = @intCast(magnitude);
    return -positive;
}

//
// The largest integer magnitude a JavaScript number holds exactly, past
// which node refuses to give an integer column as a number.
//
pub const max_safe_integer: i64 = 9007199254740991;

//
// Converts a core integer to the JavaScript value node gives: a BigInt when
// readBigInts is on, a number when it fits, and a RangeError naming the
// value when it does not.
//
pub fn integer_to_js(rt: *Runtime, integer: i64, read_bigints: bool) Thrown!Value {
    if (read_bigints) {
        return bigint_module.from_integer(rt, integer);
    }
    if (integer > max_safe_integer or integer < -max_safe_integer) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Value is too large to be represented as a ");
        errors.append_text(rt, &message, "JavaScript number: ");
        var digits: [24]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{integer}) catch unreachable;
        errors.append_text(rt, &message, written);
        const made = try node_crypto.make_coded_error(
            rt,
            "RangeError",
            "ERR_OUT_OF_RANGE",
            "Value is too large",
        );
        try set_property(rt, made, "message", node_crypto.message_value(rt, &message));
        return runtime_state.throw_value(rt, made);
    }
    const number: f64 = @floatFromInt(integer);
    assert(@as(i64, @intFromFloat(number)) == integer);
    return value_module.from_number(number);
}

//
// Converts a core value to the JavaScript value node gives for it in a row
// or as a user function argument: null, a number or BigInt, a string, or a
// Uint8Array for a blob.
//
pub fn core_value_to_js(rt: *Runtime, value: core.Value, read_bigints: bool) Thrown!Value {
    switch (value) {
        .null => return null_value,
        .integer => |integer| return integer_to_js(rt, integer, read_bigints),
        .real => |real| {
            assert(!std.math.isNan(real));
            return value_module.from_number(real);
        },
        .text => |bytes| return string.string_from_wtf8(rt, bytes),
        .blob => |bytes| return uint8_array_from_bytes(rt, bytes),
    }
}

//
// Converts a JavaScript value a user function or aggregate returned to a
// core value owned by the caller, as node converts it: undefined and null
// give null, a number a real (NaN gives null), a BigInt an integer, a
// string text and a view a blob. Anything else is the conversion error node
// throws, and a BigInt outside the i64 range is its too-large error. The
// errors are returned as core errors with the message recorded through
// `record`, which the caller reads back, because the core calls this from
// inside a step where a JavaScript throw cannot travel.
//
pub fn js_return_to_core(
    rt: *Runtime,
    value: Value,
    record: *?[]u8,
) core.Error!core.Value {
    const gpa = allocator_of(rt);
    assert(record.* == null);
    if (value == null_value or value == undefined_value) {
        return .null;
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (std.math.isNan(number)) {
            return .null;
        }
        return .{ .real = number };
    }
    if (value_module.is_bigint(value)) {
        if (bigint_to_i64(value)) |integer| {
            return .{ .integer = integer };
        }
        record.* = try gpa.dupe(u8, "BigInt value is too large for SQLite");
        return error.SqliteError;
    }
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(gpa);
        return .{ .text = try gpa.dupe(u8, bytes.items) };
    }
    if (value_module.is_object(value)) {
        if (node_crypto.copy_view_bytes(rt, value)) |held| {
            var bytes = held;
            defer bytes.deinit(gpa);
            return .{ .blob = try gpa.dupe(u8, bytes.items) };
        }
    }
    record.* = try gpa.dupe(
        u8,
        "Returned JavaScript value cannot be converted to a SQLite value",
    );
    return error.SqliteError;
}

//
// Returns the holder record the shared state keeps for `instance` in the
// WeakMap under `map_name`, or throws the illegal invocation TypeError when
// the map holds none, as a method on a foreign `this` does in node.
//
pub fn holder_of_instance(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    instance: Value,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(value_module.is_object(state));
    if (!value_module.is_object(instance)) {
        return throw_illegal_invocation(rt);
    }
    const map = try node_shared.state_get(rt, state, map_name);
    const holder = try node_shared.call_weak_map(rt, map, "get", &.{instance});
    if (!value_module.is_object(holder)) {
        return throw_illegal_invocation(rt);
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// Returns the native state of type `T` a holder record keeps under its
// native field, in a native resource.
//
pub fn native_of_holder(comptime T: type, rt: *Runtime, holder: Value) *T {
    assert(value_module.is_object(holder));
    return node_crypto.native_of(rt, T, holder, "native");
}

//
// Stores the native state `held` in a native resource in a holder record's
// native field. The collector gives it back once the program drops the
// instance, as native-resource.zig explains, and free_native_of_holder
// gives it back sooner.
//
pub fn store_native(rt: *Runtime, holder: Value, comptime T: type, held: T) void {
    assert(value_module.is_object(holder));
    const resource = node_crypto.alloc_native(rt, T, held);
    set_field(rt, holder, "native", resource);
    assert(node_crypto.has_native(rt, T, holder, "native"));
}

//
// Frees the native state of type `T` a holder record keeps and clears the
// field, so a second free is a no-op.
//
pub fn free_native_of_holder(comptime T: type, rt: *Runtime, holder: Value) void {
    assert(value_module.is_object(holder));
    node_crypto.free_native(rt, T, holder, "native");
    assert(!node_crypto.has_native(rt, T, holder, "native"));
}

//
// Returns whether `value` is a URL, told by the href and protocol strings a
// URL holds and URL.canParse accepting the href, as node:fs tells one.
//
pub fn is_url(rt: *Runtime, value: Value) Thrown!bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    const href = try property(rt, value, "href");
    if (!value_module.is_string(href)) {
        return false;
    }
    const protocol = try property(rt, value, "protocol");
    if (!value_module.is_string(protocol)) {
        return false;
    }
    const url_global = node_shared.read_global(rt, "URL") catch {
        _ = promise.take_exception(rt);
        return false;
    };
    const parsed = try node_shared.call_method(rt, url_global, "canParse", &.{href});
    assert(value_module.is_boolean(parsed));
    return parsed == true_value;
}

//
// A path argument read into where the database lives and the file path when
// it is a file, with the read-only setting a file URI can carry. The path
// bytes are owned by the caller.
//
pub const PathArg = struct {
    //
    // Where the database lives.
    //
    kind: PathKind,

    //
    // The file path bytes, owned, empty unless the kind is file.
    //
    path: []u8,

    //
    // Whether a file URI asked for read-only access with mode=ro.
    //
    read_only: bool,
};

//
// Frees a path argument the caller did not hand on.
//
pub fn path_arg_deinit(rt: *Runtime, path_arg: *PathArg) void {
    assert(path_arg.path.len < 1000000);
    allocator_of(rt).free(path_arg.path);
    path_arg.path = &.{};
    assert(path_arg.path.len == 0);
}

//
// Reads a path argument named `name` in node's error messages: a string, a
// Uint8Array of path bytes or a file URL. A string or byte path is read as
// SQLite reads it, so :memory: and the empty string name no file and a
// file: URI names its path and options. A URL goes through fileURLToPath
// and the result is a file path as it stands.
//
pub fn read_path_arg(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!PathArg {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const gpa = allocator_of(rt);
    var message: [128]u8 = undefined;
    const words = std.fmt.bufPrint(
        &message,
        "The \"{s}\" argument must be a string, Uint8Array, or URL without null bytes.",
        .{name},
    ) catch unreachable;
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(gpa);
        if (std.mem.indexOfScalar(u8, bytes.items, 0) != null) {
            return throw_invalid_arg_type(rt, words);
        }
        return parse_path_text(rt, bytes.items);
    }
    if (is_uint8_array(value)) {
        const bytes = uint8_bytes(rt, value);
        defer gpa.free(bytes);
        if (std.mem.indexOfScalar(u8, bytes, 0) != null) {
            return throw_invalid_arg_type(rt, words);
        }
        return parse_path_text(rt, bytes);
    }
    if (try is_url(rt, value)) {
        const convert = try node_shared.state_get(rt, state, "fileURLToPath");
        const converted = try call_value(rt, convert, undefined_value, &.{value});
        assert(value_module.is_string(converted));
        var bytes = text_bytes(rt, converted);
        defer bytes.deinit(gpa);
        const path = gpa.dupe(u8, bytes.items) catch out_of_memory(rt);
        return .{
            .kind = .file,
            .path = path,
            .read_only = false,
        };
    }
    return throw_invalid_arg_type(rt, words);
}

//
// Reads path text as SQLite does: :memory: and the empty string, a file:
// URI with its query options, and any other text as a file path.
//
pub fn parse_path_text(rt: *Runtime, bytes: []const u8) Thrown!PathArg {
    const gpa = allocator_of(rt);
    assert(std.mem.indexOfScalar(u8, bytes, 0) == null);
    if (std.mem.eql(u8, bytes, ":memory:")) {
        return .{
            .kind = .memory,
            .path = gpa.dupe(u8, "") catch out_of_memory(rt),
            .read_only = false,
        };
    }
    if (bytes.len == 0) {
        return .{
            .kind = .temporary,
            .path = gpa.dupe(u8, "") catch out_of_memory(rt),
            .read_only = false,
        };
    }
    if (std.mem.startsWith(u8, bytes, "file:")) {
        return parse_file_uri(rt, bytes[5..]);
    }
    return .{
        .kind = .file,
        .path = gpa.dupe(u8, bytes) catch out_of_memory(rt),
        .read_only = false,
    };
}

//
// Reads the part of a file: URI after the scheme: an optional authority, the
// path with percent escapes decoded, and query options of which mode=ro and
// mode=memory change where the database lives and how it opens.
//
pub fn parse_file_uri(rt: *Runtime, rest: []const u8) Thrown!PathArg {
    const gpa = allocator_of(rt);
    assert(rest.len < 1000000);
    var path_part = rest;
    var query: []const u8 = "";
    if (std.mem.indexOfScalar(u8, rest, '?')) |at| {
        path_part = rest[0..at];
        query = rest[at + 1 ..];
    }
    if (std.mem.startsWith(u8, path_part, "//")) {
        const after = path_part[2..];
        if (std.mem.indexOfScalar(u8, after, '/')) |at| {
            path_part = after[at..];
        } else {
            path_part = "";
        }
    }
    var read_only = false;
    var memory = false;
    var options = std.mem.splitScalar(u8, query, '&');
    while (options.next()) |option| {
        if (std.mem.eql(u8, option, "mode=ro")) {
            read_only = true;
        }
        if (std.mem.eql(u8, option, "mode=memory")) {
            memory = true;
        }
    }
    const decoded = percent_decode(rt, path_part);
    if (memory or std.mem.eql(u8, decoded, ":memory:")) {
        gpa.free(decoded);
        return .{
            .kind = .memory,
            .path = gpa.dupe(u8, "") catch out_of_memory(rt),
            .read_only = read_only,
        };
    }
    if (decoded.len == 0) {
        gpa.free(decoded);
        return .{
            .kind = .temporary,
            .path = gpa.dupe(u8, "") catch out_of_memory(rt),
            .read_only = read_only,
        };
    }
    return .{
        .kind = .file,
        .path = decoded,
        .read_only = read_only,
    };
}

//
// Returns `bytes` with percent escapes decoded, owned by the caller, as a
// file URI path is read. An escape that is not two hex digits is kept as it
// stands.
//
pub fn percent_decode(rt: *Runtime, bytes: []const u8) []u8 {
    const gpa = allocator_of(rt);
    var decoded: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < bytes.len) {
        if (bytes[index] == '%' and index + 2 < bytes.len) {
            const high = hex_digit(bytes[index + 1]);
            const low = hex_digit(bytes[index + 2]);
            if (high != null and low != null) {
                decoded.append(gpa, high.? * 16 + low.?) catch out_of_memory(rt);
                index += 3;
                continue;
            }
        }
        decoded.append(gpa, bytes[index]) catch out_of_memory(rt);
        index += 1;
    }
    const owned = decoded.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len <= bytes.len);
    return owned;
}

//
// Returns the value of a hex digit, or null when the byte is not one.
//
pub fn hex_digit(byte: u8) ?u8 {
    if (byte >= '0' and byte <= '9') {
        return byte - '0';
    }
    if (byte >= 'a' and byte <= 'f') {
        return byte - 'a' + 10;
    }
    if (byte >= 'A' and byte <= 'F') {
        return byte - 'A' + 10;
    }
    return null;
}

//
// Returns the absolute form of a file path, owned by the caller: the path
// itself when it starts at the root, and the current directory joined with
// it otherwise, which is what location() gives.
//
pub fn absolute_path(rt: *Runtime, path: []const u8) []u8 {
    const gpa = allocator_of(rt);
    assert(path.len > 0);
    if (path[0] == '/' or (path.len > 2 and path[1] == ':')) {
        return gpa.dupe(u8, path) catch out_of_memory(rt);
    }
    var buffer: [4096]u8 = undefined;
    const cwd = platform_module.current_directory(&rt.platform, &buffer);
    if (cwd == null) {
        return gpa.dupe(u8, path) catch out_of_memory(rt);
    }
    var joined: std.ArrayList(u8) = .empty;
    joined.appendSlice(gpa, cwd.?) catch out_of_memory(rt);
    if (cwd.?.len == 0 or cwd.?[cwd.?.len - 1] != '/') {
        joined.append(gpa, '/') catch out_of_memory(rt);
    }
    joined.appendSlice(gpa, path) catch out_of_memory(rt);
    const owned = joined.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len > path.len);
    return owned;
}

//
// Reads the whole file at `path` into an owned slice, or returns null when
// the file does not exist. A directory and any other failure give the
// ERR_SQLITE_ERROR node gives for a database it cannot open.
//
pub fn read_database_file(rt: *Runtime, path: []const u8) Thrown!?[]u8 {
    const gpa = allocator_of(rt);
    assert(path.len > 0);
    var stat: platform_module.FileStat = undefined;
    const stat_code = platform_module.file_stat_path(&rt.platform, path, true, &stat);
    if (stat_code != 0) {
        return null;
    }
    if (stat.mode & 0o170000 == 0o040000) {
        return throw_sqlite(rt, 14, "unable to open database file");
    }
    var fd: i64 = 0;
    const flags = platform_module.file_open_read;
    const code = platform_module.file_open(&rt.platform, path, flags, 0o666, &fd);
    if (code != 0) {
        return throw_sqlite(rt, 14, "unable to open database file");
    }
    defer _ = platform_module.file_close(&rt.platform, fd);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    var chunk: [65536]u8 = undefined;
    while (true) {
        var count: u32 = 0;
        const read_code = platform_module.file_read(&rt.platform, fd, &chunk, -1, &count);
        if (read_code != 0) {
            bytes.deinit(gpa);
            return throw_sqlite(rt, 14, "unable to open database file");
        }
        if (count == 0) {
            break;
        }
        bytes.appendSlice(gpa, chunk[0..count]) catch out_of_memory(rt);
        assert(count <= chunk.len);
    }
    const owned = bytes.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len >= 0);
    return owned;
}

//
// Writes `bytes` to the file at `path`, creating or truncating it, and
// returns whether the write succeeded. The image is written in one pass
// over the old file, so a failure part way leaves a partial image, which
// docs/sqlite.md records.
//
pub fn write_database_file(rt: *Runtime, path: []const u8, bytes: []const u8) bool {
    assert(path.len > 0);
    var fd: i64 = 0;
    const flags = platform_module.file_open_write | platform_module.file_open_create |
        platform_module.file_open_truncate;
    const code = platform_module.file_open(&rt.platform, path, flags, 0o666, &fd);
    if (code != 0) {
        return false;
    }
    defer _ = platform_module.file_close(&rt.platform, fd);
    var written: usize = 0;
    while (written < bytes.len) {
        var count: u32 = 0;
        const write_code = platform_module.file_write(
            &rt.platform,
            fd,
            bytes[written..],
            -1,
            &count,
        );
        if (write_code != 0 or count == 0) {
            return false;
        }
        written += count;
        assert(written <= bytes.len);
    }
    return true;
}

//
// Opens the core database for a holder whose native state holds the path
// and options: reads the file image when there is one, creates the file
// when a writable database names a new one, and applies the foreign key
// setting. The holder's function records start empty, as a fresh
// connection's do, and the limits start at their defaults.
//
pub fn open_database(rt: *Runtime, holder: Value) Thrown!void {
    const gpa = allocator_of(rt);
    const db = native_of_holder(DbNative, rt, holder);
    assert(db.core_db == null);
    core.clock_platform = rt.platform;
    const core_db = core.Database.create(gpa) catch out_of_memory(rt);
    errdefer core_db.destroy();
    if (db.path_kind == .file) {
        const image = try read_database_file(rt, db.path);
        if (image) |held| {
            defer gpa.free(held);
            if (held.len > 0) {
                core_db.deserialize(held) catch {
                    db.core_db = core_db;
                    const failure = throw_core_error(rt, db);
                    db.core_db = null;
                    return failure;
                };
            }
        } else {
            if (db.read_only) {
                return throw_sqlite(rt, 14, "unable to open database file");
            }
            if (!write_database_file(rt, db.path, &.{})) {
                return throw_sqlite(rt, 14, "unable to open database file");
            }
        }
    }
    db.core_db = core_db;
    db.extension_enabled = false;
    for (limit_table, 0..) |limit, index| {
        db.limits[index] = limit.value;
    }
    refresh_limits_object(rt, holder);
    set_field(rt, holder, "authorizer", null_value);
    set_field(rt, holder, "functions", node_shared.make_array(rt));
    const pragma = if (db.foreign_keys) "PRAGMA foreign_keys=ON" else "PRAGMA foreign_keys=OFF";
    core_db.exec(pragma) catch {
        const failure = throw_core_error(rt, db);
        db.core_db = null;
        return failure;
    };
    core_db.clear_dirty();
    assert(db.core_db != null);
}

//
// Writes the database image back to its file when the core reports a change
// outside a transaction, which is when node would have the change in the
// file. A read-only database and a memory database are left alone.
//
pub fn persist_if_dirty(rt: *Runtime, holder: Value) Thrown!void {
    const gpa = allocator_of(rt);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return;
    }
    if (db.path_kind != .file or db.read_only) {
        return;
    }
    const core_db = db.core_db.?;
    if (!core_db.is_dirty() or core_db.is_transaction()) {
        return;
    }
    const image = core_db.serialize(gpa) catch {
        return throw_core_error(rt, db);
    };
    defer gpa.free(image);
    if (!write_database_file(rt, db.path, image)) {
        return throw_sqlite(rt, 14, "unable to open database file");
    }
    core_db.clear_dirty();
    assert(!core_db.is_dirty());
}

//
// Returns the holder of the database a method was called on, checking the
// database is open as most methods do before anything else.
//
pub fn open_db_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_instance(rt, state, "dbHolders", call.this);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    assert(db.core_db != null);
    return holder;
}

//
// Returns the holder of the database a method was called on without the
// open check, for isOpen, open and close.
//
pub fn db_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_instance(rt, state, "dbHolders", call.this);
    assert(value_module.is_object(holder));
    return holder;
}

//
// Makes a class as node:sqlite's C++ classes are: a constructor of length
// zero whose prototype property is writable, a prototype holding enumerable
// methods of length zero, and the prototype's constructor. The shared state
// is in the first slot of the constructor and of each method.
//
pub fn create_sqlite_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    comptime methods: []const MethodDef,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const prototype = object.create_plain_object(rt);
    const constructor = function.create_native_function(
        rt,
        define.native_code(body),
        text(rt, name),
        0,
        .{ .constructor = true },
    );
    object.define_property_with_attributes(
        rt,
        constructor,
        runtime_state.name_value(rt, .prototype),
        prototype,
        attribute.writable,
    );
    define.slots_of(constructor)[0] = state;
    inline for (methods) |method| {
        const made = define.create_function(rt, method.body, text(rt, method.name), 0);
        define.slots_of(made)[0] = state;
        object.define_property_with_attributes(
            rt,
            prototype,
            define.key_of(rt, method.name),
            made,
            attribute.writable | attribute.enumerable | attribute.configurable,
        );
    }
    object.define_builtin_property(
        rt,
        prototype,
        runtime_state.name_value(rt, .constructor),
        constructor,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// One method of a node:sqlite class: its name and its body. Every method
// has length zero, as node's native methods do.
//
pub const MethodDef = struct {
    //
    // The method name, such as prepare.
    //
    name: []const u8,

    //
    // The native body the method runs.
    //
    body: define.NativeBody,
};

//
// Defines an own getter on an instance, enumerable and not configurable, as
// isOpen, sourceSQL and the tag store's properties are. The getter holds
// the holder record in its first slot and has no name, as node's do.
//
pub fn define_instance_getter(
    rt: *Runtime,
    instance: Value,
    holder: Value,
    name: []const u8,
    comptime getter: define.NativeBody,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(instance));
    const made = define.create_function(rt, getter, text(rt, ""), 0);
    define.slots_of(made)[0] = holder;
    object.define_accessor_with_attributes(
        rt,
        instance,
        define.key_of(rt, name),
        made,
        undefined_value,
        attribute.enumerable,
    );
    assert(value_module.is_object(made));
}

//
// Makes the limits object of a database: a Proxy over an object holding the
// limit values as writable, enumerable, non-configurable data properties,
// whose set trap checks an assignment to a known limit as node checks it
// and lets any other property be set as an ordinary object would.
//
pub fn make_limits_object(rt: *Runtime, holder: Value) Thrown!Value {
    assert(value_module.is_object(holder));
    const target = object.create_plain_object(rt);
    const db = native_of_holder(DbNative, rt, holder);
    for (limit_table, 0..) |limit, index| {
        const value = value_module.from_number(@floatFromInt(db.limits[index]));
        node_shared.define_data(
            rt,
            target,
            limit.name,
            value,
            attribute.writable | attribute.enumerable,
        );
    }
    set_field(rt, holder, "limitsTarget", target);
    const handler = object.create_plain_object(rt);
    const set_trap = make_closure(rt, limits_set_trap, "set", 4, holder);
    node_shared.define_data(rt, handler, "set", set_trap, attribute.default_data);
    const made = try proxy.create(rt, target, handler);
    assert(value_module.is_object(made));
    return made;
}

//
// Writes the native limit values back into the limits object's target, so a
// reopened database reports the defaults again. The target is reached
// through the holder, where make_limits_object put it beside the proxy.
//
pub fn refresh_limits_object(rt: *Runtime, holder: Value) void {
    assert(value_module.is_object(holder));
    const target = field(rt, holder, "limitsTarget");
    if (!value_module.is_object(target)) {
        return;
    }
    const db = native_of_holder(DbNative, rt, holder);
    for (limit_table, 0..) |limit, index| {
        const value = value_module.from_number(@floatFromInt(db.limits[index]));
        node_shared.define_data(
            rt,
            target,
            limit.name,
            value,
            attribute.writable | attribute.enumerable,
        );
    }
    assert(value_module.is_object(target));
}

//
// The set trap of the limits proxy: an assignment to a known limit is
// checked as node checks it, a non-negative integer within the int32 range
// or Infinity for no change, and the value is kept in the native state and
// on the target. Any other property is set on the target as it stands.
//
pub fn limits_set_trap(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const target = argument(call, 0);
    const key = argument(call, 1);
    const value = argument(call, 2);
    assert(value_module.is_object(holder));
    assert(value_module.is_object(target));
    if (!value_module.is_string(key)) {
        try object.set_property(rt, target, object.key_from_string(rt, key), value);
        return true_value;
    }
    var key_bytes = text_bytes(rt, key);
    defer key_bytes.deinit(allocator_of(rt));
    const db = native_of_holder(DbNative, rt, holder);
    for (limit_table, 0..) |limit, index| {
        if (!std.mem.eql(u8, key_bytes.items, limit.name)) {
            continue;
        }
        if (!value_module.is_number(value)) {
            return throw_invalid_arg_type(
                rt,
                "Limit value must be a non-negative integer or Infinity.",
            );
        }
        const number = value_module.to_number_unchecked(value);
        if (std.math.isInf(number) and number > 0) {
            return true_value;
        }
        if (number < 0 and std.math.isFinite(number) and @floor(number) == number) {
            return throw_coded(
                rt,
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "Limit value must be non-negative.",
            );
        }
        if (@floor(number) != number or number > std.math.maxInt(i32) or
            std.math.isNan(number) or number < 0)
        {
            return throw_invalid_arg_type(
                rt,
                "Limit value must be a non-negative integer or Infinity.",
            );
        }
        db.limits[index] = @intFromFloat(number);
        node_shared.define_data(
            rt,
            target,
            limit.name,
            value,
            attribute.writable | attribute.enumerable,
        );
        assert(db.limits[index] >= 0);
        return true_value;
    }
    try object.set_property(rt, target, object.key_from_string(rt, key), value);
    return true_value;
}

//
// Reads one boolean constructor option: undefined keeps the default, a
// boolean is the value, and anything else is node's type error naming the
// option. The option is read from the options object each time, so a getter
// runs in node's order.
//
pub fn read_boolean_option(
    rt: *Runtime,
    options: Value,
    name: []const u8,
    default: bool,
) Thrown!bool {
    assert(name.len > 0);
    if (options == undefined_value) {
        return default;
    }
    const value = try property(rt, options, name);
    if (value == undefined_value) {
        return default;
    }
    if (!value_module.is_boolean(value)) {
        var message: [128]u8 = undefined;
        const words = std.fmt.bufPrint(
            &message,
            "The \"options.{s}\" argument must be a boolean.",
            .{name},
        ) catch unreachable;
        return throw_invalid_arg_type(rt, words);
    }
    assert(value == true_value or value == false_value);
    return value == true_value;
}

//
// The DatabaseSync constructor: checks the call has new, reads the path and
// then the options in node's order, makes the instance with its isOpen,
// isTransaction and limits getters, and opens the database unless the open
// option is false.
//
pub fn database_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    assert(value_module.is_object(state));
    if (call.new_target == undefined_value) {
        // THROW_ERR_CONSTRUCT_CALL_REQUIRED of src/node_errors.h: a plain TypeError with
        // node's C++ message, then its code.
        return throw_coded(rt, "TypeError", "ERR_CONSTRUCT_CALL_REQUIRED", "Cannot call constructor without `new`");
    }
    var path_arg = try read_path_arg(rt, state, "path", argument(call, 0));
    errdefer path_arg_deinit(rt, &path_arg);
    const options = argument(call, 1);
    if (options != undefined_value and !node_shared.has_object_type(options)) {
        return throw_invalid_arg_type(rt, "The \"options\" argument must be an object.");
    }
    const open_option = try read_boolean_option(rt, options, "open", true);
    const read_only_option = try read_boolean_option(rt, options, "readOnly", false);
    const foreign_keys = try read_boolean_option(
        rt,
        options,
        "enableForeignKeyConstraints",
        true,
    );
    const double_quoted = try read_boolean_option(
        rt,
        options,
        "enableDoubleQuotedStringLiterals",
        false,
    );
    const allow_extension = try read_boolean_option(rt, options, "allowExtension", false);
    var timeout: i64 = 0;
    if (options != undefined_value) {
        const timeout_value = try property(rt, options, "timeout");
        if (timeout_value != undefined_value) {
            if (!value_module.is_number(timeout_value)) {
                return throw_invalid_arg_type(
                    rt,
                    "The \"options.timeout\" argument must be an integer.",
                );
            }
            const number = value_module.to_number_unchecked(timeout_value);
            if (@floor(number) != number or number > std.math.maxInt(i32) or
                number < std.math.minInt(i32) or std.math.isNan(number))
            {
                return throw_invalid_arg_type(
                    rt,
                    "The \"options.timeout\" argument must be an integer.",
                );
            }
            timeout = @intFromFloat(number);
        }
    }
    const read_bigints = try read_boolean_option(rt, options, "readBigInts", false);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    var limits: [limit_table.len]i64 = undefined;
    for (limit_table, 0..) |limit, index| {
        limits[index] = limit.value;
    }
    var location: ?[]u8 = null;
    if (path_arg.kind == .file) {
        location = absolute_path(rt, path_arg.path);
    }
    store_native(rt, holder, DbNative, .{
        .core_db = null,
        .path_kind = path_arg.kind,
        .path = path_arg.path,
        .location = location,
        .read_only = read_only_option or path_arg.read_only,
        .foreign_keys = foreign_keys,
        .double_quoted_strings = double_quoted,
        .allow_extension = allow_extension,
        .extension_enabled = false,
        .defensive = true,
        .timeout = timeout,
        .read_bigints = read_bigints,
        .limits = limits,
        .function_contexts = .empty,
        .statements = .empty,
    });
    path_arg.path = &.{};
    const database_class = try node_shared.state_get(rt, state, "Database");
    const fallback = try property(rt, database_class, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const instance = object.create_object(rt, prototype);
    set_field(rt, holder, "instance", instance);
    set_field(rt, holder, "authorizer", null_value);
    set_field(rt, holder, "functions", node_shared.make_array(rt));
    set_field(rt, holder, "statements", node_shared.make_array(rt));
    set_field(rt, holder, "sessions", node_shared.make_array(rt));
    const limits_object = try make_limits_object(rt, holder);
    set_field(rt, holder, "limits", limits_object);
    define_instance_getter(rt, instance, holder, "isOpen", is_open_getter);
    define_instance_getter(rt, instance, holder, "isTransaction", is_transaction_getter);
    define_instance_getter(rt, instance, holder, "limits", limits_getter);
    const map = try node_shared.state_get(rt, state, "dbHolders");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, holder });
    if (open_option) {
        try open_database(rt, holder);
    }
    assert(value_module.is_object(instance));
    return instance;
}

//
// The isOpen getter: whether the core database stands open. It answers on a
// closed database too, unlike the other getters.
//
pub fn is_open_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const db = native_of_holder(DbNative, rt, holder);
    assert(value_module.is_object(holder));
    if (db.core_db != null) {
        return true_value;
    }
    return false_value;
}

//
// The isTransaction getter: whether a transaction stands open, refusing a
// closed database as node does.
//
pub fn is_transaction_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    assert(db.core_db != null);
    if (db.core_db.?.is_transaction()) {
        return true_value;
    }
    return false_value;
}

//
// The limits getter: the limits object made with the instance, refusing a
// closed database as node does.
//
pub fn limits_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    const limits = field(rt, holder, "limits");
    assert(value_module.is_object(limits));
    return limits;
}

//
// open(): opens a closed database again from its path, and refuses one that
// is already open.
//
pub fn database_open_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db != null) {
        return throw_invalid_state(rt, "database is already open");
    }
    try open_database(rt, holder);
    assert(db.core_db != null);
    return undefined_value;
}

//
// Finalizes every statement a database holder keeps, destroying the core
// statements, as closing the database does in node.
//
pub fn finalize_statements(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const statements = field(rt, holder, "statements");
    const count = try node_shared.array_length(rt, statements);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const stmt_holder = try node_shared.array_at(rt, statements, index);
        if (!value_module.is_object(stmt_holder)) {
            continue;
        }
        if (!node_crypto.has_native(rt, StatementNative, stmt_holder, "native")) {
            continue;
        }
        const stmt = native_of_holder(StatementNative, rt, stmt_holder);
        if (stmt.core_stmt) |core_stmt| {
            core_stmt.destroy();
            stmt.core_stmt = null;
        }
        assert(stmt.core_stmt == null);
    }
}

//
// close(): writes any change still outside a transaction to the file,
// finalizes the statements, frees the user function contexts and the core
// database, and refuses a database that is not open.
//
pub fn database_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    try persist_if_dirty(rt, holder);
    try finalize_statements(rt, holder);
    const gpa = allocator_of(rt);
    for (db.function_contexts.items) |context| {
        gpa.destroy(context);
    }
    db.function_contexts.clearAndFree(gpa);
    db.core_db.?.destroy();
    db.core_db = null;
    assert(db.core_db == null);
    return undefined_value;
}

//
// location(): the absolute file path of a file database, or null for a
// memory or temporary database, refusing a closed database.
//
pub fn database_location_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    assert(db.core_db != null);
    if (db.location) |location| {
        return string.string_from_wtf8(rt, location);
    }
    return null_value;
}

//
// Returns whether SQL text holds a statement: anything but whitespace,
// comments and semicolons. prepare refuses text with none, as node does,
// while exec accepts it.
//
pub fn sql_has_statement(sql: []const u8) bool {
    var index: usize = 0;
    while (index < sql.len) {
        const byte = sql[index];
        if (byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == ';') {
            index += 1;
            continue;
        }
        if (byte == '-' and index + 1 < sql.len and sql[index + 1] == '-') {
            while (index < sql.len and sql[index] != '\n') {
                index += 1;
            }
            continue;
        }
        if (byte == '/' and index + 1 < sql.len and sql[index + 1] == '*') {
            index += 2;
            while (index + 1 < sql.len and !(sql[index] == '*' and sql[index + 1] == '/')) {
                index += 1;
            }
            index += 2;
            continue;
        }
        return true;
    }
    assert(index >= sql.len or sql.len == 0);
    return false;
}

//
// Reads a sql argument: a string, whose bytes the caller frees, or node's
// type error naming the sql argument.
//
pub fn read_sql_argument(rt: *Runtime, value: Value) Thrown!std.ArrayList(u8) {
    if (!value_module.is_string(value)) {
        return throw_invalid_arg_type(rt, "The \"sql\" argument must be a string.");
    }
    const bytes = text_bytes(rt, value);
    assert(bytes.items.len >= 0);
    return bytes;
}

//
// prepare(sql): makes a StatementSync from the first statement in the text,
// checking the authorizer against it before the statement is handed out.
//
pub fn database_prepare_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    var sql = try read_sql_argument(rt, argument(call, 0));
    defer sql.deinit(allocator_of(rt));
    const instance = try prepare_statement(rt, holder, sql.items);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Prepares SQL on a database holder and makes the StatementSync instance
// for it, with its sourceSQL and expandedSQL getters, keeping the holder in
// the database's statement list so close finalizes it.
//
pub fn prepare_statement(rt: *Runtime, holder: Value, sql: []const u8) Thrown!Value {
    const state = field(rt, holder, "state");
    const db = native_of_holder(DbNative, rt, holder);
    assert(db.core_db != null);
    if (!sql_has_statement(sql)) {
        return throw_coded(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "The SQL query contains no statements.",
        );
    }
    const core_stmt = db.core_db.?.prepare(sql) catch {
        return throw_core_error(rt, db);
    };
    errdefer core_stmt.destroy();
    try check_authorizer(rt, holder, sql, core_stmt);
    const stmt_holder = make_record(rt);
    set_field(rt, stmt_holder, "state", state);
    set_field(rt, stmt_holder, "dbHolder", holder);
    store_native(rt, stmt_holder, StatementNative, .{
        .core_stmt = core_stmt,
        .db = db,
        .read_bigints = db.read_bigints,
        .return_arrays = false,
        .allow_bare_named = true,
        .allow_unknown_named = false,
        .generation = 0,
        .stats = [_]i64{0} ** stat_names.len,
    });
    db.statements.append(allocator_of(rt), native_of_holder(StatementNative, rt, stmt_holder)) catch out_of_memory(rt);
    const statement_class = try node_shared.state_get(rt, state, "Statement");
    const prototype = try property(rt, statement_class, "prototype");
    const instance = object.create_object(rt, prototype);
    set_field(rt, stmt_holder, "instance", instance);
    define_instance_getter(rt, instance, stmt_holder, "sourceSQL", source_sql_getter);
    define_instance_getter(rt, instance, stmt_holder, "expandedSQL", expanded_sql_getter);
    const map = try node_shared.state_get(rt, state, "stmtHolders");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, stmt_holder });
    const statements = field(rt, holder, "statements");
    _ = try node_shared.array_push(rt, statements, stmt_holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// exec(sql): runs every statement in the text, checking the authorizer and
// the read-only setting first, and writes the file image after a change
// outside a transaction.
//
pub fn database_exec_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    var sql = try read_sql_argument(rt, argument(call, 0));
    defer sql.deinit(allocator_of(rt));
    assert(db.core_db != null);
    if (db.read_only and sql_writes(sql.items)) {
        return throw_sqlite(rt, 8, "attempt to write a readonly database");
    }
    try check_authorizer_sql(rt, holder, sql.items);
    db.core_db.?.exec(sql.items) catch {
        return throw_pending_or_core(rt, holder);
    };
    try persist_if_dirty(rt, holder);
    return undefined_value;
}

//
// Throws the exception a user function callback threw during a core call
// when one is pending on a function record, and the core error otherwise,
// so a callback's own error reaches the program unchanged as node's does.
//
pub fn throw_pending_or_core(rt: *Runtime, holder: Value) Thrown {
    assert(value_module.is_object(holder));
    const functions = field(rt, holder, "functions");
    const count = node_shared.array_length(rt, functions) catch 0;
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const record = node_shared.array_at(rt, functions, index) catch continue;
        if (!value_module.is_object(record)) {
            continue;
        }
        const pending_message = field(rt, record, "pendingMessage");
        if (pending_message != undefined_value) {
            set_field(rt, record, "pendingMessage", undefined_value);
            const db = native_of_holder(DbNative, rt, holder);
            if (db.core_db) |core_db| {
                if (core_db.take_error()) |info| {
                    allocator_of(rt).free(info.message);
                }
            }
            var bytes = text_bytes(rt, pending_message);
            defer bytes.deinit(allocator_of(rt));
            return throw_sqlite(rt, 1, bytes.items);
        }
        const pending = field(rt, record, "pending");
        if (pending != undefined_value) {
            set_field(rt, record, "pending", undefined_value);
            const db = native_of_holder(DbNative, rt, holder);
            if (db.core_db) |core_db| {
                if (core_db.take_error()) |info| {
                    allocator_of(rt).free(info.message);
                }
            }
            return runtime_state.throw_value(rt, pending);
        }
    }
    const db = native_of_holder(DbNative, rt, holder);
    return throw_core_error(rt, db);
}

//
// Returns whether SQL text writes, by the first keyword of each statement
// in it, which is how a read-only database refuses exec before running it.
// A pragma counts as a write only when it assigns a value.
//
pub fn sql_writes(sql: []const u8) bool {
    var rest = sql;
    while (rest.len > 0) {
        const keyword = first_keyword(rest);
        if (keyword.len == 0) {
            return false;
        }
        const writers = [_][]const u8{
            "insert", "update", "delete", "create", "drop",   "alter",
            "replace", "vacuum", "reindex", "analyze", "attach", "detach",
        };
        for (writers) |writer| {
            if (std.ascii.eqlIgnoreCase(keyword, writer)) {
                return true;
            }
        }
        if (std.ascii.eqlIgnoreCase(keyword, "pragma")) {
            const after = rest[keyword.len..];
            if (std.mem.indexOfScalar(u8, after, '=') != null) {
                const semicolon = std.mem.indexOfScalar(u8, after, ';');
                const equals = std.mem.indexOfScalar(u8, after, '=').?;
                if (semicolon == null or equals < semicolon.?) {
                    return true;
                }
            }
        }
        if (std.ascii.eqlIgnoreCase(keyword, "with")) {
            if (contains_keyword(rest, "insert") or contains_keyword(rest, "update") or
                contains_keyword(rest, "delete"))
            {
                return true;
            }
        }
        const semicolon = std.mem.indexOfScalar(u8, rest, ';');
        if (semicolon == null) {
            return false;
        }
        rest = rest[semicolon.? + 1 ..];
    }
    return false;
}

//
// Returns the first keyword of SQL text, skipping whitespace and comments,
// or an empty slice when the text holds none.
//
pub fn first_keyword(sql: []const u8) []const u8 {
    var index: usize = 0;
    while (index < sql.len) {
        const byte = sql[index];
        if (byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r' or byte == ';') {
            index += 1;
            continue;
        }
        if (byte == '-' and index + 1 < sql.len and sql[index + 1] == '-') {
            while (index < sql.len and sql[index] != '\n') {
                index += 1;
            }
            continue;
        }
        if (byte == '/' and index + 1 < sql.len and sql[index + 1] == '*') {
            index += 2;
            while (index + 1 < sql.len and !(sql[index] == '*' and sql[index + 1] == '/')) {
                index += 1;
            }
            index += 2;
            continue;
        }
        break;
    }
    const start = index;
    while (index < sql.len and std.ascii.isAlphabetic(sql[index])) {
        index += 1;
    }
    assert(index >= start);
    return sql[start..index];
}

//
// Returns whether SQL text holds `keyword` as a word of its own, ignoring
// case, for telling a writing common table expression from a reading one.
//
pub fn contains_keyword(sql: []const u8, keyword: []const u8) bool {
    assert(keyword.len > 0);
    var index: usize = 0;
    while (index + keyword.len <= sql.len) : (index += 1) {
        if (!std.ascii.eqlIgnoreCase(sql[index..][0..keyword.len], keyword)) {
            continue;
        }
        const before_ok = index == 0 or !is_word_byte(sql[index - 1]);
        const after = index + keyword.len;
        const after_ok = after >= sql.len or !is_word_byte(sql[after]);
        if (before_ok and after_ok) {
            return true;
        }
    }
    return false;
}

//
// Returns whether a byte can be part of an SQL word, a letter, a digit, an
// underscore or a dollar sign.
//
pub fn is_word_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '$';
}

//
// Returns the holder of the statement a method was called on, refusing a
// finalized statement as node does.
//
pub fn statement_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_instance(rt, state, "stmtHolders", call.this);
    const stmt = native_of_holder(StatementNative, rt, holder);
    if (stmt.core_stmt == null) {
        return throw_invalid_state(rt, "statement has been finalized");
    }
    assert(stmt.core_stmt != null);
    return holder;
}

//
// The sourceSQL getter: the SQL text the statement was prepared from,
// refusing a finalized statement.
//
pub fn source_sql_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    if (stmt.core_stmt == null) {
        return throw_invalid_state(rt, "statement has been finalized");
    }
    const sql = stmt.core_stmt.?.source_sql();
    assert(sql.len > 0);
    return string.string_from_wtf8(rt, sql);
}

//
// The expandedSQL getter: the SQL text with the bound parameters inlined,
// refusing a finalized statement.
//
pub fn expanded_sql_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    if (stmt.core_stmt == null) {
        return throw_invalid_state(rt, "statement has been finalized");
    }
    const sql = stmt.core_stmt.?.expanded_sql(allocator_of(rt)) catch {
        return throw_core_error(rt, stmt.db);
    };
    defer allocator_of(rt).free(sql);
    assert(sql.len > 0);
    return string.string_from_wtf8(rt, sql);
}

//
// Converts a JavaScript value to the core value binding it gives, as node
// binds: null and undefined give null, a boolean an integer, a number a
// real with NaN as null, a BigInt an integer, a string text and a view a
// blob. A symbol or a function is node's bind type error naming the
// parameter, and a BigInt outside the i64 range its value error.
//
pub fn js_to_bind_value(rt: *Runtime, value: Value, parameter: usize) Thrown!core.Value {
    const gpa = allocator_of(rt);
    assert(parameter >= 1);
    if (value == null_value or value == undefined_value) {
        return .null;
    }
    if (value_module.is_boolean(value)) {
        if (value == true_value) {
            return .{ .integer = 1 };
        }
        return .{ .integer = 0 };
    }
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        if (std.math.isNan(number)) {
            return .null;
        }
        return .{ .real = number };
    }
    if (value_module.is_bigint(value)) {
        if (bigint_to_i64(value)) |integer| {
            return .{ .integer = integer };
        }
        return throw_coded(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "BigInt value is too large to bind.",
        );
    }
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(gpa);
        return .{ .text = gpa.dupe(u8, bytes.items) catch out_of_memory(rt) };
    }
    if (value_module.is_object(value) and !is_function(value)) {
        if (node_crypto.copy_view_bytes(rt, value)) |held| {
            var bytes = held;
            defer bytes.deinit(gpa);
            return .{ .blob = gpa.dupe(u8, bytes.items) catch out_of_memory(rt) };
        }
    }
    var message: [96]u8 = undefined;
    const words = std.fmt.bufPrint(
        &message,
        "Provided value cannot be bound to SQLite parameter {d}.",
        .{parameter},
    ) catch unreachable;
    return throw_invalid_arg_type(rt, words);
}

//
// Returns whether a value binds as a named parameter object: an object that
// is not a view, as node tells a parameter object from a blob. A function
// is not one and fails to bind instead.
//
pub fn is_named_parameter_object(rt: *Runtime, value: Value) bool {
    _ = rt;
    if (!value_module.is_object(value)) {
        return false;
    }
    if (is_function(value)) {
        return false;
    }
    switch (object_layout.class_of(value)) {
        .typed_array, .data_view, .array_buffer => return false,
        else => return true,
    }
}

//
// Returns the parameter index a named parameter key binds, or null when the
// statement holds no such parameter. A key with its prefix matches the
// parameter of that name; a bare key matches when bare names are allowed,
// which node starts with on.
//
pub fn named_parameter_index(
    stmt: *StatementNative,
    key: []const u8,
) ?usize {
    const core_stmt = stmt.core_stmt.?;
    const count = core_stmt.parameter_count();
    const key_bare = strip_parameter_prefix(key);
    var index: usize = 1;
    while (index <= count) : (index += 1) {
        const name = core_stmt.parameter_name(index) orelse continue;
        if (std.mem.eql(u8, name, key)) {
            return index;
        }
        if (stmt.allow_bare_named and std.mem.eql(u8, strip_parameter_prefix(name), key_bare)) {
            if (key.len == key_bare.len or name.len == strip_parameter_prefix(name).len) {
                return index;
            }
            if (std.mem.eql(u8, name, key)) {
                return index;
            }
        }
    }
    return null;
}

//
// Returns a parameter name without its $, : or @ prefix, or the name as it
// stands when it holds none.
//
pub fn strip_parameter_prefix(name: []const u8) []const u8 {
    if (name.len > 1 and (name[0] == '$' or name[0] == ':' or name[0] == '@')) {
        return name[1..];
    }
    assert(name.len >= 0);
    return name;
}

//
// Binds the arguments of a run, get, all or iterate call to a statement:
// positional values in order, and each enumerable own string key of an
// object argument as a named parameter. Parameters no argument reaches
// stay null, as node's do. The statement is reset first, so a call binds
// afresh.
//
pub fn bind_arguments(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!void {
    const stmt = native_of_holder(StatementNative, rt, holder);
    const core_stmt = stmt.core_stmt.?;
    core_stmt.reset();
    core_stmt.clear_bindings();
    var positional: usize = 1;
    for (arguments) |value| {
        if (is_named_parameter_object(rt, value)) {
            try bind_named_object(rt, holder, value);
            continue;
        }
        const bound = try js_to_bind_value(rt, value, positional);
        if (positional > core_stmt.parameter_count()) {
            core.value_deinit(allocator_of(rt), bound);
            return throw_sqlite(rt, 25, "column index out of range");
        }
        core_stmt.bind(positional, bound) catch {
            return throw_core_error(rt, stmt.db);
        };
        positional += 1;
        assert(positional >= 2);
    }
}

//
// Binds each enumerable own string key of a named parameter object to the
// parameter of that name, refusing a key the statement does not hold unless
// unknown named parameters are allowed, as node refuses it.
//
pub fn bind_named_object(rt: *Runtime, holder: Value, value: Value) Thrown!void {
    const stmt = native_of_holder(StatementNative, rt, holder);
    const core_stmt = stmt.core_stmt.?;
    assert(value_module.is_object(value));
    const keys = try object.own_property_keys(rt, value);
    for (object.keys_of(keys)) |key| {
        if (value_module.is_symbol(key)) {
            continue;
        }
        var descriptor: object.PropertyDescriptor = .{};
        const found = try object.get_own_property(rt, value, key, &descriptor);
        if (!found) {
            continue;
        }
        if (descriptor.fields & object.descriptor_field.enumerable == 0) {
            continue;
        }
        const key_value = object.key_to_value(rt, key);
        var key_bytes = text_bytes(rt, key_value);
        defer key_bytes.deinit(allocator_of(rt));
        const index = named_parameter_index(stmt, key_bytes.items);
        if (index == null) {
            if (stmt.allow_unknown_named) {
                continue;
            }
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Unknown named parameter '");
            errors.append_text(rt, &message, key_bytes.items);
            errors.append_text(rt, &message, "'");
            const made = try node_crypto.make_coded_error(
                rt,
                "Error",
                "ERR_INVALID_STATE",
                "Unknown named parameter",
            );
            try set_property(rt, made, "message", node_crypto.message_value(rt, &message));
            return runtime_state.throw_value(rt, made);
        }
        const given = try object.get_property(rt, value, key);
        const bound = try js_to_bind_value(rt, given, index.?);
        core_stmt.bind(index.?, bound) catch {
            return throw_core_error(rt, stmt.db);
        };
        assert(index.? >= 1);
    }
}

//
// Checks a statement may run on its database: a writing statement on a
// read-only database is refused with node's readonly error before it runs.
//
pub fn check_statement_writable(rt: *Runtime, holder: Value) Thrown!void {
    const stmt = native_of_holder(StatementNative, rt, holder);
    assert(stmt.core_stmt != null);
    if (stmt.db.read_only and !stmt.core_stmt.?.is_readonly()) {
        return throw_sqlite(rt, 8, "attempt to write a readonly database");
    }
}

//
// Makes the row object or array a step gives: a null-prototype object keyed
// by column name, a later column of the same name replacing an earlier, or
// an array of the values when returnArrays is on.
//
pub fn row_value(rt: *Runtime, holder: Value) Thrown!Value {
    const stmt = native_of_holder(StatementNative, rt, holder);
    const core_stmt = stmt.core_stmt.?;
    const columns = core_stmt.columns();
    if (stmt.return_arrays) {
        const row = array_module.create_array(rt, columns.len);
        for (columns, 0..) |_, index| {
            const value = try core_value_to_js(
                rt,
                core_stmt.column_value(index),
                stmt.read_bigints,
            );
            array_module.append(rt, row, value);
        }
        assert(array_module.length_of(row) == columns.len);
        return row;
    }
    const row = object.create_object(rt, null_value);
    for (columns, 0..) |column, index| {
        const value = try core_value_to_js(
            rt,
            core_stmt.column_value(index),
            stmt.read_bigints,
        );
        const key = object.key_from_bytes(rt, column.name);
        try object.set_property(rt, row, key, value);
    }
    assert(value_module.is_object(row));
    return row;
}

//
// Steps a statement once and returns whether a row stands ready, throwing
// a callback's pending exception or the core error when the step fails,
// and counting the step in the statistics.
//
pub fn step_statement(rt: *Runtime, holder: Value) Thrown!bool {
    const stmt = native_of_holder(StatementNative, rt, holder);
    const core_stmt = stmt.core_stmt.?;
    const ready = core_stmt.step() catch {
        const db_holder_value = field(rt, holder, "dbHolder");
        return throw_pending_or_core(rt, db_holder_value);
    };
    stmt.stats[3] += 1;
    if (ready) {
        stmt.stats[0] += 1;
    }
    assert(stmt.stats[3] > 0);
    return ready;
}

//
// Starts a statement run: checks it may write, binds the arguments and
// counts the run, which every execution form does first.
//
pub fn begin_statement_run(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!void {
    const stmt = native_of_holder(StatementNative, rt, holder);
    assert(stmt.core_stmt != null);
    try check_statement_writable(rt, holder);
    stmt.generation += 1;
    stmt.stats[5] += 1;
    try bind_arguments(rt, holder, arguments);
}

//
// run(...params): runs the statement to its end and gives the changes and
// lastInsertRowid object node gives, as numbers or BigInts with the
// statement's readBigInts setting.
//
pub fn statement_run_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    return statement_run_with(rt, holder, call.arguments);
}

//
// The run form over a holder and arguments, which the tag store also
// runs over its cached statement.
//
pub fn statement_run_with(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!Value {
    const stmt = native_of_holder(StatementNative, rt, holder);
    try begin_statement_run(rt, holder, arguments);
    while (try step_statement(rt, holder)) {}
    stmt.core_stmt.?.reset();
    const db_holder_value = field(rt, holder, "dbHolder");
    try persist_if_dirty(rt, db_holder_value);
    const result = object.create_plain_object(rt);
    const changes = try integer_to_js(rt, stmt.db.core_db.?.changes(), stmt.read_bigints);
    node_shared.define_data(rt, result, "changes", changes, attribute.default_data);
    const rowid = try integer_to_js(
        rt,
        stmt.db.core_db.?.last_insert_rowid(),
        stmt.read_bigints,
    );
    node_shared.define_data(rt, result, "lastInsertRowid", rowid, attribute.default_data);
    assert(value_module.is_object(result));
    return result;
}

//
// get(...params): runs the statement and gives its first row, or undefined
// when it gives none. The statement is reset, so a later get starts again.
//
pub fn statement_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    return statement_get_with(rt, holder, call.arguments);
}

//
// The get form over a holder and arguments, which the tag store also
// runs over its cached statement.
//
pub fn statement_get_with(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!Value {
    const stmt = native_of_holder(StatementNative, rt, holder);
    try begin_statement_run(rt, holder, arguments);
    const ready = try step_statement(rt, holder);
    if (!ready) {
        stmt.core_stmt.?.reset();
        const db_holder_value = field(rt, holder, "dbHolder");
        try persist_if_dirty(rt, db_holder_value);
        return undefined_value;
    }
    const row = try row_value(rt, holder);
    stmt.core_stmt.?.reset();
    const db_holder_value = field(rt, holder, "dbHolder");
    try persist_if_dirty(rt, db_holder_value);
    assert(value_module.is_object(row));
    return row;
}

//
// all(...params): runs the statement and gives every row in an array.
//
pub fn statement_all_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    return statement_all_with(rt, holder, call.arguments);
}

//
// The all form over a holder and arguments, which the tag store also
// runs over its cached statement.
//
pub fn statement_all_with(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!Value {
    const stmt = native_of_holder(StatementNative, rt, holder);
    try begin_statement_run(rt, holder, arguments);
    const rows = array_module.create_array(rt, 0);
    while (try step_statement(rt, holder)) {
        array_module.append(rt, rows, try row_value(rt, holder));
    }
    stmt.core_stmt.?.reset();
    const db_holder_value = field(rt, holder, "dbHolder");
    try persist_if_dirty(rt, db_holder_value);
    assert(value_module.is_object(rows));
    return rows;
}

//
// iterate(...params): binds the arguments and gives an iterator over the
// rows. A later run of the statement invalidates the iterator, as node's
// does.
//
pub fn statement_iterate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    return statement_iterate_with(rt, holder, call.arguments);
}

//
// The iterate form over a holder and arguments, which the tag store also
// runs over its cached statement.
//
pub fn statement_iterate_with(
    rt: *Runtime,
    holder: Value,
    arguments: []const Value,
) Thrown!Value {
    const stmt = native_of_holder(StatementNative, rt, holder);
    try begin_statement_run(rt, holder, arguments);
    const iterator_holder = make_record(rt);
    set_field(rt, iterator_holder, "stmtHolder", holder);
    set_field_number(rt, iterator_holder, "generation", @floatFromInt(stmt.generation));
    set_field_bool(rt, iterator_holder, "done", false);
    const iterator = object.create_plain_object(rt);
    const next = make_closure(rt, iterator_next_body, "next", 0, iterator_holder);
    node_shared.define_data(rt, iterator, "next", next, attribute.default_data);
    const return_fn = make_closure(rt, iterator_return_body, "return", 1, iterator_holder);
    node_shared.define_data(rt, iterator, "return", return_fn, attribute.default_data);
    const self_fn = make_closure(rt, iterator_self_body, "[Symbol.iterator]", 0, iterator_holder);
    set_field(rt, iterator_holder, "iterator", iterator);
    const symbol_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_property_with_attributes(
        rt,
        iterator,
        symbol_key,
        self_fn,
        attribute.default_data,
    );
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// The iterator's Symbol.iterator: gives the iterator itself.
//
pub fn iterator_self_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const iterator = field(rt, holder, "iterator");
    assert(value_module.is_object(iterator));
    return iterator;
}

//
// Makes an iterator result object with done and value, in that order.
//
pub fn iterator_result(rt: *Runtime, done: bool, value: Value) Value {
    const result = object.create_plain_object(rt);
    var done_value = false_value;
    if (done) {
        done_value = true_value;
    }
    node_shared.define_data(rt, result, "done", done_value, attribute.default_data);
    node_shared.define_data(rt, result, "value", value, attribute.default_data);
    assert(value_module.is_object(result));
    return result;
}

//
// The iterator's next: steps the statement and gives the row, or done at
// the end, refusing an iterator a later run invalidated or a statement
// finalized since.
//
pub fn iterator_next_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    if (field_bool(rt, holder, "done")) {
        return iterator_result(rt, true, undefined_value);
    }
    const stmt_holder = field(rt, holder, "stmtHolder");
    const stmt = native_of_holder(StatementNative, rt, stmt_holder);
    if (stmt.core_stmt == null) {
        return throw_invalid_state(rt, "statement has been finalized");
    }
    const generation: u64 = @intFromFloat(field_number(rt, holder, "generation"));
    if (generation != stmt.generation) {
        return throw_invalid_state(rt, "iterator was invalidated");
    }
    const ready = try step_statement(rt, stmt_holder);
    if (!ready) {
        set_field_bool(rt, holder, "done", true);
        stmt.core_stmt.?.reset();
        const db_holder_value = field(rt, stmt_holder, "dbHolder");
        try persist_if_dirty(rt, db_holder_value);
        return iterator_result(rt, true, undefined_value);
    }
    const row = try row_value(rt, stmt_holder);
    assert(value_module.is_object(row));
    return iterator_result(rt, false, row);
}

//
// The iterator's return: ends the iteration and resets the statement.
//
pub fn iterator_return_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    set_field_bool(rt, holder, "done", true);
    const stmt_holder = field(rt, holder, "stmtHolder");
    const stmt = native_of_holder(StatementNative, rt, stmt_holder);
    if (stmt.core_stmt) |core_stmt| {
        core_stmt.reset();
    }
    assert(field_bool(rt, holder, "done"));
    return iterator_result(rt, true, argument(call, 0));
}

//
// columns(): the result columns as null-prototype objects holding column,
// database, name, table and type, in that order, with null where a column
// does not come straight from a table.
//
pub fn statement_columns_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    const columns = stmt.core_stmt.?.columns();
    const made = array_module.create_array(rt, columns.len);
    for (columns) |column| {
        const entry = object.create_object(rt, null_value);
        const fields = [_]struct { []const u8, ?[]const u8 }{
            .{ "column", column.column },
            .{ "database", column.database },
            .{ "name", column.name },
            .{ "table", column.table },
            .{ "type", column.type },
        };
        for (fields) |entry_field| {
            var value = null_value;
            if (entry_field[1]) |words| {
                value = string.string_from_wtf8(rt, words);
            }
            node_shared.define_data(rt, entry, entry_field[0], value, attribute.default_data);
        }
        array_module.append(rt, made, entry);
    }
    assert(array_module.length_of(made) == columns.len);
    return made;
}

//
// Reads the boolean argument of a statement setter, with node's type error
// naming the argument when it is not a boolean.
//
pub fn read_setter_boolean(
    rt: *Runtime,
    call: *const NativeCall,
    name: []const u8,
) Thrown!bool {
    assert(name.len > 0);
    const value = argument(call, 0);
    if (!value_module.is_boolean(value)) {
        var message: [128]u8 = undefined;
        const words = std.fmt.bufPrint(
            &message,
            "The \"{s}\" argument must be a boolean.",
            .{name},
        ) catch unreachable;
        return throw_invalid_arg_type(rt, words);
    }
    assert(value == true_value or value == false_value);
    return value == true_value;
}

//
// setReadBigInts(readBigInts): whether integer values come back as BigInts.
//
pub fn statement_set_read_bigints_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.read_bigints = try read_setter_boolean(rt, call, "readBigInts");
    assert(stmt.core_stmt != null);
    return undefined_value;
}

//
// setReturnArrays(returnArrays): whether rows come back as arrays.
//
pub fn statement_set_return_arrays_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.return_arrays = try read_setter_boolean(rt, call, "returnArrays");
    assert(stmt.core_stmt != null);
    return undefined_value;
}

//
// setAllowBareNamedParameters(allowBareNamedParameters): whether a named
// parameter may be given without its prefix.
//
pub fn statement_set_allow_bare_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.allow_bare_named = try read_setter_boolean(rt, call, "allowBareNamedParameters");
    assert(stmt.core_stmt != null);
    return undefined_value;
}

//
// setAllowUnknownNamedParameters(enabled): whether a named parameter the
// statement does not hold is ignored.
//
pub fn statement_set_allow_unknown_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.allow_unknown_named = try read_setter_boolean(rt, call, "enabled");
    assert(stmt.core_stmt != null);
    return undefined_value;
}

//
// stat(counter): one statistic counter by name, with node's errors for a
// counter that is not a string or not a statistic name.
//
pub fn statement_stat_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    const counter = argument(call, 0);
    if (!value_module.is_string(counter)) {
        return throw_invalid_arg_type(rt, "The \"counter\" argument must be a string.");
    }
    var bytes = text_bytes(rt, counter);
    defer bytes.deinit(allocator_of(rt));
    for (stat_names, 0..) |name, index| {
        if (std.mem.eql(u8, bytes.items, name)) {
            const value = stmt.stats[index];
            assert(value >= 0);
            return value_module.from_number(@floatFromInt(value));
        }
    }
    return throw_coded(
        rt,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The \"counter\" argument is not a valid statistic name.",
    );
}

//
// resetStats(): puts every statistic counter back to zero.
//
pub fn statement_reset_stats_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.stats = [_]i64{0} ** stat_names.len;
    assert(stmt.stats[5] == 0);
    return undefined_value;
}

//
// close(): finalizes the statement, refusing one already finalized.
//
pub fn statement_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try statement_holder(rt, call);
    const stmt = native_of_holder(StatementNative, rt, holder);
    stmt.core_stmt.?.destroy();
    stmt.core_stmt = null;
    assert(stmt.core_stmt == null);
    return undefined_value;
}

//
// The StatementSync constructor, which node refuses: statements come from
// prepare alone.
//
pub fn statement_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    return throw_coded(rt, "Error", "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
}

//
// The Session constructor, which node refuses: sessions come from
// createSession alone.
//
pub fn session_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    return throw_coded(rt, "Error", "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
}

//
// Reads the options object of function() or aggregate(): the boolean fields
// node checks, in node's order, each with its type error. A field the
// caller does not check is left unread, as aggregate leaves deterministic
// unread. The values come back in the order of `names`.
//
pub fn read_function_options(
    rt: *Runtime,
    options: Value,
    names: []const []const u8,
    values: []bool,
) Thrown!void {
    assert(names.len == values.len);
    if (options == undefined_value) {
        return;
    }
    if (!node_shared.has_object_type(options)) {
        return throw_invalid_arg_type(rt, "The \"options\" argument must be an object.");
    }
    for (names, 0..) |name, index| {
        const value = try property(rt, options, name);
        if (value == undefined_value) {
            continue;
        }
        if (!value_module.is_boolean(value)) {
            var message: [128]u8 = undefined;
            const words = std.fmt.bufPrint(
                &message,
                "The \"options.{s}\" argument must be a boolean.",
                .{name},
            ) catch unreachable;
            return throw_invalid_arg_type(rt, words);
        }
        values[index] = value == true_value;
    }
    assert(values.len == names.len);
}

//
// Returns the length a function declares, which is the argument count node
// registers it with, or zero when the length is not a usable number.
//
pub fn function_length(rt: *Runtime, callback: Value) Thrown!i32 {
    assert(is_function(callback));
    const length = try property(rt, callback, "length");
    if (!value_module.is_number(length)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(length);
    if (!(number > 0) or number > 100000) {
        return 0;
    }
    const count: i32 = @intFromFloat(@floor(number));
    assert(count >= 0);
    return count;
}

//
// Makes the record and context a user function or aggregate registration
// keeps, and adds the record to the database holder's function list so a
// pending exception can be found after a step fails.
//
pub fn make_function_context(
    rt: *Runtime,
    holder: Value,
    use_bigint_arguments: bool,
) Thrown!*FunctionContext {
    const gpa = allocator_of(rt);
    const record = make_record(rt);
    set_field(rt, record, "dbHolder", holder);
    set_field(rt, record, "pending", undefined_value);
    set_field(rt, record, "pendingMessage", undefined_value);
    set_field(rt, record, "accumulators", node_shared.make_array(rt));
    const context = gpa.create(FunctionContext) catch out_of_memory(rt);
    context.* = .{
        .rt = rt,
        .record = record,
        .use_bigint_arguments = use_bigint_arguments,
        .next_accumulator = 1,
    };
    const db = native_of_holder(DbNative, rt, holder);
    db.function_contexts.append(gpa, context) catch out_of_memory(rt);
    const functions = field(rt, holder, "functions");
    _ = try node_shared.array_push(rt, functions, record);
    assert(context.next_accumulator == 1);
    return context;
}

//
// Converts the arguments the core hands a user function to JavaScript
// values in an owned slice the caller frees, with the BigInt setting of the
// registration. The values are in system memory, which the collector does not
// scan, so the caller makes the slice a root with runtime_state.root_values for
// as long as it uses it.
//
pub fn callback_arguments(
    context: *FunctionContext,
    args: []const core.Value,
) anyerror![]Value {
    const rt = context.rt;
    const gpa = allocator_of(rt);
    const made = try gpa.alloc(Value, args.len);
    errdefer gpa.free(made);
    @memset(made, value_module.undefined_value);
    runtime_state.root_values(rt, &made);
    defer runtime_state.unroot_values(rt, &made);
    for (args, 0..) |arg, index| {
        made[index] = core_value_to_js(rt, arg, context.use_bigint_arguments) catch {
            const thrown = promise.take_exception(rt);
            set_field(rt, context.record, "pending", thrown);
            return error.SqliteError;
        };
    }
    assert(made.len == args.len);
    return made;
}

//
// Calls a JavaScript callback for the core and converts its return value,
// stashing a thrown exception on the record for the layer above the step
// to throw again, since the core cannot carry it.
//
pub fn call_callback_for_core(
    context: *FunctionContext,
    callback: Value,
    arguments: []const Value,
) anyerror!core.Value {
    const rt = context.rt;
    assert(is_function(callback));
    const result = call_value(rt, callback, undefined_value, arguments) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    var message: ?[]u8 = null;
    const converted = js_return_to_core(rt, result, &message) catch |failure| {
        if (message) |words| {
            set_field(rt, context.record, "pendingMessage", text(rt, words));
            allocator_of(rt).free(words);
        }
        return failure;
    };
    assert(message == null);
    return converted;
}

//
// The core call of a scalar user function: converts the arguments, calls
// the JavaScript function the record holds and converts its return value.
//
pub fn scalar_function_call(
    context_opaque: ?*anyopaque,
    args: []const core.Value,
) anyerror!core.Value {
    const context: *FunctionContext = @ptrCast(@alignCast(context_opaque.?));
    const rt = context.rt;
    const callback = field(rt, context.record, "callback");
    const arguments = try callback_arguments(context, args);
    defer allocator_of(rt).free(arguments);
    runtime_state.root_values(rt, &arguments);
    defer runtime_state.unroot_values(rt, &arguments);
    assert(is_function(callback));
    return call_callback_for_core(context, callback, arguments);
}

//
// function(name[, options], fn): registers a scalar function with the
// core, checking the name, the options and the function in node's order.
// An empty name registers no function, as node lets it and then finds no such
// function. The deterministic and directOnly options are checked and
// recorded in the record; the core takes neither, which docs/sqlite.md
// records.
//
pub fn database_function_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const name_value = argument(call, 0);
    if (!value_module.is_string(name_value)) {
        return throw_invalid_arg_type(rt, "The \"name\" argument must be a string.");
    }
    var options = undefined_value;
    var callback = argument(call, 1);
    if (call.arguments.len >= 3) {
        options = argument(call, 1);
        callback = argument(call, 2);
    }
    var flags = [_]bool{ false, false, false, false };
    const option_names = [_][]const u8{
        "varargs", "deterministic", "directOnly", "useBigIntArguments",
    };
    try read_function_options(rt, options, &option_names, &flags);
    if (!is_function(callback)) {
        return throw_invalid_arg_type(rt, "The \"function\" argument must be a function.");
    }
    var name = text_bytes(rt, name_value);
    defer name.deinit(allocator_of(rt));
    if (name.items.len == 0) {
        return undefined_value;
    }
    const context = try make_function_context(rt, holder, flags[3]);
    set_field(rt, context.record, "callback", callback);
    set_field_bool(rt, context.record, "deterministic", flags[1]);
    set_field_bool(rt, context.record, "directOnly", flags[2]);
    var arg_count: i32 = -1;
    if (!flags[0]) {
        arg_count = try function_length(rt, callback);
    }
    db.core_db.?.register_function(.{
        .name = name.items,
        .arg_count = arg_count,
        .context = context,
        .call = scalar_function_call,
    }) catch {
        return throw_core_error(rt, db);
    };
    assert(db.core_db != null);
    return undefined_value;
}

//
// The core start of an aggregate: makes the accumulator, from the start
// function or the start value, and gives the core a blob naming it in the
// record's accumulators array, since the accumulator can be any JavaScript
// value and the core carries only SQLite values.
//
pub fn aggregate_start(context_opaque: ?*anyopaque) anyerror!core.Value {
    const context: *FunctionContext = @ptrCast(@alignCast(context_opaque.?));
    const rt = context.rt;
    const start = field(rt, context.record, "start");
    var accumulator = start;
    if (is_function(start)) {
        accumulator = call_value(rt, start, undefined_value, &.{}) catch {
            const thrown = promise.take_exception(rt);
            set_field(rt, context.record, "pending", thrown);
            return error.SqliteError;
        };
    }
    const accumulators = field(rt, context.record, "accumulators");
    const identifier = context.next_accumulator;
    context.next_accumulator += 1;
    node_shared.array_set(rt, accumulators, identifier, accumulator) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    assert(identifier >= 1);
    return accumulator_blob(rt, identifier);
}

//
// Makes the blob value that names accumulator `identifier` to the core: its
// eight bytes, most significant first.
//
pub fn accumulator_blob(rt: *Runtime, identifier: u64) core.Error!core.Value {
    const gpa = allocator_of(rt);
    const bytes = try gpa.alloc(u8, 8);
    std.mem.writeInt(u64, bytes[0..8], identifier, .big);
    assert(bytes.len == 8);
    return .{ .blob = bytes };
}

//
// Returns the accumulator identifier a core accumulator blob names, or zero
// when the value is not one this layer made.
//
pub fn accumulator_identifier(value: core.Value) u64 {
    switch (value) {
        .blob => |bytes| {
            if (bytes.len != 8) {
                return 0;
            }
            return std.mem.readInt(u64, bytes[0..8], .big);
        },
        else => return 0,
    }
}

//
// The core step of an aggregate: reads the accumulator the blob names,
// calls the step function with it and the converted arguments, and keeps
// the value it returns under the same identifier.
//
pub fn aggregate_step(
    context_opaque: ?*anyopaque,
    accumulator: core.Value,
    args: []const core.Value,
) anyerror!core.Value {
    const context: *FunctionContext = @ptrCast(@alignCast(context_opaque.?));
    const rt = context.rt;
    const identifier = accumulator_identifier(accumulator);
    core.value_deinit(allocator_of(rt), accumulator);
    const accumulators = field(rt, context.record, "accumulators");
    const held = node_shared.array_at(rt, accumulators, identifier) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    const converted = try callback_arguments(context, args);
    defer allocator_of(rt).free(converted);
    runtime_state.root_values(rt, &converted);
    defer runtime_state.unroot_values(rt, &converted);
    const arguments = try allocator_of(rt).alloc(Value, converted.len + 1);
    defer allocator_of(rt).free(arguments);
    @memset(arguments, value_module.undefined_value);
    runtime_state.root_values(rt, &arguments);
    defer runtime_state.unroot_values(rt, &arguments);
    arguments[0] = held;
    @memcpy(arguments[1..], converted);
    const step = field(rt, context.record, "step");
    assert(is_function(step));
    const result = call_value(rt, step, undefined_value, arguments) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    node_shared.array_set(rt, accumulators, identifier, result) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    assert(identifier >= 1);
    return accumulator_blob(rt, identifier);
}

//
// The core result of an aggregate: reads the accumulator, clears its slot,
// and gives the result function's return value or the accumulator itself
// converted, as node does when no result function was given.
//
pub fn aggregate_result(
    context_opaque: ?*anyopaque,
    accumulator: core.Value,
) anyerror!core.Value {
    const context: *FunctionContext = @ptrCast(@alignCast(context_opaque.?));
    const rt = context.rt;
    const identifier = accumulator_identifier(accumulator);
    core.value_deinit(allocator_of(rt), accumulator);
    const accumulators = field(rt, context.record, "accumulators");
    const held = node_shared.array_at(rt, accumulators, identifier) catch {
        const thrown = promise.take_exception(rt);
        set_field(rt, context.record, "pending", thrown);
        return error.SqliteError;
    };
    node_shared.array_set(rt, accumulators, identifier, undefined_value) catch {};
    const result_fn = field(rt, context.record, "result");
    if (is_function(result_fn)) {
        return call_callback_for_core(context, result_fn, &.{held});
    }
    var message: ?[]u8 = null;
    const converted = js_return_to_core(rt, held, &message) catch |failure| {
        if (message) |words| {
            set_field(rt, context.record, "pendingMessage", text(rt, words));
            allocator_of(rt).free(words);
        }
        return failure;
    };
    assert(message == null);
    return converted;
}

//
// aggregate(name, options): registers an aggregate with the core, checking
// the name, the options, the start, the step and the inverse in node's
// order. The inverse is checked and recorded; the core has no window
// inverse, so a window use of the aggregate is the core's to refuse, which
// docs/sqlite.md records.
//
pub fn database_aggregate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const name_value = argument(call, 0);
    if (!value_module.is_string(name_value)) {
        return throw_invalid_arg_type(rt, "The \"name\" argument must be a string.");
    }
    const options = argument(call, 1);
    if (!node_shared.has_object_type(options)) {
        return throw_invalid_arg_type(rt, "The \"options\" argument must be an object.");
    }
    const start = try property(rt, options, "start");
    if (start == undefined_value) {
        return throw_invalid_arg_type(
            rt,
            "The \"options.start\" argument must be a function or a primitive value.",
        );
    }
    const step = try property(rt, options, "step");
    if (!is_function(step)) {
        return throw_invalid_arg_type(rt, "The \"options.step\" argument must be a function.");
    }
    const inverse = try property(rt, options, "inverse");
    if (inverse != undefined_value and !is_function(inverse)) {
        return throw_invalid_arg_type(
            rt,
            "The \"options.inverse\" argument must be a function.",
        );
    }
    var flags = [_]bool{ false, false, false };
    const option_names = [_][]const u8{ "varargs", "directOnly", "useBigIntArguments" };
    try read_function_options(rt, options, &option_names, &flags);
    const result_fn = try property(rt, options, "result");
    var name = text_bytes(rt, name_value);
    defer name.deinit(allocator_of(rt));
    if (name.items.len == 0) {
        return undefined_value;
    }
    const context = try make_function_context(rt, holder, flags[2]);
    set_field(rt, context.record, "start", start);
    set_field(rt, context.record, "step", step);
    set_field(rt, context.record, "inverse", inverse);
    if (is_function(result_fn)) {
        set_field(rt, context.record, "result", result_fn);
    }
    var arg_count: i32 = -1;
    if (!flags[0]) {
        const length = try function_length(rt, step);
        arg_count = length - 1;
        if (arg_count < 0) {
            arg_count = 0;
        }
    }
    db.core_db.?.register_aggregate(.{
        .name = name.items,
        .arg_count = arg_count,
        .context = context,
        .start = aggregate_start,
        .step = aggregate_step,
        .result = aggregate_result,
    }) catch {
        return throw_core_error(rt, db);
    };
    assert(db.core_db != null);
    return undefined_value;
}

//
// One authorizer action this layer reports: the action code and the two
// name arguments node passes, either of which can be null.
//
pub const AuthorizerAction = struct {
    //
    // The SQLITE_ action code.
    //
    action: i32,

    //
    // The first name, usually the table, or null.
    //
    first: ?[]const u8,

    //
    // The second name, usually the column, or null.
    //
    second: ?[]const u8,

    //
    // The database name node passes, usually main, or null for the
    // actions node reports without one.
    //
    database: ?[]const u8 = "main",
};

//
// Calls the authorizer for one action and checks its answer: SQLITE_OK
// lets the statement stand, SQLITE_DENY refuses it with node's not
// authorized error, SQLITE_IGNORE is let through because this layer cannot
// blank a column or skip a write the core has prepared, and any other
// answer is node's RangeError. A callback that throws propagates.
//
pub fn call_authorizer(
    rt: *Runtime,
    holder: Value,
    action: AuthorizerAction,
) Thrown!void {
    const callback = field(rt, holder, "authorizer");
    if (!is_function(callback)) {
        return;
    }
    var first = null_value;
    if (action.first) |words| {
        first = string.string_from_wtf8(rt, words);
    }
    var second = null_value;
    if (action.second) |words| {
        second = string.string_from_wtf8(rt, words);
    }
    var database_name = null_value;
    if (action.database) |words| {
        database_name = text(rt, words);
    }
    const arguments = [_]Value{
        value_module.from_number(@floatFromInt(action.action)),
        first,
        second,
        database_name,
        null_value,
    };
    const answer = try call_value(rt, callback, undefined_value, &arguments);
    if (!value_module.is_number(answer)) {
        return errors.throw_range_error(
            rt,
            "Authorizer callback returned a invalid authorization code",
        );
    }
    const code = value_module.to_number_unchecked(answer);
    if (code == 0 or code == 2) {
        return;
    }
    if (code == 1) {
        return throw_sqlite(rt, 23, "not authorized");
    }
    assert(code != 0);
    return errors.throw_range_error(
        rt,
        "Authorizer callback returned a invalid authorization code",
    );
}

//
// The authorizer action a statement keyword reports, with the table name
// that follows it where the statement form names one. The core offers no
// authorizer callback during prepare, so this layer reports the action it
// can read from the SQL text and the result columns, which docs/sqlite.md
// records as an approximation of node's calls.
//
pub fn authorizer_action_for(sql: []const u8) ?AuthorizerAction {
    const keyword = first_keyword(sql);
    if (keyword.len == 0) {
        return null;
    }
    const table = table_name_after(sql, keyword);
    const forms = [_]struct { []const u8, i32 }{
        .{ "select", 21 }, .{ "with", 21 },     .{ "insert", 18 },
        .{ "replace", 18 }, .{ "update", 23 },  .{ "delete", 9 },
        .{ "pragma", 19 }, .{ "attach", 24 },   .{ "detach", 25 },
        .{ "reindex", 27 }, .{ "analyze", 28 }, .{ "begin", 22 },
        .{ "commit", 22 }, .{ "end", 22 },      .{ "rollback", 22 },
        .{ "savepoint", 32 }, .{ "release", 32 },
    };
    for (forms) |form| {
        if (std.ascii.eqlIgnoreCase(keyword, form[0])) {
            if (form[1] == 21) {
                return .{
                    .action = 21,
                    .first = null,
                    .second = null,
                    .database = null,
                };
            }
            if (form[1] == 19) {
                return .{
                    .action = 19,
                    .first = table,
                    .second = null,
                    .database = null,
                };
            }
            if (form[1] == 22) {
                const word = if (std.ascii.eqlIgnoreCase(keyword, "begin"))
                    "BEGIN"
                else if (std.ascii.eqlIgnoreCase(keyword, "rollback"))
                    "ROLLBACK"
                else
                    "COMMIT";
                return .{
                    .action = 22,
                    .first = word,
                    .second = null,
                    .database = null,
                };
            }
            return .{ .action = form[1], .first = table, .second = null };
        }
    }
    if (std.ascii.eqlIgnoreCase(keyword, "create") or
        std.ascii.eqlIgnoreCase(keyword, "drop"))
    {
        return create_drop_action(sql, keyword);
    }
    if (std.ascii.eqlIgnoreCase(keyword, "alter")) {
        return .{
            .action = 26,
            .first = "main",
            .second = table,
            .database = null,
        };
    }
    return null;
}

//
// The authorizer action a CREATE or DROP statement reports, from the kind
// of object it names and whether it is temporary.
//
pub fn create_drop_action(sql: []const u8, keyword: []const u8) ?AuthorizerAction {
    const creating = std.ascii.eqlIgnoreCase(keyword, "create");
    var rest = sql[first_keyword(sql).len..];
    rest = skip_sql_words(rest, &.{ "temp", "temporary" });
    const temporary = rest.len != sql[first_keyword(sql).len..].len;
    const kind = first_keyword(rest);
    const kinds = [_]struct { []const u8, i32, i32, i32, i32 }{
        .{ "index", 1, 10, 3, 12 },
        .{ "table", 2, 11, 4, 13 },
        .{ "trigger", 7, 16, 5, 14 },
        .{ "view", 8, 17, 6, 15 },
        .{ "virtual", 29, 30, 29, 30 },
    };
    for (kinds) |entry| {
        if (!std.ascii.eqlIgnoreCase(kind, entry[0])) {
            continue;
        }
        var action = entry[2];
        if (creating and temporary) {
            action = entry[3];
        } else if (creating) {
            action = entry[1];
        } else if (temporary) {
            action = entry[4];
        }
        return .{ .action = action, .first = table_name_after(sql, kind), .second = null };
    }
    return null;
}

//
// Returns SQL text past any of `words` standing at its start, for reading
// past TEMP in a CREATE statement.
//
pub fn skip_sql_words(sql: []const u8, words: []const []const u8) []const u8 {
    var rest = sql;
    for (words) |word| {
        const keyword = first_keyword(rest);
        if (std.ascii.eqlIgnoreCase(keyword, word)) {
            const at = std.mem.indexOf(u8, rest, keyword).?;
            rest = rest[at + keyword.len ..];
        }
    }
    assert(rest.len <= sql.len);
    return rest;
}

//
// Returns the table name a statement names after its keyword, reading past
// INTO, FROM, TABLE and OR REPLACE and the like, or null when no name
// stands there. The name is a slice of the SQL text, unquoted.
//
pub fn table_name_after(sql: []const u8, keyword: []const u8) ?[]const u8 {
    var rest = sql;
    const at = index_of_keyword(rest, keyword) orelse return null;
    rest = rest[at + keyword.len ..];
    const skipped = [_][]const u8{
        "into", "from", "table", "or", "replace", "ignore", "abort",
        "fail", "rollback", "if", "not", "exists", "temp", "temporary",
        "unique", "virtual",
    };
    while (true) {
        const word = first_keyword(rest);
        if (word.len == 0) {
            return null;
        }
        var skip = false;
        for (skipped) |candidate| {
            if (std.ascii.eqlIgnoreCase(word, candidate)) {
                skip = true;
            }
        }
        if (!skip) {
            break;
        }
        const word_at = std.mem.indexOf(u8, rest, word).?;
        rest = rest[word_at + word.len ..];
    }
    var index: usize = 0;
    while (index < rest.len and (rest[index] == ' ' or rest[index] == '\t' or
        rest[index] == '\n' or rest[index] == '\r'))
    {
        index += 1;
    }
    if (index >= rest.len) {
        return null;
    }
    if (rest[index] == '"' or rest[index] == '`' or rest[index] == '[') {
        const quote = rest[index];
        const close: u8 = if (quote == '[') ']' else quote;
        const end = std.mem.indexOfScalarPos(u8, rest, index + 1, close) orelse return null;
        return rest[index + 1 .. end];
    }
    const start = index;
    while (index < rest.len and is_word_byte(rest[index])) {
        index += 1;
    }
    if (index == start) {
        return null;
    }
    assert(index > start);
    return rest[start..index];
}

//
// Returns where `keyword` first stands as a word in SQL text, ignoring
// case, or null when it does not stand there.
//
pub fn index_of_keyword(sql: []const u8, keyword: []const u8) ?usize {
    assert(keyword.len > 0);
    var index: usize = 0;
    while (index + keyword.len <= sql.len) : (index += 1) {
        if (!std.ascii.eqlIgnoreCase(sql[index..][0..keyword.len], keyword)) {
            continue;
        }
        const before_ok = index == 0 or !is_word_byte(sql[index - 1]);
        const after = index + keyword.len;
        const after_ok = after >= sql.len or !is_word_byte(sql[after]);
        if (before_ok and after_ok) {
            return index;
        }
    }
    return null;
}


//
// Checks the authorizer for one statement action, reporting the schema
// reads and writes node reports around a CREATE or DROP: the insert into
// or delete from the schema table, the action itself and the column
// updates and reads that follow it, in node's order. Any other action is
// reported alone.
//
pub fn check_authorizer_action(
    rt: *Runtime,
    holder: Value,
    sql: []const u8,
    action: AuthorizerAction,
) Thrown!void {
    assert(action.action >= 0);
    assert(sql.len > 0);
    const temporary = action.action == 3 or action.action == 4 or
        action.action == 5 or action.action == 6 or action.action == 12 or
        action.action == 13 or action.action == 14 or action.action == 15;
    const master = if (temporary) "sqlite_temp_master" else "sqlite_master";
    const database = if (temporary) "temp" else "main";
    const creating_table = action.action == 2 or action.action == 4 or
        action.action == 6 or action.action == 8;
    const creating_index = action.action == 1 or action.action == 3;
    const creating_trigger = action.action == 5 or action.action == 7;
    const dropping = action.action == 10 or action.action == 11 or
        action.action == 12 or action.action == 13 or action.action == 15 or
        action.action == 16 or action.action == 17;
    if (creating_table or creating_index) {
        try call_authorizer(rt, holder, .{
            .action = 18,
            .first = master,
            .second = null,
            .database = database,
        });
    }
    if (dropping and action.action != 16 and action.action != 14) {
        try call_authorizer(rt, holder, .{
            .action = 9,
            .first = master,
            .second = null,
            .database = database,
        });
    }
    var main_action = action;
    if (creating_index or creating_trigger or action.action == 10 or
        action.action == 12 or action.action == 14 or action.action == 16)
    {
        if (table_name_after(sql, "on")) |table| {
            main_action.second = table;
        }
    }
    main_action.database = database;
    if (!creating_table and !creating_index and !creating_trigger and
        !dropping)
    {
        main_action.database = action.database;
    }
    var looked_up: ?[]u8 = null;
    defer if (looked_up) |held| allocator_of(rt).free(held);
    if (main_action.second == null and action.first != null and
        (action.action == 10 or action.action == 12 or
            action.action == 14 or action.action == 16))
    {
        looked_up = authorizer_table_of(rt, holder, master, action.first.?);
        if (looked_up) |held| {
            main_action.second = held;
        }
    }
    try call_authorizer(rt, holder, main_action);
    if (creating_table) {
        const columns = [_][]const u8{
            "type", "name", "tbl_name", "rootpage", "sql",
        };
        for (columns) |column| {
            try call_authorizer(rt, holder, .{
                .action = 23,
                .first = master,
                .second = column,
                .database = database,
            });
        }
        try call_authorizer(rt, holder, .{
            .action = 20,
            .first = master,
            .second = "ROWID",
            .database = database,
        });
    }
    if (creating_index) {
        try check_authorizer_index_columns(rt, holder, sql, main_action);
        try call_authorizer(rt, holder, .{
            .action = 18,
            .first = master,
            .second = null,
            .database = database,
        });
        try call_authorizer(rt, holder, .{
            .action = 27,
            .first = action.first,
            .second = null,
            .database = database,
        });
    }
    if (creating_trigger) {
        try call_authorizer(rt, holder, .{
            .action = 18,
            .first = master,
            .second = null,
            .database = database,
        });
        try call_authorizer(rt, holder, .{
            .action = 18,
            .first = master,
            .second = null,
            .database = database,
        });
    }
    if (dropping) {
        try check_authorizer_drop_tail(rt, holder, action, master, database);
    }
}


//
// Returns the table an index or trigger belongs to, read from the schema
// table, or null when no such object stands there. The caller frees the
// name with the runtime allocator.
//
pub fn authorizer_table_of(
    rt: *Runtime,
    holder: Value,
    master: []const u8,
    name: []const u8,
) ?[]u8 {
    assert(master.len > 0);
    assert(name.len > 0);
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return null;
    }
    var sql_buffer: [128]u8 = undefined;
    const sql = std.fmt.bufPrint(
        &sql_buffer,
        "SELECT tbl_name FROM {s} WHERE name = ?",
        .{master},
    ) catch return null;
    const binding = core.Value{ .text = @constCast(name) };
    const rows = core_query(rt, db, sql, &.{binding}) catch {
        _ = promise.take_exception(rt);
        return null;
    };
    defer core_rows_deinit(rt, rows);
    if (rows.len == 0 or rows[0].len == 0) {
        return null;
    }
    const table = core_text(rows[0][0]);
    if (table.len == 0) {
        return null;
    }
    return allocator_of(rt).dupe(u8, table) catch null;
}

//
// Reports a SQLITE_READ for each column a CREATE INDEX names in its
// parenthesised list, as node reports them.
//
pub fn check_authorizer_index_columns(
    rt: *Runtime,
    holder: Value,
    sql: []const u8,
    action: AuthorizerAction,
) Thrown!void {
    assert(action.action == 1 or action.action == 3);
    assert(sql.len > 0);
    const open = std.mem.indexOfScalar(u8, sql, '(') orelse return;
    const close = std.mem.lastIndexOfScalar(u8, sql, ')') orelse return;
    if (close <= open + 1) {
        return;
    }
    var rest = sql[open + 1 .. close];
    while (rest.len > 0) {
        const comma = std.mem.indexOfScalar(u8, rest, ',');
        const part = if (comma) |at| rest[0..at] else rest;
        const column = first_keyword(part);
        if (column.len > 0) {
            try call_authorizer(rt, holder, .{
                .action = 20,
                .first = action.second,
                .second = column,
                .database = action.database,
            });
        }
        if (comma == null) {
            break;
        }
        rest = rest[comma.? + 1 ..];
    }
}

//
// Reports the schema actions node reports after a DROP action: the delete
// of the object and of its schema row and the reads and update that
// follow, in node's order for a table, view, index or trigger.
//
pub fn check_authorizer_drop_tail(
    rt: *Runtime,
    holder: Value,
    action: AuthorizerAction,
    master: []const u8,
    database: []const u8,
) Thrown!void {
    assert(action.action >= 10);
    assert(master.len > 0);
    const dropping_table = action.action == 11 or action.action == 13;
    const dropping_view = action.action == 15 or action.action == 17;
    const dropping_index = action.action == 10 or action.action == 12;
    const dropping_trigger = action.action == 14 or action.action == 16;
    if (dropping_table or dropping_view) {
        try call_authorizer(rt, holder, .{
            .action = 9,
            .first = action.first,
            .second = null,
            .database = database,
        });
    }
    try call_authorizer(rt, holder, .{
        .action = 9,
        .first = master,
        .second = null,
        .database = database,
    });
    if (dropping_trigger) {
        try call_authorizer(rt, holder, .{
            .action = 9,
            .first = master,
            .second = null,
            .database = database,
        });
    }
    const reads: []const []const u8 = if (dropping_index or dropping_trigger)
        &.{ "name", "type" }
    else
        &.{ "tbl_name", "type" };
    for (reads) |column| {
        try call_authorizer(rt, holder, .{
            .action = 20,
            .first = master,
            .second = column,
            .database = database,
        });
    }
    if (dropping_table or dropping_index) {
        try call_authorizer(rt, holder, .{
            .action = 23,
            .first = master,
            .second = "rootpage",
            .database = database,
        });
        try call_authorizer(rt, holder, .{
            .action = 20,
            .first = master,
            .second = "rootpage",
            .database = database,
        });
    }
}

//
// Checks the authorizer against a prepared statement: the action its
// keyword reports, then a READ for each result column that comes from a
// table, as node reports them during prepare.
//
pub fn check_authorizer(
    rt: *Runtime,
    holder: Value,
    sql: []const u8,
    core_stmt: *core.Statement,
) Thrown!void {
    const callback = field(rt, holder, "authorizer");
    if (!is_function(callback)) {
        return;
    }
    if (authorizer_action_for(sql)) |action| {
        try check_authorizer_action(rt, holder, sql, action);
    }
    for (core_stmt.columns()) |column| {
        if (column.table) |table| {
            try call_authorizer(rt, holder, .{
                .action = 20,
                .first = table,
                .second = column.column,
            });
        }
    }
    assert(value_module.is_object(holder));
}

//
// Checks the authorizer against each statement in exec text, by the action
// each keyword reports. The result columns of a select are not reported
// here, since exec prepares no statement this layer can read them from.
//
pub fn check_authorizer_sql(rt: *Runtime, holder: Value, sql: []const u8) Thrown!void {
    const callback = field(rt, holder, "authorizer");
    if (!is_function(callback)) {
        return;
    }
    var rest = sql;
    while (rest.len > 0) {
        if (authorizer_action_for(rest)) |action| {
            try check_authorizer_action(rt, holder, rest, action);
        }
        const semicolon = std.mem.indexOfScalar(u8, rest, ';');
        if (semicolon == null) {
            break;
        }
        rest = rest[semicolon.? + 1 ..];
    }
    assert(value_module.is_object(holder));
}

//
// setAuthorizer(callback): keeps the authorizer callback, or clears it
// with null, giving undefined back as node does.
//
pub fn database_set_authorizer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const callback = argument(call, 0);
    if (callback != null_value and !is_function(callback)) {
        return throw_invalid_arg_type(
            rt,
            "The \"callback\" argument must be a function or null.",
        );
    }
    set_field(rt, holder, "authorizer", callback);
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// serialize(): the database as a SQLite file image in a Uint8Array.
//
pub fn database_serialize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const image = db.core_db.?.serialize(allocator_of(rt)) catch {
        return throw_core_error(rt, db);
    };
    defer allocator_of(rt).free(image);
    assert(db.core_db != null);
    return uint8_array_from_bytes(rt, image);
}

//
// deserialize(buffer): replaces the database content with the file image
// the buffer holds, checking the buffer as node checks it, and writes the
// image to the file of a writable file database.
//
pub fn database_deserialize_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const buffer = argument(call, 0);
    if (!is_uint8_array(buffer)) {
        return throw_invalid_arg_type(rt, "The \"buffer\" argument must be a Uint8Array.");
    }
    const bytes = uint8_bytes(rt, buffer);
    defer allocator_of(rt).free(bytes);
    if (bytes.len == 0) {
        return throw_coded(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "The \"buffer\" argument must not be empty.",
        );
    }
    try finalize_statements(rt, holder);
    db.core_db.?.deserialize(bytes) catch {
        return throw_core_error(rt, db);
    };
    const pragma = if (db.foreign_keys) "PRAGMA foreign_keys=ON" else "PRAGMA foreign_keys=OFF";
    db.core_db.?.exec(pragma) catch {
        return throw_core_error(rt, db);
    };
    if (db.path_kind == .file and !db.read_only) {
        if (!write_database_file(rt, db.path, bytes)) {
            return throw_sqlite(rt, 14, "unable to open database file");
        }
        db.core_db.?.clear_dirty();
    }
    assert(db.core_db != null);
    return undefined_value;
}

//
// enableLoadExtension(allow): turns extension loading on or off, refusing
// to turn it on when the database was created without allowExtension, as
// node refuses.
//
pub fn database_enable_load_extension_body(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const allow = argument(call, 0);
    if (!value_module.is_boolean(allow)) {
        return throw_invalid_arg_type(rt, "The \"allow\" argument must be a boolean.");
    }
    if (allow == true_value and !db.allow_extension) {
        return throw_invalid_state(
            rt,
            "Cannot enable extension loading because it was disabled at database creation.",
        );
    }
    db.extension_enabled = allow == true_value;
    assert(db.core_db != null);
    return undefined_value;
}

//
// enableDefensive(active): records the defensive setting, giving
// undefined back as node does. The core has no defensive switch, which
// docs/sqlite.md records.
//
pub fn database_enable_defensive_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const active = argument(call, 0);
    if (!value_module.is_boolean(active)) {
        return throw_invalid_arg_type(rt, "The \"active\" argument must be a boolean.");
    }
    db.defensive = active == true_value;
    assert(db.core_db != null);
    return undefined_value;
}

//
// loadExtension(path[, entryPoint]): refuses when extension loading was
// not allowed at creation, checks the path as node checks it, and then
// refuses with ERR_NOT_IMPLEMENTED, since jsn loads no native code into a
// program. docs/sqlite.md records the difference.
//
pub fn database_load_extension_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    if (!db.allow_extension) {
        return throw_invalid_state(rt, "extension loading is not allowed");
    }
    const path = argument(call, 0);
    if (!value_module.is_string(path)) {
        return throw_invalid_arg_type(rt, "The \"path\" argument must be a string.");
    }
    assert(db.core_db != null);
    return throw_coded(
        rt,
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "loadExtension is not implemented in jsn yet",
    );
}

//
// createModule(name, options): checks the name and the options as node
// checks them, then refuses with ERR_NOT_IMPLEMENTED, since the core has
// no virtual table module registration. docs/sqlite.md records the
// difference.
//
pub fn database_create_module_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const name = argument(call, 0);
    if (!value_module.is_string(name)) {
        return throw_invalid_arg_type(rt, "The \"name\" argument must be a string.");
    }
    const options = argument(call, 1);
    if (!node_shared.has_object_type(options)) {
        return throw_invalid_arg_type(rt, "The \"options\" argument must be an object.");
    }
    const columns = try property(rt, options, "columns");
    if (!object.is_array(columns)) {
        return throw_invalid_arg_type(
            rt,
            "The \"options.columns\" argument must be an array.",
        );
    }
    const column_count = try node_shared.array_length(rt, columns);
    if (column_count == 0) {
        return throw_coded(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "The \"options.columns\" array must not be empty.",
        );
    }
    const rows = try property(rt, options, "rows");
    if (!is_function(rows)) {
        return throw_invalid_arg_type(
            rt,
            "The \"options.rows\" argument must be a function.",
        );
    }
    var index: u64 = 0;
    while (index < column_count) : (index += 1) {
        const column = try node_shared.array_at(rt, columns, index);
        if (!node_shared.has_object_type(column)) {
            return throw_invalid_arg_type(
                rt,
                "Each column in \"options.columns\" must be an object.",
            );
        }
        const column_name = try property(rt, column, "name");
        if (!value_module.is_string(column_name)) {
            return throw_invalid_arg_type(
                rt,
                "The column \"name\" property must be a string.",
            );
        }
        const column_type = try property(rt, column, "type");
        if (!value_module.is_string(column_type)) {
            return throw_invalid_arg_type(
                rt,
                "The column \"type\" property must be a string.",
            );
        }
    }
    assert(value_module.is_object(holder));
    return throw_coded(
        rt,
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "createModule is not implemented in jsn yet",
    );
}

//
// Frees a session snapshot: every table name, column name, row and value.
//
pub fn snapshot_deinit(rt: *Runtime, snapshot: *Snapshot) void {
    const gpa = allocator_of(rt);
    for (snapshot.tables) |*table| {
        snapshot_table_deinit(rt, table);
    }
    gpa.free(snapshot.tables);
    snapshot.tables = &.{};
    assert(snapshot.tables.len == 0);
}

//
// Frees one snapshot table's name, columns and rows, leaving the struct
// itself to its owner.
//
pub fn snapshot_table_deinit(rt: *Runtime, table: *SnapshotTable) void {
    const gpa = allocator_of(rt);
    gpa.free(table.name);
    for (table.columns) |column| {
        gpa.free(column.name);
    }
    gpa.free(table.columns);
    for (table.rows) |row| {
        for (row) |value| {
            core.value_deinit(gpa, value);
        }
        gpa.free(row);
    }
    gpa.free(table.rows);
    table.rows = &.{};
    assert(table.rows.len == 0);
}

//
// Runs a query on the core directly and gives its rows as owned core
// values, for the session snapshot and the changeset application, which
// read the schema without going through a StatementSync or the authorizer.
//
pub fn core_query(
    rt: *Runtime,
    db: *DbNative,
    sql: []const u8,
    bindings: []const core.Value,
) Thrown![][]core.Value {
    const gpa = allocator_of(rt);
    assert(db.core_db != null);
    const stmt = db.core_db.?.prepare(sql) catch {
        return throw_core_error(rt, db);
    };
    defer stmt.destroy();
    for (bindings, 0..) |binding, index| {
        const cloned = core.value_clone(gpa, binding) catch out_of_memory(rt);
        stmt.bind(index + 1, cloned) catch {
            return throw_core_error(rt, db);
        };
    }
    var rows: std.ArrayList([]core.Value) = .empty;
    errdefer {
        for (rows.items) |row| {
            for (row) |value| {
                core.value_deinit(gpa, value);
            }
            gpa.free(row);
        }
        rows.deinit(gpa);
    }
    while (true) {
        const ready = stmt.step() catch {
            return throw_core_error(rt, db);
        };
        if (!ready) {
            break;
        }
        const columns = stmt.columns();
        const row = gpa.alloc(core.Value, columns.len) catch out_of_memory(rt);
        for (columns, 0..) |_, index| {
            row[index] = core.value_clone(gpa, stmt.column_value(index)) catch
                out_of_memory(rt);
        }
        rows.append(gpa, row) catch out_of_memory(rt);
        assert(row.len == columns.len);
    }
    const owned = rows.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len >= 0);
    return owned;
}

//
// Frees rows core_query gave.
//
pub fn core_rows_deinit(rt: *Runtime, rows: [][]core.Value) void {
    const gpa = allocator_of(rt);
    for (rows) |row| {
        for (row) |value| {
            core.value_deinit(gpa, value);
        }
        gpa.free(row);
    }
    gpa.free(rows);
    assert(rows.len >= 0);
}

//
// Returns the text of a core value, or an empty slice when it is not text,
// for reading schema rows.
//
pub fn core_text(value: core.Value) []const u8 {
    switch (value) {
        .text => |bytes| return bytes,
        else => return "",
    }
}

//
// Returns the integer of a core value, or zero when it is not an integer,
// for reading schema rows.
//
pub fn core_integer(value: core.Value) i64 {
    switch (value) {
        .integer => |integer| return integer,
        .real => |real| return @intFromFloat(real),
        else => return 0,
    }
}

//
// Quotes an identifier for SQL text this layer builds, doubling its double
// quotes, in an owned slice the caller frees.
//
pub fn quoted_identifier(rt: *Runtime, name: []const u8) []u8 {
    const gpa = allocator_of(rt);
    var quoted: std.ArrayList(u8) = .empty;
    quoted.append(gpa, '"') catch out_of_memory(rt);
    for (name) |byte| {
        if (byte == '"') {
            quoted.append(gpa, '"') catch out_of_memory(rt);
        }
        quoted.append(gpa, byte) catch out_of_memory(rt);
    }
    quoted.append(gpa, '"') catch out_of_memory(rt);
    const owned = quoted.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len >= name.len + 2);
    return owned;
}

//
// Takes a snapshot of the tables a session watches: every table with a
// primary key in the schema, or the one table named, with its columns and
// rows read through the core.
//
pub fn take_snapshot(
    rt: *Runtime,
    db: *DbNative,
    table_filter: ?[]const u8,
    temporary: bool,
) Thrown!Snapshot {
    const gpa = allocator_of(rt);
    assert(db.core_db != null);
    const master = if (temporary) "sqlite_temp_master" else "sqlite_master";
    var sql_buffer: [256]u8 = undefined;
    const sql = std.fmt.bufPrint(
        &sql_buffer,
        "SELECT name FROM {s} WHERE type='table' AND name NOT LIKE 'sqlite_%'",
        .{master},
    ) catch unreachable;
    const name_rows = try core_query(rt, db, sql, &.{});
    defer core_rows_deinit(rt, name_rows);
    var tables: std.ArrayList(SnapshotTable) = .empty;
    errdefer {
        for (tables.items) |*table| {
            snapshot_table_deinit(rt, table);
        }
        tables.deinit(gpa);
    }
    for (name_rows) |name_row| {
        const name = core_text(name_row[0]);
        if (table_filter) |wanted| {
            if (!std.mem.eql(u8, name, wanted)) {
                continue;
            }
        }
        if (try snapshot_table(rt, db, name)) |table| {
            tables.append(gpa, table) catch out_of_memory(rt);
        }
    }
    const owned = tables.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len <= name_rows.len);
    return .{ .tables = owned };
}

//
// Snapshots one table, or gives null when it holds no primary key, since a
// session records no change to such a table.
//
pub fn snapshot_table(
    rt: *Runtime,
    db: *DbNative,
    name: []const u8,
) Thrown!?SnapshotTable {
    const gpa = allocator_of(rt);
    assert(name.len > 0);
    const quoted = quoted_identifier(rt, name);
    defer gpa.free(quoted);
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(gpa);
    sql.appendSlice(gpa, "PRAGMA table_info(") catch out_of_memory(rt);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    sql.append(gpa, ')') catch out_of_memory(rt);
    const info_rows = try core_query(rt, db, sql.items, &.{});
    defer core_rows_deinit(rt, info_rows);
    var columns: std.ArrayList(SnapshotColumn) = .empty;
    errdefer {
        for (columns.items) |column| {
            gpa.free(column.name);
        }
        columns.deinit(gpa);
    }
    var has_pk = false;
    for (info_rows) |row| {
        if (row.len < 6) {
            continue;
        }
        const pk_index: u32 = @intCast(@max(core_integer(row[5]), 0));
        if (pk_index > 0) {
            has_pk = true;
        }
        columns.append(gpa, .{
            .name = gpa.dupe(u8, core_text(row[1])) catch out_of_memory(rt),
            .pk_index = pk_index,
        }) catch out_of_memory(rt);
    }
    if (!has_pk or columns.items.len == 0) {
        for (columns.items) |column| {
            gpa.free(column.name);
        }
        columns.deinit(gpa);
        return null;
    }
    sql.clearRetainingCapacity();
    sql.appendSlice(gpa, "SELECT * FROM ") catch out_of_memory(rt);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    const rows = try core_query(rt, db, sql.items, &.{});
    const owned_columns = columns.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned_columns.len > 0);
    return .{
        .name = gpa.dupe(u8, name) catch out_of_memory(rt),
        .columns = owned_columns,
        .rows = rows,
    };
}

//
// createSession([options]): starts a session watching the database, or the
// one table the table option names, in the schema the db option names.
// The snapshot is taken now, as node's session starts recording now.
//
pub fn database_create_session_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const options = argument(call, 0);
    var table_filter: ?[]u8 = null;
    var temporary = false;
    if (options != undefined_value) {
        if (!node_shared.has_object_type(options)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options\" argument must be an object.",
            );
        }
        const table = try property(rt, options, "table");
        if (table != undefined_value) {
            if (!value_module.is_string(table)) {
                return throw_invalid_arg_type(
                    rt,
                    "The \"options.table\" argument must be a string.",
                );
            }
            var bytes = text_bytes(rt, table);
            defer bytes.deinit(allocator_of(rt));
            table_filter = allocator_of(rt).dupe(u8, bytes.items) catch out_of_memory(rt);
        }
        errdefer if (table_filter) |held| allocator_of(rt).free(held);
        const schema = try property(rt, options, "db");
        if (schema != undefined_value) {
            if (!value_module.is_string(schema)) {
                return throw_invalid_arg_type(
                    rt,
                    "The \"options.db\" argument must be a string.",
                );
            }
            temporary = string.equals_latin1(rt, schema, "temp");
        }
    }
    const snapshot = try take_snapshot(rt, db, table_filter, temporary);
    const state = field(rt, holder, "state");
    const made_holder = make_record(rt);
    set_field(rt, made_holder, "state", state);
    set_field(rt, made_holder, "dbHolder", holder);
    store_native(rt, made_holder, SessionNative, .{
        .db = db,
        .table_filter = table_filter,
        .temporary = temporary,
        .closed = false,
        .snapshot = snapshot,
    });
    const session_class = try node_shared.state_get(rt, state, "Session");
    const prototype = try property(rt, session_class, "prototype");
    const instance = object.create_object(rt, prototype);
    set_field(rt, made_holder, "instance", instance);
    const map = try node_shared.state_get(rt, state, "sessionHolders");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, made_holder });
    const sessions = field(rt, holder, "sessions");
    _ = try node_shared.array_push(rt, sessions, made_holder);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Returns the holder of the session a method was called on, refusing a
// closed session and a session whose database has closed, in node's order
// of the database first.
//
pub fn session_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_instance(rt, state, "sessionHolders", call.this);
    const session = native_of_holder(SessionNative, rt, holder);
    if (session.db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    if (session.closed) {
        return throw_invalid_state(rt, "session is not open");
    }
    assert(session.db.core_db != null);
    return holder;
}

//
// Returns whether two core values are the same for session purposes: the
// same kind and content, with an integer and a real of the same value
// counted the same, as SQLite compares them.
//
pub fn core_values_equal(left: core.Value, right: core.Value) bool {
    switch (left) {
        .null => return right == .null,
        .integer => |integer| {
            switch (right) {
                .integer => |other| return integer == other,
                .real => |real| return @as(f64, @floatFromInt(integer)) == real,
                else => return false,
            }
        },
        .real => |real| {
            switch (right) {
                .real => |other| return real == other,
                .integer => |integer| return real == @as(f64, @floatFromInt(integer)),
                else => return false,
            }
        },
        .text => |bytes| {
            switch (right) {
                .text => |other| return std.mem.eql(u8, bytes, other),
                else => return false,
            }
        },
        .blob => |bytes| {
            switch (right) {
                .blob => |other| return std.mem.eql(u8, bytes, other),
                else => return false,
            }
        },
    }
}

//
// Returns whether two rows name the same row of a table: their primary key
// columns hold equal values.
//
pub fn same_primary_key(
    columns: []const SnapshotColumn,
    left: []const core.Value,
    right: []const core.Value,
) bool {
    assert(left.len == columns.len);
    assert(right.len == columns.len);
    for (columns, 0..) |column, index| {
        if (column.pk_index == 0) {
            continue;
        }
        if (!core_values_equal(left[index], right[index])) {
            return false;
        }
    }
    return true;
}

//
// Appends a SQLite varint to a changeset being built: seven bits a byte,
// most significant group first, as the session format writes its counts
// and lengths.
//
pub fn append_varint(rt: *Runtime, out: *std.ArrayList(u8), value: u64) void {
    const gpa = allocator_of(rt);
    assert(value < (1 << 56));
    if (value < 0x80) {
        out.append(gpa, @intCast(value)) catch out_of_memory(rt);
        return;
    }
    var groups: [8]u8 = undefined;
    var count: usize = 0;
    var rest = value;
    while (rest > 0) {
        groups[count] = @intCast(rest & 0x7f);
        rest >>= 7;
        count += 1;
    }
    var index = count;
    while (index > 0) {
        index -= 1;
        var byte = groups[index];
        if (index > 0) {
            byte |= 0x80;
        }
        out.append(gpa, byte) catch out_of_memory(rt);
    }
    assert(count >= 2);
}

//
// Appends one value to a changeset record in the session format: a type
// byte, then an eight-byte integer or real, a length and bytes for text
// and blob, and no payload for null. An undefined value, for a column a
// patchset leaves out, is the zero type byte alone.
//
pub fn append_changeset_value(
    rt: *Runtime,
    out: *std.ArrayList(u8),
    value: ?core.Value,
) void {
    const gpa = allocator_of(rt);
    if (value == null) {
        out.append(gpa, 0) catch out_of_memory(rt);
        return;
    }
    switch (value.?) {
        .null => out.append(gpa, 5) catch out_of_memory(rt),
        .integer => |integer| {
            out.append(gpa, 1) catch out_of_memory(rt);
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(i64, &bytes, integer, .big);
            out.appendSlice(gpa, &bytes) catch out_of_memory(rt);
        },
        .real => |real| {
            out.append(gpa, 2) catch out_of_memory(rt);
            var bytes: [8]u8 = undefined;
            std.mem.writeInt(u64, &bytes, @bitCast(real), .big);
            out.appendSlice(gpa, &bytes) catch out_of_memory(rt);
        },
        .text => |bytes| {
            out.append(gpa, 3) catch out_of_memory(rt);
            append_varint(rt, out, bytes.len);
            out.appendSlice(gpa, bytes) catch out_of_memory(rt);
        },
        .blob => |bytes| {
            out.append(gpa, 4) catch out_of_memory(rt);
            append_varint(rt, out, bytes.len);
            out.appendSlice(gpa, bytes) catch out_of_memory(rt);
        },
    }
    assert(out.items.len > 0);
}

//
// One change a changeset records: its operation and the old and new rows,
// either of which is absent for an insert or a delete.
//
pub const Change = struct {
    //
    // The operation code: 18 insert, 23 update or 9 delete.
    //
    operation: u8,

    //
    // The row as the snapshot held it, for an update or a delete.
    //
    old_row: ?[]const core.Value,

    //
    // The row as the table holds it now, for an insert or an update.
    //
    new_row: ?[]const core.Value,
};

//
// Works out the changes between a snapshot table and the table as it stands
// now, matching rows by primary key. A table the snapshot does not hold
// gives an insert for every row; a table that has gone gives no changes,
// as a session records none for a dropped table.
//
pub fn table_changes(
    rt: *Runtime,
    before: ?*const SnapshotTable,
    now: ?*const SnapshotTable,
) []Change {
    const gpa = allocator_of(rt);
    var changes: std.ArrayList(Change) = .empty;
    if (now == null) {
        return changes.toOwnedSlice(gpa) catch out_of_memory(rt);
    }
    const current = now.?;
    if (before == null) {
        for (current.rows) |row| {
            changes.append(gpa, .{
                .operation = 18,
                .old_row = null,
                .new_row = row,
            }) catch out_of_memory(rt);
        }
        return changes.toOwnedSlice(gpa) catch out_of_memory(rt);
    }
    const earlier = before.?;
    for (earlier.rows) |old_row| {
        var match: ?[]const core.Value = null;
        for (current.rows) |new_row| {
            if (same_primary_key(current.columns, old_row, new_row)) {
                match = new_row;
                break;
            }
        }
        if (match == null) {
            changes.append(gpa, .{
                .operation = 9,
                .old_row = old_row,
                .new_row = null,
            }) catch out_of_memory(rt);
            continue;
        }
        var differs = false;
        for (current.columns, 0..) |_, index| {
            if (!core_values_equal(old_row[index], match.?[index])) {
                differs = true;
            }
        }
        if (differs) {
            changes.append(gpa, .{
                .operation = 23,
                .old_row = old_row,
                .new_row = match,
            }) catch out_of_memory(rt);
        }
    }
    for (current.rows) |new_row| {
        var found = false;
        for (earlier.rows) |old_row| {
            if (same_primary_key(current.columns, old_row, new_row)) {
                found = true;
                break;
            }
        }
        if (!found) {
            changes.append(gpa, .{
                .operation = 18,
                .old_row = null,
                .new_row = new_row,
            }) catch out_of_memory(rt);
        }
    }
    const owned = changes.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len <= earlier.rows.len + current.rows.len);
    return owned;
}

//
// Builds the changeset or patchset bytes of a session by comparing its
// snapshot with the tables as they stand, in the SQLite session format:
// a header per changed table, then a record per change.
//
pub fn build_changeset(rt: *Runtime, holder: Value, patchset: bool) Thrown![]u8 {
    const gpa = allocator_of(rt);
    const session = native_of_holder(SessionNative, rt, holder);
    var now = try take_snapshot(rt, session.db, session.table_filter, session.temporary);
    defer snapshot_deinit(rt, &now);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (now.tables) |*current| {
        var before: ?*const SnapshotTable = null;
        for (session.snapshot.tables) |*earlier| {
            if (std.mem.eql(u8, earlier.name, current.name)) {
                before = earlier;
            }
        }
        const changes = table_changes(rt, before, current);
        defer gpa.free(changes);
        if (changes.len == 0) {
            continue;
        }
        if (patchset) {
            out.append(gpa, 'P') catch out_of_memory(rt);
        } else {
            out.append(gpa, 'T') catch out_of_memory(rt);
        }
        append_varint(rt, &out, current.columns.len);
        for (current.columns) |column| {
            out.append(gpa, @intCast(column.pk_index)) catch out_of_memory(rt);
        }
        out.appendSlice(gpa, current.name) catch out_of_memory(rt);
        out.append(gpa, 0) catch out_of_memory(rt);
        for (changes) |change| {
            append_change(rt, &out, current, change, patchset);
        }
    }
    const owned = out.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len >= 0);
    return owned;
}

//
// Appends one change record to a changeset being built, in the form the
// session format gives an insert, an update or a delete in a changeset or
// a patchset.
//
pub fn append_change(
    rt: *Runtime,
    out: *std.ArrayList(u8),
    table: *const SnapshotTable,
    change: Change,
    patchset: bool,
) void {
    const gpa = allocator_of(rt);
    out.append(gpa, change.operation) catch out_of_memory(rt);
    out.append(gpa, 0) catch out_of_memory(rt);
    if (change.operation == 18) {
        for (change.new_row.?) |value| {
            append_changeset_value(rt, out, value);
        }
        return;
    }
    if (change.operation == 9) {
        if (patchset) {
            for (table.columns, 0..) |column, index| {
                if (column.pk_index > 0) {
                    append_changeset_value(rt, out, change.old_row.?[index]);
                }
            }
            return;
        }
        for (change.old_row.?) |value| {
            append_changeset_value(rt, out, value);
        }
        return;
    }
    assert(change.operation == 23);
    if (!patchset) {
        for (change.old_row.?) |value| {
            append_changeset_value(rt, out, value);
        }
    }
    for (table.columns, 0..) |_, index| {
        const old_value = change.old_row.?[index];
        const new_value = change.new_row.?[index];
        if (core_values_equal(old_value, new_value)) {
            append_changeset_value(rt, out, null);
        } else {
            append_changeset_value(rt, out, new_value);
        }
    }
}

//
// changeset(): the changes since the session started, in the SQLite
// changeset format, as a Uint8Array.
//
pub fn session_changeset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try session_holder(rt, call);
    const bytes = try build_changeset(rt, holder, false);
    defer allocator_of(rt).free(bytes);
    assert(value_module.is_object(holder));
    return uint8_array_from_bytes(rt, bytes);
}

//
// patchset(): the changes since the session started, in the SQLite
// patchset format, as a Uint8Array.
//
pub fn session_patchset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try session_holder(rt, call);
    const bytes = try build_changeset(rt, holder, true);
    defer allocator_of(rt).free(bytes);
    assert(value_module.is_object(holder));
    return uint8_array_from_bytes(rt, bytes);
}

//
// close(): ends the session and frees its snapshot, giving undefined
// back as node does, and refusing a session already closed.
//
pub fn session_close_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try session_holder(rt, call);
    const session = native_of_holder(SessionNative, rt, holder);
    session.closed = true;
    snapshot_deinit(rt, &session.snapshot);
    assert(session.closed);
    return undefined_value;
}

//
// A reader over changeset bytes: where it stands and the bytes, giving the
// varints, names and values the session format holds, and failing on bytes
// that do not parse as node fails on a malformed changeset.
//
pub const ChangesetReader = struct {
    //
    // The changeset bytes, borrowed.
    //
    bytes: []const u8,

    //
    // Where the reader stands in the bytes.
    //
    at: usize,
};

//
// Reads a varint from a changeset, or gives null when the bytes run out or
// the varint runs past the length the format allows.
//
pub fn read_varint(reader: *ChangesetReader) ?u64 {
    var value: u64 = 0;
    var count: usize = 0;
    while (reader.at < reader.bytes.len and count < 9) {
        const byte = reader.bytes[reader.at];
        reader.at += 1;
        count += 1;
        if (count == 9) {
            value = (value << 8) | byte;
            return value;
        }
        value = (value << 7) | (byte & 0x7f);
        if (byte & 0x80 == 0) {
            return value;
        }
    }
    return null;
}

//
// Reads one value from a changeset record, giving an owned core value, or
// null for the undefined marker and for bytes that do not parse, which the
// caller tells apart by whether the reader moved. The undefined marker is
// reported through `undefined`.
//
pub fn read_changeset_value(
    rt: *Runtime,
    reader: *ChangesetReader,
    is_undefined: *bool,
) ?core.Value {
    const gpa = allocator_of(rt);
    is_undefined.* = false;
    if (reader.at >= reader.bytes.len) {
        return null;
    }
    const kind = reader.bytes[reader.at];
    reader.at += 1;
    switch (kind) {
        0 => {
            is_undefined.* = true;
            return .null;
        },
        1 => {
            if (reader.at + 8 > reader.bytes.len) {
                return null;
            }
            const integer = std.mem.readInt(i64, reader.bytes[reader.at..][0..8], .big);
            reader.at += 8;
            return .{ .integer = integer };
        },
        2 => {
            if (reader.at + 8 > reader.bytes.len) {
                return null;
            }
            const bits = std.mem.readInt(u64, reader.bytes[reader.at..][0..8], .big);
            reader.at += 8;
            return .{ .real = @bitCast(bits) };
        },
        3, 4 => {
            const length = read_varint(reader) orelse return null;
            if (reader.at + length > reader.bytes.len) {
                return null;
            }
            const slice = reader.bytes[reader.at..][0..@intCast(length)];
            reader.at += @intCast(length);
            const owned = gpa.dupe(u8, slice) catch out_of_memory(rt);
            if (kind == 3) {
                return .{ .text = owned };
            }
            return .{ .blob = owned };
        },
        5 => return .null,
        else => return null,
    }
}

//
// One record read from a changeset: its operation and its values, with a
// flag per value for the undefined marker. An update in a changeset holds
// the old record then the new; a patchset delete holds the key alone.
//
pub const ChangesetRecord = struct {
    //
    // The operation code: 18 insert, 23 update or 9 delete.
    //
    operation: u8,

    //
    // The record values, owned.
    //
    values: []core.Value,

    //
    // Whether each value was the undefined marker.
    //
    undefined: []bool,
};

//
// Frees a changeset record's values.
//
pub fn changeset_record_deinit(rt: *Runtime, record: *ChangesetRecord) void {
    const gpa = allocator_of(rt);
    for (record.values) |value| {
        core.value_deinit(gpa, value);
    }
    gpa.free(record.values);
    gpa.free(record.undefined);
    record.values = &.{};
    assert(record.values.len == 0);
}

//
// The outcome of applying one changeset record: applied, skipped by the
// conflict answer, or aborted, which rolls the whole changeset back and
// gives false.
//
pub const ApplyOutcome = enum {
    applied,
    skipped,
    aborted,
};

//
// applyChangeset(changeset[, options]): applies a changeset or patchset to
// the database, calling the filter for each table and onConflict for each
// conflict, and gives whether it applied. The work runs under a savepoint,
// so an abort leaves the database as it was.
//
pub fn database_apply_changeset_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    const changeset = argument(call, 0);
    if (!is_uint8_array(changeset)) {
        return throw_invalid_arg_type(
            rt,
            "The \"changeset\" argument must be a Uint8Array.",
        );
    }
    const options = argument(call, 1);
    var filter = undefined_value;
    var on_conflict = undefined_value;
    if (options != undefined_value) {
        if (!node_shared.has_object_type(options)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options\" argument must be an object.",
            );
        }
        filter = try property(rt, options, "filter");
        if (filter != undefined_value and !is_function(filter)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options.filter\" argument must be a function.",
            );
        }
        on_conflict = try property(rt, options, "onConflict");
        if (on_conflict != undefined_value and !is_function(on_conflict)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options.onConflict\" argument must be a function.",
            );
        }
    }
    const bytes = uint8_bytes(rt, changeset);
    defer allocator_of(rt).free(bytes);
    assert(db.core_db != null);
    db.core_db.?.exec("SAVEPOINT jsn_apply_changeset") catch {
        return throw_core_error(rt, db);
    };
    const applied = apply_changeset_bytes(rt, holder, bytes, filter, on_conflict) catch {
        db.core_db.?.exec("ROLLBACK TO jsn_apply_changeset") catch {};
        db.core_db.?.exec("RELEASE jsn_apply_changeset") catch {};
        return error.Thrown;
    };
    if (!applied) {
        db.core_db.?.exec("ROLLBACK TO jsn_apply_changeset") catch {};
        db.core_db.?.exec("RELEASE jsn_apply_changeset") catch {};
        return false_value;
    }
    db.core_db.?.exec("RELEASE jsn_apply_changeset") catch {
        return throw_core_error(rt, db);
    };
    try persist_if_dirty(rt, holder);
    return true_value;
}

//
// Applies changeset bytes table by table, giving false when a conflict
// aborts and throwing the malformed error node throws on bytes that do not
// parse.
//
pub fn apply_changeset_bytes(
    rt: *Runtime,
    holder: Value,
    bytes: []const u8,
    filter: Value,
    on_conflict: Value,
) Thrown!bool {
    const gpa = allocator_of(rt);
    var reader: ChangesetReader = .{ .bytes = bytes, .at = 0 };
    while (reader.at < bytes.len) {
        const marker = bytes[reader.at];
        reader.at += 1;
        if (marker != 'T' and marker != 'P') {
            return throw_sqlite(rt, 11, "database disk image is malformed");
        }
        const patchset = marker == 'P';
        const column_count = read_varint(&reader) orelse {
            return throw_sqlite(rt, 11, "database disk image is malformed");
        };
        if (column_count == 0 or column_count > 10000) {
            return throw_sqlite(rt, 11, "database disk image is malformed");
        }
        if (reader.at + column_count > bytes.len) {
            return throw_sqlite(rt, 11, "database disk image is malformed");
        }
        const pk_flags = bytes[reader.at..][0..@intCast(column_count)];
        reader.at += @intCast(column_count);
        const name_end = std.mem.indexOfScalarPos(u8, bytes, reader.at, 0) orelse {
            return throw_sqlite(rt, 11, "database disk image is malformed");
        };
        const table_name = bytes[reader.at..name_end];
        reader.at = name_end + 1;
        var wanted = true;
        if (is_function(filter)) {
            const answer = try call_value(
                rt,
                filter,
                undefined_value,
                &.{string.string_from_wtf8(rt, table_name)},
            );
            wanted = conversions.to_boolean(answer);
        }
        const table = try snapshot_table(rt, native_of_holder(DbNative, rt, holder), table_name);
        var table_snapshot: ?SnapshotTable = table;
        defer if (table_snapshot) |*held| {
            snapshot_table_deinit(rt, held);
        };
        while (reader.at < bytes.len) {
            const operation = bytes[reader.at];
            if (operation != 18 and operation != 23 and operation != 9) {
                break;
            }
            reader.at += 1;
            if (reader.at >= bytes.len) {
                return throw_sqlite(rt, 11, "database disk image is malformed");
            }
            reader.at += 1;
            var record = try read_changeset_record(
                rt,
                &reader,
                operation,
                @intCast(column_count),
                pk_flags,
                patchset,
            );
            defer changeset_record_deinit(rt, &record);
            if (!wanted) {
                continue;
            }
            if (table_snapshot == null) {
                var message: errors.MessageText = .empty;
                defer message.deinit(runtime_state.system_allocator(rt));
                errors.append_text(rt, &message, "no such table: ");
                errors.append_text(rt, &message, table_name);
                const made = try make_sqlite_error(rt, 1, "no such table");
                try set_property(rt, made, "message", node_crypto.message_value(rt, &message));
                return runtime_state.throw_value(rt, made);
            }
            const outcome = try apply_record(
                rt,
                holder,
                &table_snapshot.?,
                &record,
                patchset,
                on_conflict,
            );
            if (outcome == .aborted) {
                return false;
            }
            assert(outcome == .applied or outcome == .skipped);
        }
        _ = gpa;
    }
    assert(reader.at == bytes.len);
    return true;
}

//
// Reads one record's values from a changeset: the new record of an insert,
// the old of a delete, both of a changeset update, the new alone of a
// patchset update and the key alone of a patchset delete.
//
pub fn read_changeset_record(
    rt: *Runtime,
    reader: *ChangesetReader,
    operation: u8,
    column_count: usize,
    pk_flags: []const u8,
    patchset: bool,
) Thrown!ChangesetRecord {
    const gpa = allocator_of(rt);
    var count = column_count;
    if (operation == 23 and !patchset) {
        count = column_count * 2;
    }
    if (operation == 9 and patchset) {
        count = 0;
        for (pk_flags) |flag| {
            if (flag > 0) {
                count += 1;
            }
        }
    }
    const values = gpa.alloc(core.Value, count) catch out_of_memory(rt);
    errdefer gpa.free(values);
    const undefined_flags = gpa.alloc(bool, count) catch out_of_memory(rt);
    errdefer gpa.free(undefined_flags);
    var index: usize = 0;
    while (index < count) : (index += 1) {
        var is_undefined = false;
        const value = read_changeset_value(rt, reader, &is_undefined) orelse {
            var filled: usize = 0;
            while (filled < index) : (filled += 1) {
                core.value_deinit(gpa, values[filled]);
            }
            return throw_sqlite(rt, 11, "database disk image is malformed");
        };
        values[index] = value;
        undefined_flags[index] = is_undefined;
    }
    assert(values.len == count);
    return .{
        .operation = operation,
        .values = values,
        .undefined = undefined_flags,
    };
}

//
// Calls onConflict for a conflict kind and gives its answer: omit, replace
// or abort, with abort the answer when no callback was given, as node's
// default is. An answer outside the three is node's misuse error.
//
pub fn conflict_answer(rt: *Runtime, on_conflict: Value, kind: i32) Thrown!i32 {
    assert(kind >= 1);
    assert(kind <= 5);
    if (!is_function(on_conflict)) {
        return 2;
    }
    const answer = try call_value(
        rt,
        on_conflict,
        undefined_value,
        &.{value_module.from_number(@floatFromInt(kind))},
    );
    if (!value_module.is_number(answer)) {
        return throw_sqlite(rt, 21, "bad parameter or other API misuse");
    }
    const code = value_module.to_number_unchecked(answer);
    if (code != 0 and code != 1 and code != 2) {
        return throw_sqlite(rt, 21, "bad parameter or other API misuse");
    }
    const result: i32 = @intFromFloat(code);
    assert(result >= 0);
    return result;
}

//
// Builds the WHERE clause that names a row by its primary key, with a
// placeholder per key column, in an owned slice the caller frees. The key
// values are collected in `bindings` in the same order.
//
pub fn primary_key_where(
    rt: *Runtime,
    table: *const SnapshotTable,
    key_values: []const core.Value,
    bindings: *std.ArrayList(core.Value),
) []u8 {
    const gpa = allocator_of(rt);
    var sql: std.ArrayList(u8) = .empty;
    var first = true;
    for (table.columns, 0..) |column, index| {
        if (column.pk_index == 0) {
            continue;
        }
        if (first) {
            sql.appendSlice(gpa, " WHERE ") catch out_of_memory(rt);
            first = false;
        } else {
            sql.appendSlice(gpa, " AND ") catch out_of_memory(rt);
        }
        const quoted = quoted_identifier(rt, column.name);
        defer gpa.free(quoted);
        sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
        sql.appendSlice(gpa, " IS ?") catch out_of_memory(rt);
        bindings.append(gpa, key_values[index]) catch out_of_memory(rt);
    }
    const owned = sql.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len > 0);
    return owned;
}

//
// Runs one SQL statement on the core with bindings, giving whether it
// succeeded. A constraint failure is reported through `constraint` so the
// caller can ask onConflict, and any other failure throws as node throws
// it, a foreign key failure included.
//
pub fn core_execute(
    rt: *Runtime,
    db: *DbNative,
    sql: []const u8,
    bindings: []const core.Value,
    constraint: *bool,
) Thrown!bool {
    const gpa = allocator_of(rt);
    constraint.* = false;
    assert(db.core_db != null);
    const stmt = db.core_db.?.prepare(sql) catch {
        return throw_core_error(rt, db);
    };
    defer stmt.destroy();
    for (bindings, 0..) |binding, index| {
        const cloned = core.value_clone(gpa, binding) catch out_of_memory(rt);
        stmt.bind(index + 1, cloned) catch {
            return throw_core_error(rt, db);
        };
    }
    while (true) {
        const ready = stmt.step() catch {
            if (db.core_db.?.take_error()) |info| {
                defer gpa.free(info.message);
                if ((info.code & 0xff) == 19 and info.code != 787) {
                    constraint.* = true;
                    return false;
                }
                const made = try make_sqlite_error(rt, info.code, info.message);
                return runtime_state.throw_value(rt, made);
            }
            return throw_core_error(rt, db);
        };
        if (!ready) {
            break;
        }
    }
    assert(!constraint.*);
    return true;
}

//
// Applies one changeset record to its table: an insert, an update or a
// delete, checking the row it names against the record first and asking
// onConflict where they disagree, as node's apply does.
//
pub fn apply_record(
    rt: *Runtime,
    holder: Value,
    table: *const SnapshotTable,
    record: *const ChangesetRecord,
    patchset: bool,
    on_conflict: Value,
) Thrown!ApplyOutcome {
    const gpa = allocator_of(rt);
    const db = native_of_holder(DbNative, rt, holder);
    const column_count = table.columns.len;
    if (record.operation == 18) {
        const existing = try find_row(rt, db, table, record.values);
        if (existing) |row| {
            core_rows_deinit(rt, row);
            const answer = try conflict_answer(rt, on_conflict, 3);
            if (answer == 0) {
                return .skipped;
            }
            if (answer == 2) {
                return .aborted;
            }
            return insert_row(rt, db, table, record.values, true, on_conflict);
        }
        return insert_row(rt, db, table, record.values, false, on_conflict);
    }
    if (record.operation == 9) {
        var key_values = record.values;
        var expanded: ?[]core.Value = null;
        defer if (expanded) |held| gpa.free(held);
        if (patchset) {
            expanded = expand_patchset_delete(rt, table, record.values);
            key_values = expanded.?;
        }
        const existing = try find_row(rt, db, table, key_values);
        if (existing == null) {
            const answer = try conflict_answer(rt, on_conflict, 2);
            if (answer == 2) {
                return .aborted;
            }
            return .skipped;
        }
        const rows = existing.?;
        defer core_rows_deinit(rt, rows);
        if (!patchset and !rows_equal(record.values, rows[0])) {
            const answer = try conflict_answer(rt, on_conflict, 1);
            if (answer == 0) {
                return .skipped;
            }
            if (answer == 2) {
                return .aborted;
            }
        }
        return delete_row(rt, db, table, key_values);
    }
    assert(record.operation == 23);
    const old_values = if (patchset) record.values else record.values[0..column_count];
    const new_values = if (patchset) record.values else record.values[column_count..];
    const new_undefined = if (patchset)
        record.undefined
    else
        record.undefined[column_count..];
    const existing = try find_row(rt, db, table, old_values);
    if (existing == null) {
        const answer = try conflict_answer(rt, on_conflict, 2);
        if (answer == 0) {
            return .skipped;
        }
        if (answer == 2) {
            return .aborted;
        }
        var full = gpa.alloc(core.Value, column_count) catch out_of_memory(rt);
        defer gpa.free(full);
        for (0..column_count) |index| {
            full[index] = new_values[index];
        }
        return insert_row(rt, db, table, full, false, on_conflict);
    }
    const rows = existing.?;
    defer core_rows_deinit(rt, rows);
    if (!patchset and !rows_equal(old_values, rows[0])) {
        const answer = try conflict_answer(rt, on_conflict, 1);
        if (answer == 0) {
            return .skipped;
        }
        if (answer == 2) {
            return .aborted;
        }
    }
    return update_row(rt, db, table, old_values, new_values, new_undefined, on_conflict);
}

//
// Returns whether two rows hold equal values in every column.
//
pub fn rows_equal(left: []const core.Value, right: []const core.Value) bool {
    if (left.len != right.len) {
        return false;
    }
    for (left, 0..) |value, index| {
        if (!core_values_equal(value, right[index])) {
            return false;
        }
    }
    assert(left.len == right.len);
    return true;
}

//
// Expands a patchset delete record, which holds the key values alone, to a
// full row of values with null elsewhere, so the row can be found by key.
//
pub fn expand_patchset_delete(
    rt: *Runtime,
    table: *const SnapshotTable,
    key_values: []const core.Value,
) []core.Value {
    const gpa = allocator_of(rt);
    const full = gpa.alloc(core.Value, table.columns.len) catch out_of_memory(rt);
    for (full) |*value| {
        value.* = .null;
    }
    var at: usize = 0;
    for (table.columns, 0..) |column, index| {
        if (column.pk_index > 0) {
            full[index] = key_values[at];
            at += 1;
        }
    }
    assert(at == key_values.len);
    return full;
}

//
// Finds the row a record names by primary key, giving its rows or null
// when the table holds no such row.
//
pub fn find_row(
    rt: *Runtime,
    db: *DbNative,
    table: *const SnapshotTable,
    key_values: []const core.Value,
) Thrown!?[][]core.Value {
    const gpa = allocator_of(rt);
    var bindings: std.ArrayList(core.Value) = .empty;
    defer bindings.deinit(gpa);
    const where = primary_key_where(rt, table, key_values, &bindings);
    defer gpa.free(where);
    const quoted = quoted_identifier(rt, table.name);
    defer gpa.free(quoted);
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(gpa);
    sql.appendSlice(gpa, "SELECT * FROM ") catch out_of_memory(rt);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    sql.appendSlice(gpa, where) catch out_of_memory(rt);
    const rows = try core_query(rt, db, sql.items, bindings.items);
    if (rows.len == 0) {
        core_rows_deinit(rt, rows);
        return null;
    }
    assert(rows.len >= 1);
    return rows;
}

//
// Inserts a record's row, replacing the row of the same key when asked, and
// asking onConflict when a constraint refuses it.
//
pub fn insert_row(
    rt: *Runtime,
    db: *DbNative,
    table: *const SnapshotTable,
    values: []const core.Value,
    replace: bool,
    on_conflict: Value,
) Thrown!ApplyOutcome {
    const gpa = allocator_of(rt);
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(gpa);
    if (replace) {
        sql.appendSlice(gpa, "INSERT OR REPLACE INTO ") catch out_of_memory(rt);
    } else {
        sql.appendSlice(gpa, "INSERT INTO ") catch out_of_memory(rt);
    }
    const quoted = quoted_identifier(rt, table.name);
    defer gpa.free(quoted);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    sql.appendSlice(gpa, " VALUES (") catch out_of_memory(rt);
    for (values, 0..) |_, index| {
        if (index > 0) {
            sql.append(gpa, ',') catch out_of_memory(rt);
        }
        sql.append(gpa, '?') catch out_of_memory(rt);
    }
    sql.append(gpa, ')') catch out_of_memory(rt);
    var constraint = false;
    const done = try core_execute(rt, db, sql.items, values, &constraint);
    if (done) {
        return .applied;
    }
    assert(constraint);
    const answer = try conflict_answer(rt, on_conflict, 4);
    if (answer == 0) {
        return .skipped;
    }
    if (answer == 2) {
        return .aborted;
    }
    if (replace) {
        return .skipped;
    }
    return insert_row(rt, db, table, values, true, on_conflict);
}

//
// Deletes the row a record names by primary key.
//
pub fn delete_row(
    rt: *Runtime,
    db: *DbNative,
    table: *const SnapshotTable,
    key_values: []const core.Value,
) Thrown!ApplyOutcome {
    const gpa = allocator_of(rt);
    var bindings: std.ArrayList(core.Value) = .empty;
    defer bindings.deinit(gpa);
    const where = primary_key_where(rt, table, key_values, &bindings);
    defer gpa.free(where);
    const quoted = quoted_identifier(rt, table.name);
    defer gpa.free(quoted);
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(gpa);
    sql.appendSlice(gpa, "DELETE FROM ") catch out_of_memory(rt);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    sql.appendSlice(gpa, where) catch out_of_memory(rt);
    var constraint = false;
    _ = try core_execute(rt, db, sql.items, bindings.items, &constraint);
    assert(!constraint);
    return .applied;
}

//
// Updates the row a record names, setting each column the record gives a
// value for and leaving the undefined ones as they stand, and asking
// onConflict when a constraint refuses it.
//
pub fn update_row(
    rt: *Runtime,
    db: *DbNative,
    table: *const SnapshotTable,
    key_values: []const core.Value,
    new_values: []const core.Value,
    new_undefined: []const bool,
    on_conflict: Value,
) Thrown!ApplyOutcome {
    const gpa = allocator_of(rt);
    var bindings: std.ArrayList(core.Value) = .empty;
    defer bindings.deinit(gpa);
    var sql: std.ArrayList(u8) = .empty;
    defer sql.deinit(gpa);
    sql.appendSlice(gpa, "UPDATE ") catch out_of_memory(rt);
    const quoted = quoted_identifier(rt, table.name);
    defer gpa.free(quoted);
    sql.appendSlice(gpa, quoted) catch out_of_memory(rt);
    sql.appendSlice(gpa, " SET ") catch out_of_memory(rt);
    var first = true;
    for (table.columns, 0..) |column, index| {
        if (new_undefined[index]) {
            continue;
        }
        if (!first) {
            sql.appendSlice(gpa, ", ") catch out_of_memory(rt);
        }
        first = false;
        const column_quoted = quoted_identifier(rt, column.name);
        defer gpa.free(column_quoted);
        sql.appendSlice(gpa, column_quoted) catch out_of_memory(rt);
        sql.appendSlice(gpa, " = ?") catch out_of_memory(rt);
        bindings.append(gpa, new_values[index]) catch out_of_memory(rt);
    }
    if (first) {
        return .applied;
    }
    const where = primary_key_where(rt, table, key_values, &bindings);
    defer gpa.free(where);
    sql.appendSlice(gpa, where) catch out_of_memory(rt);
    var constraint = false;
    const done = try core_execute(rt, db, sql.items, bindings.items, &constraint);
    if (done) {
        return .applied;
    }
    assert(constraint);
    const answer = try conflict_answer(rt, on_conflict, 4);
    if (answer == 0) {
        return .skipped;
    }
    if (answer == 2) {
        return .aborted;
    }
    return .skipped;
}

//
// createTagStore([maxSize]): makes a SQLTagStore caching prepared
// statements for template literals, holding at most maxSize of them, a
// thousand by default.
//
pub fn database_create_tag_store_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try open_db_holder(rt, call);
    const db = native_of_holder(DbNative, rt, holder);
    var capacity: u64 = 1000;
    const max_size = argument(call, 0);
    if (max_size != undefined_value) {
        if (!value_module.is_number(max_size)) {
            return throw_invalid_arg_type(
                rt,
                "The \"maxSize\" argument must be a positive integer.",
            );
        }
        const number = value_module.to_number_unchecked(max_size);
        if (@floor(number) != number or number <= 0 or number > 1000000000) {
            return throw_coded(
                rt,
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The \"maxSize\" argument must be a positive integer.",
            );
        }
        capacity = @intFromFloat(number);
    }
    const state = field(rt, holder, "state");
    const made_holder = make_record(rt);
    set_field(rt, made_holder, "state", state);
    set_field(rt, made_holder, "dbHolder", holder);
    set_field(rt, made_holder, "dbInstance", field(rt, holder, "instance"));
    set_field(rt, made_holder, "cache", try node_shared.make_map(rt));
    set_field(rt, made_holder, "order", node_shared.make_array(rt));
    store_native(rt, made_holder, TagStoreNative, .{
        .db = db,
        .capacity = capacity,
    });
    const tag_class = try node_shared.state_get(rt, state, "SQLTagStore");
    const prototype = try property(rt, tag_class, "prototype");
    const instance = object.create_object(rt, prototype);
    set_field(rt, made_holder, "instance", instance);
    define_instance_getter(rt, instance, made_holder, "capacity", tag_capacity_getter);
    define_instance_getter(rt, instance, made_holder, "db", tag_db_getter);
    define_instance_getter(rt, instance, made_holder, "size", tag_size_getter);
    const map = try node_shared.state_get(rt, state, "tagHolders");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, made_holder });
    assert(value_module.is_object(instance));
    return instance;
}

//
// The capacity getter of a tag store: the most statements it caches.
//
pub fn tag_capacity_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const tag = native_of_holder(TagStoreNative, rt, holder);
    assert(tag.capacity > 0);
    return value_module.from_number(@floatFromInt(tag.capacity));
}

//
// The db getter of a tag store: the database it prepares on.
//
pub fn tag_db_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const instance = field(rt, holder, "dbInstance");
    assert(value_module.is_object(instance));
    return instance;
}

//
// The size getter of a tag store: how many statements it caches now.
//
pub fn tag_size_getter(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const cache = field(rt, holder, "cache");
    const size = try property(rt, cache, "size");
    assert(value_module.is_number(size));
    return size;
}

//
// Returns the holder of the tag store a method was called on, refusing a
// foreign `this` and a store whose database has closed.
//
pub fn tag_holder(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const holder = try holder_of_instance(rt, state, "tagHolders", call.this);
    const tag = native_of_holder(TagStoreNative, rt, holder);
    if (tag.db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    assert(tag.db.core_db != null);
    return holder;
}

//
// Reads a tag store call: the template strings array and the values to
// bind, giving the SQL text with a placeholder per value in an owned slice
// the caller frees. The first argument must be an array of strings, as a
// template literal gives.
//
pub fn read_tag_template(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown![]u8 {
    const gpa = allocator_of(rt);
    const strings = argument(call, 0);
    if (!object.is_array(strings)) {
        return throw_invalid_arg_type(
            rt,
            "First argument must be an array of strings (template literal).",
        );
    }
    const count = try node_shared.array_length(rt, strings);
    var sql: std.ArrayList(u8) = .empty;
    errdefer sql.deinit(gpa);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const part = try node_shared.array_at(rt, strings, index);
        if (!value_module.is_string(part)) {
            sql.deinit(gpa);
            return throw_invalid_arg_type(
                rt,
                "First argument must be an array of strings (template literal).",
            );
        }
        var bytes = text_bytes(rt, part);
        defer bytes.deinit(gpa);
        sql.appendSlice(gpa, bytes.items) catch out_of_memory(rt);
        if (index + 1 < count) {
            sql.append(gpa, '?') catch out_of_memory(rt);
        }
    }
    const owned = sql.toOwnedSlice(gpa) catch out_of_memory(rt);
    assert(owned.len >= 0);
    return owned;
}

//
// Gives the statement holder a tag store call runs: the cached statement
// for the SQL text, prepared and cached when the cache does not hold it,
// with the oldest statement evicted and finalized past the capacity. The
// cache is keyed by the SQL text, where node keys it by the template
// literal itself, which docs/sqlite.md records.
//
pub fn tag_statement_holder(
    rt: *Runtime,
    holder: Value,
    sql: []const u8,
) Thrown!Value {
    const tag = native_of_holder(TagStoreNative, rt, holder);
    const cache = field(rt, holder, "cache");
    const key = string.string_from_wtf8(rt, sql);
    const cached = try node_shared.call_map(rt, cache, "get", &.{key});
    if (value_module.is_object(cached)) {
        const stmt = native_of_holder(StatementNative, rt, cached);
        if (stmt.core_stmt != null) {
            return cached;
        }
        _ = try node_shared.call_map(rt, cache, "delete", &.{key});
    }
    const db_holder_value = field(rt, holder, "dbHolder");
    const instance = try prepare_statement(rt, db_holder_value, sql);
    const state = field(rt, holder, "state");
    const stmt_holder = try holder_of_instance(rt, state, "stmtHolders", instance);
    _ = try node_shared.call_map(rt, cache, "set", &.{ key, stmt_holder });
    const order = field(rt, holder, "order");
    _ = try node_shared.array_push(rt, order, key);
    const size = try property(rt, cache, "size");
    if (value_module.is_number(size) and
        value_module.to_number_unchecked(size) > @as(f64, @floatFromInt(tag.capacity)))
    {
        const oldest = try node_shared.array_remove_at(rt, order, 0);
        const evicted = try node_shared.call_map(rt, cache, "get", &.{oldest});
        _ = try node_shared.call_map(rt, cache, "delete", &.{oldest});
        if (value_module.is_object(evicted)) {
            const stmt = native_of_holder(StatementNative, rt, evicted);
            if (stmt.core_stmt) |core_stmt| {
                core_stmt.destroy();
                stmt.core_stmt = null;
            }
        }
    }
    assert(value_module.is_object(stmt_holder));
    return stmt_holder;
}

//
// Runs one tag store form: get, all, run or iterate, named by `form`, over
// the cached statement for the template, binding the template values.
//
pub fn tag_store_run(
    rt: *Runtime,
    call: *const NativeCall,
    form: []const u8,
) Thrown!Value {
    const holder = try tag_holder(rt, call);
    const sql = try read_tag_template(rt, call);
    defer allocator_of(rt).free(sql);
    const stmt_holder = try tag_statement_holder(rt, holder, sql);
    const values = if (call.arguments.len > 1) call.arguments[1..] else &.{};
    assert(form.len > 0);
    if (std.mem.eql(u8, form, "get")) {
        return statement_get_with(rt, stmt_holder, values);
    }
    if (std.mem.eql(u8, form, "all")) {
        return statement_all_with(rt, stmt_holder, values);
    }
    if (std.mem.eql(u8, form, "run")) {
        return statement_run_with(rt, stmt_holder, values);
    }
    return statement_iterate_with(rt, stmt_holder, values);
}

//
// The get form of a tag store: the first row of the template query.
//
pub fn tag_get_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_store_run(rt, call, "get");
}

//
// The all form of a tag store: every row of the template query.
//
pub fn tag_all_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_store_run(rt, call, "all");
}

//
// The run form of a tag store: the changes object of the template
// statement.
//
pub fn tag_run_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_store_run(rt, call, "run");
}

//
// The iterate form of a tag store: an iterator over the template query's
// rows.
//
pub fn tag_iterate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return tag_store_run(rt, call, "iterate");
}

//
// The clear form of a tag store: finalizes and forgets every cached
// statement, giving undefined back as node does.
//
pub fn tag_clear_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = try tag_holder(rt, call);
    const cache = field(rt, holder, "cache");
    const order = field(rt, holder, "order");
    const count = try node_shared.array_length(rt, order);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, order, index);
        const cached = try node_shared.call_map(rt, cache, "get", &.{key});
        if (value_module.is_object(cached)) {
            const stmt = native_of_holder(StatementNative, rt, cached);
            if (stmt.core_stmt) |core_stmt| {
                core_stmt.destroy();
                stmt.core_stmt = null;
            }
        }
    }
    _ = try node_shared.call_map(rt, cache, "clear", &.{});
    set_field(rt, holder, "order", node_shared.make_array(rt));
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// The SQLTagStore constructor, which node does not export and refuses to
// construct directly, as its other classes refuse.
//
pub fn tag_store_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    return throw_coded(rt, "Error", "ERR_ILLEGAL_CONSTRUCTOR", "Illegal constructor");
}

//
// backup(sourceDb, path[, options]): checks the arguments as node checks
// them, synchronously, then gives a promise for the page count, the copy
// itself running as a microtask so progress is reported after the call
// returns, as node's backup reports it from its worker.
//
pub fn backup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const source = argument(call, 0);
    if (!value_module.is_object(source)) {
        return throw_invalid_arg_type(
            rt,
            "The \"sourceDb\" argument must be an instance of Database.",
        );
    }
    const map = try node_shared.state_get(rt, state, "dbHolders");
    const holder = try node_shared.call_weak_map(rt, map, "get", &.{source});
    if (!value_module.is_object(holder)) {
        return throw_invalid_arg_type(
            rt,
            "The \"sourceDb\" argument must be an instance of Database.",
        );
    }
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    var path_arg = try read_path_arg(rt, state, "path", argument(call, 1));
    errdefer path_arg_deinit(rt, &path_arg);
    const options = argument(call, 2);
    var rate: u64 = 100;
    var progress = undefined_value;
    if (options != undefined_value) {
        if (!node_shared.has_object_type(options)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options\" argument must be an object.",
            );
        }
        const rate_value = try property(rt, options, "rate");
        if (rate_value != undefined_value) {
            if (!value_module.is_number(rate_value) or
                @floor(value_module.to_number_unchecked(rate_value)) !=
                    value_module.to_number_unchecked(rate_value))
            {
                return throw_invalid_arg_type(
                    rt,
                    "The \"options.rate\" argument must be an integer.",
                );
            }
            const number = value_module.to_number_unchecked(rate_value);
            if (number <= 0) {
                return throw_coded(
                    rt,
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The \"options.rate\" argument must be a positive integer.",
                );
            }
            rate = @intFromFloat(number);
        }
        progress = try property(rt, options, "progress");
        if (progress != undefined_value and !is_function(progress)) {
            return throw_invalid_arg_type(
                rt,
                "The \"options.progress\" argument must be a function.",
            );
        }
    }
    const task = make_record(rt);
    set_field(rt, task, "state", state);
    set_field(rt, task, "dbHolder", holder);
    set_field(rt, task, "progress", progress);
    set_field_number(rt, task, "rate", @floatFromInt(rate));
    set_field(rt, task, "path", string.string_from_wtf8(rt, path_arg.path));
    set_field_bool(rt, task, "toFile", path_arg.kind == .file);
    path_arg_deinit(rt, &path_arg);
    const work = make_closure(rt, backup_task_body, "", 0, task);
    const resolved = try node_crypto.promise_resolve_value(rt, undefined_value);
    const promise_value = try node_shared.call_method(rt, resolved, "then", &.{work});
    assert(value_module.is_object(promise_value));
    return promise_value;
}

//
// The backup copy itself, run as a microtask: writes the serialized image
// to the target file a rate of pages at a time, calling progress with the
// pages remaining after each part but the last, and gives the page count.
// A target holding bytes that are not a database image is refused as node
// refuses it, and a progress callback that throws rejects the promise.
//
pub fn backup_task_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = allocator_of(rt);
    const task = held_of(call);
    const holder = field(rt, task, "dbHolder");
    const db = native_of_holder(DbNative, rt, holder);
    if (db.core_db == null) {
        return throw_invalid_state(rt, "database is not open");
    }
    const image = db.core_db.?.serialize(gpa) catch {
        return throw_core_error(rt, db);
    };
    defer gpa.free(image);
    var page_size: usize = 4096;
    if (image.len >= 18) {
        const held = std.mem.readInt(u16, image[16..18], .big);
        if (held == 1) {
            page_size = 65536;
        } else if (held >= 512) {
            page_size = held;
        }
    }
    const pages = (image.len + page_size - 1) / page_size;
    if (!field_bool(rt, task, "toFile")) {
        return value_module.from_number(@floatFromInt(pages));
    }
    var path_bytes = text_bytes(rt, field(rt, task, "path"));
    defer path_bytes.deinit(gpa);
    if (try read_database_file(rt, path_bytes.items)) |existing| {
        defer gpa.free(existing);
        if (existing.len > 0 and !std.mem.startsWith(u8, existing, "SQLite format 3\x00")) {
            return throw_sqlite(rt, 26, "file is not a database");
        }
    }
    var fd: i64 = 0;
    const flags = platform_module.file_open_write | platform_module.file_open_create |
        platform_module.file_open_truncate;
    const code = platform_module.file_open(&rt.platform, path_bytes.items, flags, 0o666, &fd);
    if (code != 0) {
        return throw_sqlite(rt, 14, "unable to open database file");
    }
    defer _ = platform_module.file_close(&rt.platform, fd);
    const rate: usize = @intFromFloat(field_number(rt, task, "rate"));
    const progress = field(rt, task, "progress");
    var written_pages: usize = 0;
    while (written_pages < pages) {
        const part = @min(rate, pages - written_pages);
        const start = written_pages * page_size;
        const end = @min(image.len, start + part * page_size);
        var at = start;
        while (at < end) {
            var count: u32 = 0;
            const write_code = platform_module.file_write(
                &rt.platform,
                fd,
                image[at..end],
                -1,
                &count,
            );
            if (write_code != 0 or count == 0) {
                return throw_sqlite(rt, 14, "unable to open database file");
            }
            at += count;
        }
        written_pages += part;
        if (written_pages < pages and is_function(progress)) {
            const info = object.create_plain_object(rt);
            const total = value_module.from_number(@floatFromInt(pages));
            node_shared.define_data(rt, info, "totalPages", total, attribute.default_data);
            const remaining = value_module.from_number(
                @floatFromInt(pages - written_pages),
            );
            node_shared.define_data(
                rt,
                info,
                "remainingPages",
                remaining,
                attribute.default_data,
            );
            _ = try call_value(rt, progress, undefined_value, &.{info});
        }
        assert(written_pages <= pages);
    }
    assert(pages > 0 or image.len == 0);
    return value_module.from_number(@floatFromInt(pages));
}

//
// The DatabaseSync prototype methods in node's order.
//
pub const database_methods = [_]MethodDef{
    .{ .name = "open", .body = database_open_body },
    .{ .name = "close", .body = database_close_body },
    .{ .name = "prepare", .body = database_prepare_body },
    .{ .name = "exec", .body = database_exec_body },
    .{ .name = "function", .body = database_function_body },
    .{ .name = "createTagStore", .body = database_create_tag_store_body },
    .{ .name = "location", .body = database_location_body },
    .{ .name = "aggregate", .body = database_aggregate_body },
    .{ .name = "createSession", .body = database_create_session_body },
    .{ .name = "applyChangeset", .body = database_apply_changeset_body },
    .{ .name = "enableLoadExtension", .body = database_enable_load_extension_body },
    .{ .name = "enableDefensive", .body = database_enable_defensive_body },
    .{ .name = "loadExtension", .body = database_load_extension_body },
    .{ .name = "serialize", .body = database_serialize_body },
    .{ .name = "deserialize", .body = database_deserialize_body },
    .{ .name = "setAuthorizer", .body = database_set_authorizer_body },
    .{ .name = "createModule", .body = database_create_module_body },
};

//
// The StatementSync prototype methods in node's order.
//
pub const statement_methods = [_]MethodDef{
    .{ .name = "iterate", .body = statement_iterate_body },
    .{ .name = "all", .body = statement_all_body },
    .{ .name = "get", .body = statement_get_body },
    .{ .name = "run", .body = statement_run_body },
    .{ .name = "columns", .body = statement_columns_body },
    .{ .name = "stat", .body = statement_stat_body },
    .{ .name = "resetStats", .body = statement_reset_stats_body },
    .{ .name = "setAllowBareNamedParameters", .body = statement_set_allow_bare_body },
    .{ .name = "setAllowUnknownNamedParameters", .body = statement_set_allow_unknown_body },
    .{ .name = "setReadBigInts", .body = statement_set_read_bigints_body },
    .{ .name = "setReturnArrays", .body = statement_set_return_arrays_body },
    .{ .name = "close", .body = statement_close_body },
};

//
// The Session prototype methods in node's order.
//
pub const session_methods = [_]MethodDef{
    .{ .name = "changeset", .body = session_changeset_body },
    .{ .name = "patchset", .body = session_patchset_body },
    .{ .name = "close", .body = session_close_body },
};

//
// The SQLTagStore prototype methods in node's order. The class itself is
// not exported; createTagStore gives its instances.
//
pub const tag_store_methods = [_]MethodDef{
    .{ .name = "get", .body = tag_get_body },
    .{ .name = "all", .body = tag_all_body },
    .{ .name = "iterate", .body = tag_iterate_body },
    .{ .name = "run", .body = tag_run_body },
    .{ .name = "clear", .body = tag_clear_body },
};

//
// Makes the constants object: each constant a non-writable, enumerable,
// non-configurable data property, in node's order. The object itself is
// not frozen, as node's is not.
//
pub fn make_constants(rt: *Runtime) Value {
    const made = object.create_plain_object(rt);
    for (constants_table) |constant| {
        const value = value_module.from_number(@floatFromInt(constant.value));
        node_shared.define_data(rt, made, constant.name, value, attribute.enumerable);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Makes the shared state and the classes of node:sqlite and returns the
// state, for evaluate_sqlite and for the unit tests. The dependencies are
// node:internal/errors for ERR_CONSTRUCT_CALL_REQUIRED and node:url for
// fileURLToPath, which the caller puts in the state first.
//
pub fn create_sqlite(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "dbHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "stmtHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "sessionHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "tagHolders", try node_shared.make_weak_map(rt));
    const database = create_sqlite_class(
        rt,
        state,
        "Database",
        database_constructor_body,
        &database_methods,
    );
    node_shared.state_set(rt, state, "Database", database);
    const statement = create_sqlite_class(
        rt,
        state,
        "Statement",
        statement_constructor_body,
        &statement_methods,
    );
    node_shared.state_set(rt, state, "Statement", statement);
    const session = create_sqlite_class(
        rt,
        state,
        "Session",
        session_constructor_body,
        &session_methods,
    );
    node_shared.state_set(rt, state, "Session", session);
    const tag_store = create_sqlite_class(
        rt,
        state,
        "SQLTagStore",
        tag_store_constructor_body,
        &tag_store_methods,
    );
    node_shared.state_set(rt, state, "SQLTagStore", tag_store);
    node_shared.state_set(rt, state, "constants", make_constants(rt));
    const backup = define.create_function(rt, backup_body, text(rt, "backup"), 2);
    define.slots_of(backup)[0] = state;
    node_shared.state_set(rt, state, "backup", backup);
    assert(value_module.is_object(database));
    return state;
}

//
// Evaluates node:sqlite: fills the export cells with the classes, the
// constants and backup, and the default export object holding them in
// node's order, Database and DatabaseSync being the one class, as
// Statement and StatementSync are.
//
pub fn evaluate_sqlite(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const construct = try node_modules.dependency_export(
        rt,
        index,
        0,
        "ERR_CONSTRUCT_CALL_REQUIRED",
    );
    node_shared.state_set(rt, state, "ERR_CONSTRUCT_CALL_REQUIRED", construct);
    const file_url_to_path = try node_modules.dependency_export(
        rt,
        index,
        1,
        "fileURLToPath",
    );
    node_shared.state_set(rt, state, "fileURLToPath", file_url_to_path);
    _ = try create_sqlite(rt, state);
    const made = object.create_plain_object(rt);
    const database = try node_shared.state_get(rt, state, "Database");
    const statement = try node_shared.state_get(rt, state, "Statement");
    const session = try node_shared.state_get(rt, state, "Session");
    const constants = try node_shared.state_get(rt, state, "constants");
    const backup = try node_shared.state_get(rt, state, "backup");
    const values = [_]struct { []const u8, Value }{
        .{ "Database", database },
        .{ "DatabaseSync", database },
        .{ "Statement", statement },
        .{ "StatementSync", statement },
        .{ "Session", session },
        .{ "constants", constants },
        .{ "backup", backup },
    };
    for (values) |entry| {
        node_shared.define_data(rt, made, entry[0], entry[1], attribute.default_data);
    }
    try node_modules.set_export(rt, index, "default", made);
    for (values) |entry| {
        try node_modules.set_export(rt, index, entry[0], entry[1]);
    }
    assert(value_module.is_object(made));
}

test {
    _ = @import("node-sqlite.test.zig");
}

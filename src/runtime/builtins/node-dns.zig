//
// Implements node:dns and node:dns/promises in Zig, following lib/dns.js,
// lib/internal/dns/utils.js, lib/internal/dns/callback_resolver.js and
// lib/internal/dns/promises.js from Node.js v26.15.0 function by function:
// lookup, lookupService, the Resolver and ResolverBase classes, the query
// functions the resolver factory makes, resolve, getServers, setServers,
// setLocalAddress, cancel and the result-order functions, with argument
// checks in node's order and node's error codes and messages. Where node's
// JavaScript calls the c-ares binding, this file sends DNS wire queries
// itself through the platform layer's UDP exchange, reads the system
// resolver and hosts files for the default servers and lookup, and maps
// response codes onto the error names c-ares gives. The wire format work
// is in node-dns-core.zig. Differences the platform forces are documented
// in docs/dns.md. node-modules.zig evaluates the modules by calling
// evaluate_dns and evaluate_dns_promises here.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const core = @import("node-dns-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const net_core = @import("node-net-core.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// The export names of node:dns besides the default export, in the order the
// module object holds them, which is the order evaluate_dns fills their
// cells in. promises is a getter on the module object, defined after the
// other properties, as lib/dns.js defines it.
//
pub const export_names = [_][]const u8{
    "lookup",          "lookupService",   "Resolver",
    "getDefaultResultOrder", "setDefaultResultOrder", "setServers",
    "ADDRCONFIG",      "ALL",             "V4MAPPED",
    "NODATA",          "FORMERR",         "SERVFAIL",
    "NOTFOUND",        "NOTIMP",          "REFUSED",
    "BADQUERY",        "BADNAME",         "BADFAMILY",
    "BADRESP",         "CONNREFUSED",     "TIMEOUT",
    "EOF",             "FILE",            "NOMEM",
    "DESTRUCTION",     "BADSTR",          "BADFLAGS",
    "NONAME",          "BADHINTS",        "NOTINITIALIZED",
    "LOADIPHLPAPI",    "ADDRGETNETWORKPARAMS", "CANCELLED",
    "getServers",      "resolve",         "resolve4",
    "resolve6",        "resolveAny",      "resolveCaa",
    "resolveCname",    "resolveMx",       "resolveNaptr",
    "resolveNs",       "resolvePtr",      "resolveSoa",
    "resolveSrv",      "resolveTlsa",     "resolveTxt",
    "reverse",         "promises",
};

//
// The export names of node:dns/promises besides the default export, in the
// order the module object holds them. The promises module has no
// ADDRCONFIG, ALL or V4MAPPED constants and no promises property, as
// lib/internal/dns/promises.js defines it.
//
pub const promises_export_names = [_][]const u8{
    "lookup",          "lookupService",   "Resolver",
    "getDefaultResultOrder", "setDefaultResultOrder", "setServers",
    "NODATA",          "FORMERR",         "SERVFAIL",
    "NOTFOUND",        "NOTIMP",          "REFUSED",
    "BADQUERY",        "BADNAME",         "BADFAMILY",
    "BADRESP",         "CONNREFUSED",     "TIMEOUT",
    "EOF",             "FILE",            "NOMEM",
    "DESTRUCTION",     "BADSTR",          "BADFLAGS",
    "NONAME",          "BADHINTS",        "NOTINITIALIZED",
    "LOADIPHLPAPI",    "ADDRGETNETWORKPARAMS", "CANCELLED",
    "getServers",      "resolve",         "resolve4",
    "resolve6",        "resolveAny",      "resolveCaa",
    "resolveCname",    "resolveMx",       "resolveNaptr",
    "resolveNs",       "resolvePtr",      "resolveSoa",
    "resolveSrv",      "resolveTlsa",     "resolveTxt",
    "reverse",
};

//
// The error code constants both modules export, in node's order, with the
// values internal/dns/utils.js gives them.
//
pub const error_code_names = [_][]const u8{
    "NODATA",       "FORMERR",     "SERVFAIL",   "NOTFOUND",
    "NOTIMP",       "REFUSED",     "BADQUERY",   "BADNAME",
    "BADFAMILY",    "BADRESP",     "CONNREFUSED", "TIMEOUT",
    "EOF",          "FILE",        "NOMEM",      "DESTRUCTION",
    "BADSTR",       "BADFLAGS",    "NONAME",     "BADHINTS",
    "NOTINITIALIZED", "LOADIPHLPAPI", "ADDRGETNETWORKPARAMS", "CANCELLED",
};

//
// The values of the error code constants, in the same order: each name with
// an E before it, except EOF, which node gives without one.
//
pub const error_code_values = [_][]const u8{
    "ENODATA",    "EFORMERR",   "ESERVFAIL",  "ENOTFOUND",
    "ENOTIMP",    "EREFUSED",   "EBADQUERY",  "EBADNAME",
    "EBADFAMILY", "EBADRESP",   "ECONNREFUSED", "ETIMEOUT",
    "EOF",        "EFILE",      "ENOMEM",     "EDESTRUCTION",
    "EBADSTR",    "EBADFLAGS",  "ENONAME",    "EBADHINTS",
    "ENOTINITIALIZED", "ELOADIPHLPAPI", "EADDRGETNETWORKPARAMS", "ECANCELLED",
};

//
// The resolver method names bindDefaultResolver binds onto each module
// object, in the order internal/dns/utils.js lists them, which is the order
// the module objects gain them after their literal properties.
//
pub const resolver_keys = [_][]const u8{
    "getServers", "resolve",    "resolve4",  "resolve6",
    "resolveAny", "resolveCaa", "resolveCname", "resolveMx",
    "resolveNaptr", "resolveNs", "resolvePtr", "resolveSoa",
    "resolveSrv", "resolveTlsa", "resolveTxt", "reverse",
};

//
// The binding names the resolver factory is called with, in the order
// createResolverClass assigns the methods on Resolver.prototype, with the
// record type each query asks for. reverse asks for PTR records of the
// reversed address, as c-ares getHostByAddr does.
//
pub const QueryKind = struct {
    //
    // The method name on Resolver.prototype, such as resolve4.
    //
    method: []const u8,

    //
    // The c-ares binding name, such as queryA, which names the function,
    // the request's bindingName and the error's syscall.
    //
    binding: []const u8,

    //
    // The DNS record type the query asks for.
    //
    record_type: u16,
};

//
// Every query kind, in createResolverClass order.
//
pub const query_kinds = [_]QueryKind{
    .{ .method = "resolveAny", .binding = "queryAny", .record_type = core.RecordType.ANY },
    .{ .method = "resolve4", .binding = "queryA", .record_type = core.RecordType.A },
    .{ .method = "resolve6", .binding = "queryAaaa", .record_type = core.RecordType.AAAA },
    .{ .method = "resolveCaa", .binding = "queryCaa", .record_type = core.RecordType.CAA },
    .{ .method = "resolveCname", .binding = "queryCname", .record_type = core.RecordType.CNAME },
    .{ .method = "resolveMx", .binding = "queryMx", .record_type = core.RecordType.MX },
    .{ .method = "resolveNs", .binding = "queryNs", .record_type = core.RecordType.NS },
    .{ .method = "resolveTlsa", .binding = "queryTlsa", .record_type = core.RecordType.TLSA },
    .{ .method = "resolveTxt", .binding = "queryTxt", .record_type = core.RecordType.TXT },
    .{ .method = "resolveSrv", .binding = "querySrv", .record_type = core.RecordType.SRV },
    .{ .method = "resolvePtr", .binding = "queryPtr", .record_type = core.RecordType.PTR },
    .{ .method = "resolveNaptr", .binding = "queryNaptr", .record_type = core.RecordType.NAPTR },
    .{ .method = "resolveSoa", .binding = "querySoa", .record_type = core.RecordType.SOA },
    .{ .method = "reverse", .binding = "getHostByAddr", .record_type = core.RecordType.PTR },
};

//
// The getaddrinfo hint flags node exports and validateHints accepts, with
// the values the system's AI_ constants give them on Linux.
//
pub const ai_addrconfig: u32 = 32;
pub const ai_all: u32 = 16;
pub const ai_v4mapped: u32 = 8;

//
// The getaddrinfo hint flags on an operating system, as node exports them
// from the system's AI_ constants: Linux's above, and 0x400, 0x100 and
// 0x800 on macOS and Windows.
//
pub const HintFlags = struct { addrconfig: u32, all: u32, v4mapped: u32 };

pub fn hint_flags(os: platform_module.Os) HintFlags {
    return switch (os) {
        .linux => .{ .addrconfig = ai_addrconfig, .all = ai_all, .v4mapped = ai_v4mapped },
        .macos, .windows => .{ .addrconfig = 0x400, .all = 0x100, .v4mapped = 0x800 },
    };
}

//
// The shared state both modules use, made by whichever evaluates first and
// kept here so node:dns and node:dns/promises share the default resolver
// and the result order, as node's internal/dns/utils.js module state does.
// The runtime pointer tells a later program's state from an earlier one's.
//
pub var shared_state: Value = undefined_value;
pub var shared_runtime: ?*Runtime = null;

//
// Returns the shared state, making it on first use: the error constructors
// and Buffer from the dependencies, the result order, the default resolver
// record, the instance WeakMap and the module objects as they are made.
//
pub fn state_for(rt: *Runtime, index: u64) Thrown!Value {
    assert(index >= 0);
    if (shared_runtime == rt) {
        assert(value_module.is_object(shared_state));
        return shared_state;
    }
    const state = node_shared.make_state(rt);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_MISSING_ARGS",
        "ERR_OUT_OF_RANGE", "describeReceived",
    };
    for (names, 0..) |name, position| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        assert(value_module.is_object(constructor));
        _ = position;
        node_shared.state_set(rt, state, name, constructor);
    }
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    assert(value_module.is_object(buffer));
    node_shared.state_set(rt, state, "Buffer", buffer);
    const process = try node_modules.dependency_export(rt, index, 2, "default");
    assert(value_module.is_object(process));
    node_shared.state_set(rt, state, "process", process);
    try finish_state(rt, state);
    shared_state = state;
    shared_runtime = rt;
    assert(value_module.is_object(shared_state));
    return state;
}

//
// Fills a fresh state with the result order, the instance WeakMap, the
// default resolver record and the module object places, once the error
// constructors, Buffer and process are in it.
//
pub fn finish_state(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    node_shared.state_set(rt, state, "dnsOrder", node_shared.text_value(rt, "verbatim"));
    node_shared.state_set(rt, state, "instances", try node_shared.make_weak_map(rt));
    const first = try make_resolver_record(rt, state, -1, 4, 0);
    node_shared.state_set(rt, state, "defaultResolver", first);
    node_shared.state_set(rt, state, "promisesObject", undefined_value);
    node_shared.state_set(rt, state, "moduleObject", undefined_value);
    node_shared.state_set(rt, state, "nextId", value_module.from_number(1));
    assert(value_module.is_object(state));
}

//
// Returns the shared state a module function was made with, from its first
// slot.
//
pub fn state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Makes a plain function holding the shared state in its first slot and
// `held` in its second, as node's functions close over their module and
// the binding name or record they were made for. held is a string value
// for the query functions and undefined for the rest.
//
pub fn make_function(
    rt: *Runtime,
    state: Value,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(state));
    assert(length <= 3);
    const made = node_shared.make_plain_function(rt, body, name, length, state);
    define.slots_of(made)[1] = held;
    define.slots_of(made)[2] = undefined_value;
    assert(define.slots_of(made)[0] == state);
    assert(object.is_callable(made));
    return made;
}

//
// Returns the text a function holds in its second slot, as bytes in a list
// the caller frees.
//
pub fn held_text(rt: *Runtime, call: *const NativeCall) std.ArrayList(u8) {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[1];
    assert(value_module.is_string(held));
    return text_bytes(rt, held);
}

//
// Returns the text of a string value as UTF-8 bytes in a list the caller
// frees, with each lone surrogate replaced, as node converts a hostname
// for the resolver.
//
pub fn text_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, gpa, value, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    assert(bytes.items.len > 0 or string.length_of(value) == 0);
    return bytes;
}

//
// Returns the string of UTF-8 bytes, replacing each invalid sequence, for
// names read back from a DNS answer or a system file.
//
pub fn text_from_bytes(rt: *Runtime, bytes: []const u8) Value {
    assert(bytes.len <= std.math.maxInt(u32));
    const gpa = runtime_state.system_allocator(rt);
    var units: std.ArrayList(u16) = .empty;
    defer units.deinit(gpa);
    var index: usize = 0;
    while (index < bytes.len) {
        const first = bytes[index];
        if (first < 0x80) {
            units.append(gpa, first) catch out_of_memory(rt);
            index += 1;
            continue;
        }
        const decoded = string.decode_wtf8(bytes[index..]);
        index += decoded.byte_count;
        if (decoded.code_point < 0x10000) {
            units.append(gpa, @intCast(decoded.code_point)) catch out_of_memory(rt);
            continue;
        }
        const rest = decoded.code_point - 0x10000;
        units.append(gpa, @intCast(0xD800 + (rest >> 10))) catch out_of_memory(rt);
        units.append(gpa, @intCast(0xDC00 + (rest & 0x3FF))) catch out_of_memory(rt);
    }
    const made = string.string_from_utf16(rt, units.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Stops the program for want of memory, as the runtime does when an
// allocation it cannot report fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Calls callee with this and arguments and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(callee));
    return function.call(rt, callee, this, arguments);
}

//
// Returns whether value is a function.
//
pub fn is_function(value: Value) bool {
    if (!value_module.is_object(value)) {
        return false;
    }
    return object.is_callable(value);
}

//
// Makes a record object with a null prototype for the module's own state,
// which JavaScript code never sees.
//
pub fn make_record(rt: *Runtime) Value {
    const made = object.create_object(rt, null_value);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns field name of a record, or undefined when it holds none.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    return object.get_property(rt, record, define.key_of(rt, name)) catch unreachable;
}

//
// Stores value in field name of a record.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
    assert(field(rt, record, name) == value);
}

//
// Returns the number field name of a record holds, or zero when it holds
// none or a non-number.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    const value = field(rt, record, name);
    if (!value_module.is_number(value)) {
        return 0;
    }
    return value_module.to_number_unchecked(value);
}

//
// Stores a number in field name of a record.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, number: f64) void {
    set_field(rt, record, name, value_module.from_number(number));
    assert(field_number(rt, record, name) == number);
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument name, which had to be
// expected and was received, through the constructor the shared state
// holds, as node's validators throw it.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    const name_value = node_shared.text_value(rt, name);
    return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, received });
}

//
// Throws the ERR_INVALID_ARG_VALUE error for argument name with node's
// reason text, through the constructor the shared state holds. A reason of
// empty text is the form node uses when the value alone is the message,
// such as an invalid rrtype.
//
pub fn throw_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    reason: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    const name_value = node_shared.text_value(rt, name);
    if (reason.len == 0) {
        return node_shared.throw_node_error(rt, constructor, &.{ name_value, received });
    }
    const reason_value = node_shared.text_value(rt, reason);
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ name_value, received, reason_value },
    );
}

//
// Makes an array of the strings in names, for an error constructor's
// expected-types argument or a one-of list.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Thrown!Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        assert(name.len > 0);
        _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, name));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Throws the ERR_MISSING_ARGS error naming the arguments, as node's
// validators throw it for lookupService with the wrong count.
//
pub fn throw_missing_args(rt: *Runtime, state: Value, names: []const []const u8) Thrown {
    assert(names.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
    var arguments: [4]Value = undefined;
    assert(names.len <= arguments.len);
    for (names, 0..) |name, index| {
        arguments[index] = node_shared.text_value(rt, name);
    }
    return node_shared.throw_node_error(rt, constructor, arguments[0..names.len]);
}

//
// Makes an error of the named global class with message and a code
// property, as node's coded errors that this module builds itself carry:
// ERR_INVALID_IP_ADDRESS, ERR_SOCKET_BAD_PORT and the DNSException form.
//
pub fn make_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(class_name.len > 0);
    assert(code.len > 0);
    const constructor = try node_shared.read_global(rt, class_name);
    const made = try function.construct(
        rt,
        constructor,
        &.{node_shared.text_value(rt, message)},
        constructor,
    );
    assert(value_module.is_object(made));
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, code),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Throws a coded error of the named global class, as make_coded_error
// makes it.
//
pub fn throw_coded_error(
    rt: *Runtime,
    class_name: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    const made = try make_coded_error(rt, class_name, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Makes the DNSException node gives a failed query: an Error whose message
// is the binding name, the error code and the hostname, with errno, code,
// syscall and hostname properties in that order, as internal/errors
// builds it from the c-ares error number.
//
pub fn make_dns_exception(
    rt: *Runtime,
    code: []const u8,
    syscall: []const u8,
    hostname: []const u8,
) Thrown!Value {
    assert(code.len > 0);
    assert(syscall.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, syscall) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, code) catch out_of_memory(rt);
    message.append(gpa, ' ') catch out_of_memory(rt);
    message.appendSlice(gpa, hostname) catch out_of_memory(rt);
    const constructor = try node_shared.read_global(rt, "Error");
    const made = try function.construct(
        rt,
        constructor,
        &.{text_from_bytes(rt, message.items)},
        constructor,
    );
    assert(value_module.is_object(made));
    node_shared.define_data(
        rt,
        made,
        "errno",
        undefined_value,
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, code),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "syscall",
        node_shared.text_value(rt, syscall),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "hostname",
        text_from_bytes(rt, hostname),
        attribute.default_data,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Validates that value is a string, as node's validateString does, naming
// the argument name in the error.
//
pub fn validate_string(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (value_module.is_string(value)) {
        return;
    }
    const expected = node_shared.text_value(rt, "string");
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Validates that value is a string with no null bytes, as node's
// validateStringWithoutNullBytes does.
//
pub fn validate_string_without_null_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!void {
    try validate_string(rt, state, value, name);
    var bytes = text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    for (bytes.items) |byte| {
        if (byte == 0) {
            const reason = "must be a string without null bytes";
            return throw_invalid_arg_value(rt, state, name, reason, value);
        }
    }
    assert(bytes.items.len == string.length_of(value) or bytes.items.len > 0);
}

//
// Validates that value is a function, as node's validateFunction does.
//
pub fn validate_function(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (is_function(value)) {
        return;
    }
    const expected = node_shared.text_value(rt, "function");
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Validates that value is a boolean, as node's validateBoolean does.
//
pub fn validate_boolean(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (value == value_module.true_value) {
        return;
    }
    if (value == value_module.false_value) {
        return;
    }
    const expected = node_shared.text_value(rt, "boolean");
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Validates that value is a number, as node's validateNumber does.
//
pub fn validate_number(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    assert(name.len > 0);
    if (value_module.is_number(value)) {
        return;
    }
    const expected = node_shared.text_value(rt, "number");
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Validates that value is one of the numbers in allowed, as node's
// validateOneOf does for the family argument, with node's message naming
// the property and listing the values.
//
pub fn validate_one_of_numbers(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    allowed: []const f64,
) Thrown!void {
    assert(name.len > 0);
    assert(allowed.len > 0);
    if (value_module.is_number(value)) {
        const number = value_module.to_number_unchecked(value);
        for (allowed) |candidate| {
            if (number == candidate) {
                return;
            }
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var reason: std.ArrayList(u8) = .empty;
    defer reason.deinit(gpa);
    reason.appendSlice(gpa, "must be one of: ") catch out_of_memory(rt);
    for (allowed, 0..) |candidate, index| {
        if (index > 0) {
            reason.appendSlice(gpa, ", ") catch out_of_memory(rt);
        }
        append_number_text(rt, &reason, candidate);
    }
    return throw_invalid_arg_value(rt, state, name, reason.items, value);
}

//
// Validates that value is one of the strings in allowed, as node's
// validateOneOf does for the order argument.
//
pub fn validate_one_of_strings(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    allowed: []const []const u8,
) Thrown!void {
    assert(name.len > 0);
    assert(allowed.len > 0);
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        for (allowed) |candidate| {
            if (std.mem.eql(u8, bytes.items, candidate)) {
                return;
            }
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var reason: std.ArrayList(u8) = .empty;
    defer reason.deinit(gpa);
    reason.appendSlice(gpa, "must be one of: ") catch out_of_memory(rt);
    for (allowed, 0..) |candidate, index| {
        if (index > 0) {
            reason.appendSlice(gpa, ", ") catch out_of_memory(rt);
        }
        reason.append(gpa, 39) catch out_of_memory(rt);
        reason.appendSlice(gpa, candidate) catch out_of_memory(rt);
        reason.append(gpa, 39) catch out_of_memory(rt);
    }
    return throw_invalid_arg_value(rt, state, name, reason.items, value);
}

//
// Validates a port, as node's validatePort does: a number, or a numeric
// string, from 0 to 65535, with the ERR_SOCKET_BAD_PORT RangeError
// otherwise. Returns the port as a number, with -0 coerced to +0 as the
// callers do.
//
pub fn validate_port(rt: *Runtime, state: Value, value: Value) Thrown!f64 {
    assert(value_module.is_object(state));
    var number: f64 = -1;
    if (value_module.is_number(value)) {
        number = value_module.to_number_unchecked(value);
    }
    if (value_module.is_string(value)) {
        var bytes = text_bytes(rt, value);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        number = std.fmt.parseFloat(f64, bytes.items) catch -1;
        if (bytes.items.len == 0) {
            number = -1;
        }
    }
    if (number >= 0) {
        if (number < 65536) {
            if (number == @trunc(number)) {
                return number + 0;
            }
        }
    }
    const described = try describe_received(rt, state, value);
    var described_bytes = text_bytes(rt, described);
    defer described_bytes.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Port should be >= 0 and < 65536. Received ") catch
        out_of_memory(rt);
    message.appendSlice(gpa, described_bytes.items) catch out_of_memory(rt);
    message.append(gpa, '.') catch out_of_memory(rt);
    const made = try make_coded_error(rt, "RangeError", "ERR_SOCKET_BAD_PORT", message.items);
    return runtime_state.throw_value(rt, made);
}

//
// Returns node's description of a received value for error messages,
// through describeReceived from node:internal/errors when the state holds
// it, and a plain type name otherwise.
//
pub fn describe_received(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const describe = node_shared.state_get(rt, state, "describeReceived") catch {
        return node_shared.text_value(rt, "undefined");
    };
    if (!is_function(describe)) {
        return node_shared.text_value(rt, "undefined");
    }
    const made = try call_value(rt, describe, undefined_value, &.{value});
    assert(value_module.is_string(made));
    return made;
}

//
// Validates the hints flags, as validateHints in internal/dns/utils.js
// does: only ADDRCONFIG, ALL and V4MAPPED may be set.
//
pub fn validate_hints(rt: *Runtime, state: Value, hints: u32) Thrown!void {
    assert(value_module.is_object(state));
    const flags = hint_flags(rt.platform.os);
    const allowed = flags.addrconfig | flags.all | flags.v4mapped;
    if (hints & ~allowed == 0) {
        return;
    }
    return throw_invalid_arg_value(
        rt,
        state,
        "hints",
        "",
        value_module.from_number(@floatFromInt(hints)),
    );
}

//
// Validates an int32 option with a minimum, as node's validateInt32 does
// for the Resolver timeout, tries and maxTimeout options, and returns it.
//
pub fn validate_int32(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
    minimum: f64,
    maximum: f64,
) Thrown!f64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        const expected = node_shared.text_value(rt, "number");
        return throw_invalid_arg_type(rt, state, name, expected, value);
    }
    const number = value_module.to_number_unchecked(value);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    const name_value = node_shared.text_value(rt, name);
    if (number != @trunc(number)) {
        const range = node_shared.text_value(rt, "an integer");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ name_value, range, value },
        );
    }
    if (number < minimum or number > maximum) {
        const gpa = runtime_state.system_allocator(rt);
        var range_text: std.ArrayList(u8) = .empty;
        defer range_text.deinit(gpa);
        range_text.appendSlice(gpa, ">= ") catch out_of_memory(rt);
        append_number_text(rt, &range_text, minimum);
        range_text.appendSlice(gpa, " && <= ") catch out_of_memory(rt);
        append_number_text(rt, &range_text, maximum);
        const range = text_from_bytes(rt, range_text.items);
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ name_value, range, value },
        );
    }
    assert(number >= minimum);
    assert(number <= maximum);
    return number + 0;
}

//
// Appends a whole number's decimal text to a list, for error ranges.
//
pub fn append_number_text(rt: *Runtime, list: *std.ArrayList(u8), number: f64) void {
    assert(number == @trunc(number));
    const gpa = runtime_state.system_allocator(rt);
    var buffer: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{@as(i64, @intFromFloat(number))}) catch
        unreachable;
    list.appendSlice(gpa, text) catch out_of_memory(rt);
    assert(list.items.len > 0);
}

//
// Reads a whole system file, such as /etc/resolv.conf or /etc/hosts, into
// a list the caller frees, or returns an empty list when the file cannot
// be read, as the system resolver treats a missing file as no entries.
//
pub fn read_system_file(rt: *Runtime, path: []const u8) std.ArrayList(u8) {
    assert(path.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    var fd: i64 = 0;
    const opened = platform_module.file_open(
        &rt.platform,
        path,
        platform_module.file_open_read,
        0,
        &fd,
    );
    if (opened != 0) {
        return bytes;
    }
    var buffer: [8192]u8 = undefined;
    while (true) {
        var count: u32 = 0;
        const read_result = platform_module.file_read(
            &rt.platform,
            fd,
            &buffer,
            -1,
            &count,
        );
        if (read_result != 0 or count == 0) {
            break;
        }
        bytes.appendSlice(gpa, buffer[0..count]) catch out_of_memory(rt);
        if (bytes.items.len > 1024 * 1024) {
            break;
        }
    }
    _ = platform_module.file_close(&rt.platform, fd);
    assert(bytes.items.len <= 1024 * 1024 + 8192);
    return bytes;
}

//
// Returns the path of the resolver configuration file for this system.
//
pub fn resolv_conf_path(rt: *Runtime) []const u8 {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    if (rt.platform.os == .windows) {
        return "C:\\Windows\\System32\\drivers\\etc\\resolv.conf";
    }
    return "/etc/resolv.conf";
}

//
// Returns the path of the hosts file for this system.
//
pub fn hosts_path(rt: *Runtime) []const u8 {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    if (rt.platform.os == .windows) {
        return "C:\\Windows\\System32\\drivers\\etc\\hosts";
    }
    return "/etc/hosts";
}

//
// One nameserver a resolver queries: its address text and port, in a
// record the resolver record's servers array holds.
//
pub fn make_server_record(rt: *Runtime, address: []const u8, port: u16) Value {
    assert(address.len > 0);
    assert(port > 0);
    const made = make_record(rt);
    set_field(rt, made, "address", text_from_bytes(rt, address));
    set_field_number(rt, made, "port", @floatFromInt(port));
    assert(field_number(rt, made, "port") == @as(f64, @floatFromInt(port)));
    return made;
}

//
// Returns the system nameservers as an array of server records, read from
// the resolver configuration file each time a resolver is made, as c-ares
// reads it when a channel is created. On Windows the file does not exist,
// so the list is empty until setServers is called, which docs/dns.md
// records as a difference.
//
pub fn system_servers(rt: *Runtime) Thrown!Value {
    const made = node_shared.make_array(rt);
    var text = read_system_file(rt, resolv_conf_path(rt));
    defer text.deinit(runtime_state.system_allocator(rt));
    var entries: [16]core.AddressText = [_]core.AddressText{.{}} ** 16;
    const count = core.parse_resolv_conf(text.items, &entries);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const record = make_server_record(rt, entries[index].text(), 53);
        _ = try node_shared.array_push(rt, made, record);
    }
    assert(try node_shared.array_length(rt, made) == count);
    return made;
}

//
// Makes a resolver record: the state one Resolver instance or the default
// resolver holds, with its servers, timeout, tries, maxTimeout, local
// addresses and cancellation generation.
//
pub fn make_resolver_record(
    rt: *Runtime,
    state: Value,
    timeout: f64,
    tries: f64,
    max_timeout: f64,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = make_record(rt);
    set_field(rt, made, "servers", try system_servers(rt));
    set_field_number(rt, made, "timeout", timeout);
    set_field_number(rt, made, "tries", tries);
    set_field_number(rt, made, "maxTimeout", max_timeout);
    set_field(rt, made, "local4", undefined_value);
    set_field(rt, made, "local6", undefined_value);
    set_field_number(rt, made, "generation", 0);
    assert(field_number(rt, made, "tries") == tries);
    return made;
}

//
// Returns the default resolver record from the shared state.
//
pub fn default_resolver(rt: *Runtime, state: Value) Thrown!Value {
    const made = try node_shared.state_get(rt, state, "defaultResolver");
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the resolver record for a Resolver instance, from the WeakMap,
// or null when this is not a Resolver instance this module made.
//
pub fn record_of_instance(rt: *Runtime, state: Value, instance: Value) Thrown!?Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(instance)) {
        return null;
    }
    const instances = try node_shared.state_get(rt, state, "instances");
    const made = try node_shared.call_weak_map(rt, instances, "get", &.{instance});
    if (!value_module.is_object(made)) {
        return null;
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the servers of a resolver record as node reports them: address
// text alone for port 53, and host:port otherwise, with an IPv6 host in
// brackets, as ResolverBase getServers in internal/dns/utils.js does.
//
pub fn servers_list(rt: *Runtime, record: Value) Thrown!Value {
    assert(value_module.is_object(record));
    const servers = field(rt, record, "servers");
    const count = try node_shared.array_length(rt, servers);
    const made = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const server = try node_shared.array_at(rt, servers, index);
        const address_value = field(rt, server, "address");
        var address = text_bytes(rt, address_value);
        defer address.deinit(runtime_state.system_allocator(rt));
        const port: u16 = @intFromFloat(field_number(rt, server, "port"));
        if (port == 53) {
            _ = try node_shared.array_push(rt, made, address_value);
            continue;
        }
        const gpa = runtime_state.system_allocator(rt);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(gpa);
        if (core.is_ip(address.items) == 6) {
            text.append(gpa, '[') catch out_of_memory(rt);
            text.appendSlice(gpa, address.items) catch out_of_memory(rt);
            text.append(gpa, ']') catch out_of_memory(rt);
        } else {
            text.appendSlice(gpa, address.items) catch out_of_memory(rt);
        }
        text.append(gpa, ':') catch out_of_memory(rt);
        append_number_text(rt, &text, @floatFromInt(port));
        _ = try node_shared.array_push(rt, made, text_from_bytes(rt, text.items));
    }
    assert(try node_shared.array_length(rt, made) == count);
    return made;
}

//
// Parses one server entry as ResolverBase setServers does: a plain IP
// address, a bracketed IPv6 address with an optional port, or an address
// with a :port suffix, throwing node's errors for anything else. Returns
// a server record.
//
pub fn parse_server(rt: *Runtime, state: Value, value: Value, index: u64) Thrown!Value {
    assert(value_module.is_object(state));
    var name_buffer: [32]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buffer, "servers[{d}]", .{index}) catch unreachable;
    try validate_string(rt, state, value, name);
    var bytes = text_bytes(rt, value);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const text = bytes.items;
    if (core.is_ip(text) != 0) {
        return make_server_record(rt, text, 53);
    }
    if (text.len > 2) {
        if (text[0] == '[') {
            if (std.mem.indexOfScalar(u8, text, ']')) |close| {
                const host = text[1..close];
                if (core.is_ip(host) != 0) {
                    const rest = text[close + 1 ..];
                    var port: u16 = 53;
                    if (rest.len > 1) {
                        if (rest[0] == ':') {
                            const parsed = std.fmt.parseInt(u32, rest[1..], 10) catch 53;
                            const checked = try validate_port(
                                rt,
                                state,
                                value_module.from_number(@floatFromInt(parsed)),
                            );
                            port = @intFromFloat(checked);
                        }
                    }
                    return make_server_record(rt, host, port);
                }
            }
        }
    }
    if (std.mem.lastIndexOfScalar(u8, text, ':')) |colon| {
        const host = text[0..colon];
        const port_text = text[colon + 1 ..];
        if (core.is_ip(host) != 0) {
            if (port_text.len > 0) {
                const parsed = std.fmt.parseInt(u32, port_text, 10) catch 53;
                const checked = try validate_port(
                    rt,
                    state,
                    value_module.from_number(@floatFromInt(parsed)),
                );
                return make_server_record(rt, host, @intFromFloat(checked));
            }
        }
    }
    const gpa = runtime_state.system_allocator(rt);
    var message: std.ArrayList(u8) = .empty;
    defer message.deinit(gpa);
    message.appendSlice(gpa, "Invalid IP address: ") catch out_of_memory(rt);
    message.appendSlice(gpa, text) catch out_of_memory(rt);
    return throw_coded_error(rt, "TypeError", "ERR_INVALID_IP_ADDRESS", message.items);
}

//
// Sets the servers of a resolver record, as ResolverBase setServers does:
// validate the array and each entry first, then replace the list whole,
// so a bad entry leaves the old servers in place.
//
pub fn set_servers(rt: *Runtime, state: Value, record: Value, servers: Value) Thrown!void {
    assert(value_module.is_object(record));
    if (!object.is_array(servers)) {
        const expected = node_shared.text_value(rt, "Array");
        return throw_invalid_arg_type(rt, state, "servers", expected, servers);
    }
    const count = try node_shared.array_length(rt, servers);
    const made = node_shared.make_array(rt);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, servers, index);
        const parsed = try parse_server(rt, state, entry, index);
        _ = try node_shared.array_push(rt, made, parsed);
    }
    set_field(rt, record, "servers", made);
    assert(try node_shared.array_length(rt, field(rt, record, "servers")) == count);
}

//
// The outcome of one DNS query: the error code text when it failed, or the
// response message and its parsed answers when it succeeded. The message
// and answers live in buffers the caller owns for the life of the result
// building.
//
pub const QueryOutcome = struct {
    //
    // The error code, such as ENOTFOUND, or empty text on success.
    //
    code: []const u8,

    //
    // How many answers were parsed into the caller's array.
    //
    answer_count: u32,
};

//
// Returns the error code text for a DNS response code, as c-ares reports
// it: ENOTFOUND for a missing name, EFORMERR, ESERVFAIL, ENOTIMP and
// EREFUSED for the other codes a server sends, and EBADRESP for a code
// outside those.
//
pub fn code_of_rcode(rcode: u16) []const u8 {
    assert(rcode <= 15);
    if (rcode == 1) {
        return "EFORMERR";
    }
    if (rcode == 2) {
        return "ESERVFAIL";
    }
    if (rcode == 3) {
        return "ENOTFOUND";
    }
    if (rcode == 4) {
        return "ENOTIMP";
    }
    if (rcode == 5) {
        return "EREFUSED";
    }
    assert(rcode != 0);
    return "EBADRESP";
}

//
// Runs one DNS query for name and record_type through the servers of a
// resolver record, trying each server in turn for the record's tries, as
// a c-ares channel does, and fills answers and message on success. The
// timeout is the record's timeout in milliseconds, with -1 giving the
// c-ares default of five seconds, capped by maxTimeout when that is set.
// A name the wire format cannot hold fails with EBADNAME before any
// server is asked, and no servers at all fails with
// UNKNOWN_ARES_ERROR, as c-ares reports a channel with nowhere to ask.
//
pub fn run_query(
    rt: *Runtime,
    state: Value,
    record: Value,
    name: []const u8,
    record_type: u16,
    message: []u8,
    answers: []core.Answer,
) Thrown!QueryOutcome {
    assert(name.len > 0);
    assert(record_type > 0);
    const servers = field(rt, record, "servers");
    const server_count = try node_shared.array_length(rt, servers);
    if (server_count == 0) {
        return .{ .code = "UNKNOWN_ARES_ERROR", .answer_count = 0 };
    }
    var timeout: f64 = field_number(rt, record, "timeout");
    if (timeout < 0) {
        timeout = 5000;
    }
    const max_timeout = field_number(rt, record, "maxTimeout");
    if (max_timeout > 0) {
        if (timeout > max_timeout) {
            timeout = max_timeout;
        }
    }
    var tries: u32 = @intFromFloat(field_number(rt, record, "tries"));
    if (tries == 0) {
        tries = 1;
    }
    const next_id = field_number(rt, state, "nextId");
    set_field_number(rt, state, "nextId", next_id + 1);
    const id: u16 = @truncate(@as(u64, @intFromFloat(next_id)) *% 2654435761 >> 16);
    var query_buffer: [512]u8 = undefined;
    const query_length = core.build_query(&query_buffer, id, name, record_type, true) orelse {
        return .{ .code = "EBADNAME", .answer_count = 0 };
    };
    var last_code: []const u8 = "ETIMEOUT";
    var attempt: u32 = 0;
    while (attempt < tries) : (attempt += 1) {
        var server_index: u64 = 0;
        while (server_index < server_count) : (server_index += 1) {
            const server = try node_shared.array_at(rt, servers, server_index);
            const address_value = field(rt, server, "address");
            var address = text_bytes(rt, address_value);
            defer address.deinit(runtime_state.system_allocator(rt));
            const port: u16 = @intFromFloat(field_number(rt, server, "port"));
            const received = platform_module.dns_exchange(
                &rt.platform,
                address.items,
                port,
                query_buffer[0..query_length],
                message,
                @intFromFloat(timeout),
            );
            if (received == -1) {
                last_code = "ETIMEOUT";
                continue;
            }
            if (received < 0) {
                last_code = "ECONNREFUSED";
                continue;
            }
            const parsed = core.parse_response(
                message[0..@intCast(received)],
                id,
                answers,
            );
            switch (parsed) {
                .malformed => {
                    last_code = "EBADRESP";
                    continue;
                },
                .ok => |ok| {
                    if (ok.rcode != 0) {
                        return .{ .code = code_of_rcode(ok.rcode), .answer_count = 0 };
                    }
                    if (ok.answer_count == 0) {
                        return .{ .code = "ENODATA", .answer_count = 0 };
                    }
                    return .{ .code = "", .answer_count = ok.answer_count };
                },
            }
        }
    }
    assert(last_code.len > 0);
    return .{ .code = last_code, .answer_count = 0 };
}

//
// Returns a Buffer holding bytes, through the Buffer constructor the
// shared state holds, for the TLSA record data node gives as a Buffer.
//
pub fn buffer_from_bytes(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const from = try node_shared.property(rt, buffer, "from");
    const list = node_shared.make_array(rt);
    for (bytes) |byte| {
        _ = try node_shared.array_push(rt, list, value_module.from_number(@floatFromInt(byte)));
    }
    const made = try call_value(rt, from, buffer, &.{list});
    assert(value_module.is_object(made));
    return made;
}

//
// Makes one result object for a record, with properties in node's order
// for its type, or returns undefined for a record type the query did not
// ask for and resolveAny does not report. The type name is included when
// with_type is set, as resolveAny results carry it.
//
pub fn record_result(
    rt: *Runtime,
    state: Value,
    message: []const u8,
    answer: *const core.Answer,
    with_type: bool,
) Thrown!Value {
    assert(message.len > 0);
    const made = object.create_plain_object(rt);
    var name_buffer: [256]u8 = undefined;
    switch (answer.record_type) {
        core.RecordType.A => {
            const address = core.decode_a(message, answer) orelse return undefined_value;
            var text_buffer: [64]u8 = undefined;
            const text = core.format_ipv4(address, &text_buffer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "A"));
                set_field(rt, made, "address", text_from_bytes(rt, text));
                set_field_number(rt, made, "ttl", @floatFromInt(answer.ttl));
            } else {
                return text_from_bytes(rt, text);
            }
        },
        core.RecordType.AAAA => {
            const address = core.decode_aaaa(message, answer) orelse return undefined_value;
            var text_buffer: [64]u8 = undefined;
            const text = core.format_ipv6(address, &text_buffer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "AAAA"));
                set_field(rt, made, "address", text_from_bytes(rt, text));
                set_field_number(rt, made, "ttl", @floatFromInt(answer.ttl));
            } else {
                return text_from_bytes(rt, text);
            }
        },
        core.RecordType.NS, core.RecordType.CNAME, core.RecordType.PTR => {
            const name = core.decode_name_record(message, answer, &name_buffer) orelse
                return undefined_value;
            if (with_type) {
                var type_name: []const u8 = "NS";
                if (answer.record_type == core.RecordType.CNAME) {
                    type_name = "CNAME";
                }
                if (answer.record_type == core.RecordType.PTR) {
                    type_name = "PTR";
                }
                set_field(rt, made, "type", node_shared.text_value(rt, type_name));
                set_field(rt, made, "value", text_from_bytes(rt, name));
            } else {
                return text_from_bytes(rt, name);
            }
        },
        core.RecordType.MX => {
            const record = core.decode_mx(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "MX"));
            }
            set_field_number(rt, made, "priority", @floatFromInt(record.priority));
            set_field(rt, made, "exchange", text_from_bytes(rt, record.exchange()));
        },
        core.RecordType.TXT => {
            var iterator = core.decode_txt(message, answer) orelse return undefined_value;
            const entries = node_shared.make_array(rt);
            while (iterator.next()) |chunk| {
                _ = try node_shared.array_push(rt, entries, text_from_bytes(rt, chunk));
            }
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "TXT"));
                set_field(rt, made, "entries", entries);
            } else {
                return entries;
            }
        },
        core.RecordType.SOA => {
            const record = core.decode_soa(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "SOA"));
            }
            set_field(rt, made, "nsname", text_from_bytes(rt, record.nsname()));
            set_field(rt, made, "hostmaster", text_from_bytes(rt, record.hostmaster()));
            set_field_number(rt, made, "serial", @floatFromInt(record.serial));
            set_field_number(rt, made, "refresh", @floatFromInt(record.refresh));
            set_field_number(rt, made, "retry", @floatFromInt(record.retry));
            set_field_number(rt, made, "expire", @floatFromInt(record.expire));
            set_field_number(rt, made, "minttl", @floatFromInt(record.minttl));
        },
        core.RecordType.SRV => {
            const record = core.decode_srv(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "SRV"));
            }
            set_field_number(rt, made, "priority", @floatFromInt(record.priority));
            set_field_number(rt, made, "weight", @floatFromInt(record.weight));
            set_field_number(rt, made, "port", @floatFromInt(record.port));
            set_field(rt, made, "name", text_from_bytes(rt, record.name()));
        },
        core.RecordType.NAPTR => {
            const record = core.decode_naptr(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "NAPTR"));
            }
            set_field_number(rt, made, "order", @floatFromInt(record.order));
            set_field_number(rt, made, "preference", @floatFromInt(record.preference));
            set_field(rt, made, "flags", text_from_bytes(rt, record.flags()));
            set_field(rt, made, "service", text_from_bytes(rt, record.service()));
            set_field(rt, made, "regexp", text_from_bytes(rt, record.regexp()));
            set_field(rt, made, "replacement", text_from_bytes(rt, record.replacement()));
        },
        core.RecordType.CAA => {
            const record = core.decode_caa(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "CAA"));
            }
            var critical = value_module.false_value;
            if (record.critical) {
                critical = value_module.true_value;
            }
            set_field(rt, made, "critical", critical);
            set_field(rt, made, record.tag(), text_from_bytes(rt, record.value));
        },
        core.RecordType.TLSA => {
            const record = core.decode_tlsa(message, answer) orelse return undefined_value;
            if (with_type) {
                set_field(rt, made, "type", node_shared.text_value(rt, "TLSA"));
            }
            set_field_number(rt, made, "certUsage", @floatFromInt(record.usage));
            set_field_number(rt, made, "selector", @floatFromInt(record.selector));
            set_field_number(rt, made, "match", @floatFromInt(record.matching_type));
            set_field(rt, made, "buffer", try buffer_from_bytes(rt, state, record.data));
        },
        else => return undefined_value,
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Builds the result of a query from its answers, as c-ares hands it to
// node's onresolve: an array of addresses or records for most types, the
// single SOA object for resolveSoa, address and ttl objects when ttl is
// set for resolve4 and resolve6, and typed records for resolveAny.
// Records of other types are left out, except that a CNAME answer to an
// A or AAAA query is followed by the caller before this is reached.
//
pub fn query_result(
    rt: *Runtime,
    state: Value,
    message: []const u8,
    answers: []const core.Answer,
    record_type: u16,
    ttl: bool,
) Thrown!Value {
    assert(answers.len > 0);
    if (record_type == core.RecordType.SOA) {
        for (answers) |*answer| {
            if (answer.record_type == core.RecordType.SOA) {
                return record_result(rt, state, message, answer, false);
            }
        }
        return undefined_value;
    }
    const made = node_shared.make_array(rt);
    const with_type = record_type == core.RecordType.ANY;
    for (answers) |*answer| {
        if (!with_type and answer.record_type != record_type) {
            continue;
        }
        if (ttl and !with_type) {
            const entry = object.create_plain_object(rt);
            const address = try record_result(rt, state, message, answer, false);
            if (address == undefined_value) {
                continue;
            }
            set_field(rt, entry, "address", address);
            set_field_number(rt, entry, "ttl", @floatFromInt(answer.ttl));
            _ = try node_shared.array_push(rt, made, entry);
            continue;
        }
        const entry = try record_result(rt, state, message, answer, with_type);
        if (entry == undefined_value) {
            continue;
        }
        _ = try node_shared.array_push(rt, made, entry);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// One address a lookup found: its text and family, in a record the lookup
// result array holds before the callback arguments are built.
//
pub fn make_address_record(rt: *Runtime, address: []const u8, family: u32) Value {
    assert(address.len > 0);
    assert(family == 4 or family == 6);
    const made = make_record(rt);
    set_field(rt, made, "address", text_from_bytes(rt, address));
    set_field_number(rt, made, "family", @floatFromInt(family));
    assert(field_number(rt, made, "family") == @as(f64, @floatFromInt(family)));
    return made;
}

//
// Adds the addresses of one record type for hostname to the results array,
// following a CNAME answer with a fresh query for its target as c-ares
// does, and returns the error code text when the query failed and no
// address was added. A missing type is not an error here, because lookup
// asks for both families and one may have no answer.
//
pub fn lookup_family(
    rt: *Runtime,
    state: Value,
    record: Value,
    hostname: []const u8,
    record_type: u16,
    results: Value,
) Thrown![]const u8 {
    assert(hostname.len > 0);
    var name_buffer: [256]u8 = undefined;
    var name_length: usize = @min(hostname.len, name_buffer.len);
    @memcpy(name_buffer[0..name_length], hostname[0..name_length]);
    var hops: u32 = 0;
    while (hops < 8) : (hops += 1) {
        var message: [65536]u8 = undefined;
        var answers: [64]core.Answer = [_]core.Answer{.{}} ** 64;
        const outcome = try run_query(
            rt,
            state,
            record,
            name_buffer[0..name_length],
            record_type,
            &message,
            &answers,
        );
        if (outcome.code.len > 0) {
            return outcome.code;
        }
        var added: u32 = 0;
        var cname_length: usize = 0;
        for (answers[0..outcome.answer_count]) |*answer| {
            if (answer.record_type == record_type) {
                const entry = try record_result(rt, state, &message, answer, false);
                if (entry == undefined_value) {
                    continue;
                }
                var address = text_bytes(rt, entry);
                defer address.deinit(runtime_state.system_allocator(rt));
                var family: u32 = 4;
                if (record_type == core.RecordType.AAAA) {
                    family = 6;
                }
                const made = make_address_record(rt, address.items, family);
                _ = try node_shared.array_push(rt, results, made);
                added += 1;
            }
            if (answer.record_type == core.RecordType.CNAME) {
                var target_buffer: [256]u8 = undefined;
                if (core.decode_name_record(&message, answer, &target_buffer)) |target| {
                    @memcpy(name_buffer[0..target.len], target);
                    cname_length = target.len;
                }
            }
        }
        if (added > 0) {
            return "";
        }
        if (cname_length == 0) {
            return "ENODATA";
        }
        name_length = cname_length;
    }
    assert(hops == 8);
    return "ENODATA";
}

//
// Resolves a hostname with the system's getaddrinfo, GetAddrInfoW on Windows, where the
// system answers names such as localhost and the computer's own name that no hosts file
// or name server holds, as node's lookup does. Adds each address to `results` in the
// order the system gives, then the order `order` asks for, and gives node's error code
// where the system finds none: ENOTFOUND for a name it does not know or one with no
// address of the family, EAI_AGAIN for a failure that may pass, and EAI_FAIL otherwise.
//
pub fn lookup_with_system(
    rt: *Runtime,
    results: Value,
    hostname: []const u8,
    family: u32,
    order: []const u8,
) Thrown!struct { results: Value, code: []const u8 } {
    var endpoints: [32]platform_module.SocketEndpoint = undefined;
    var count: u32 = 0;
    const code = platform_module.socket_resolve(&rt.platform, hostname, 0, family, &endpoints, &count);
    if (code != 0 or count == 0) {
        const name: []const u8 = switch (code) {
            0, -2, -5 => "ENOTFOUND",
            -3 => "EAI_AGAIN",
            else => "EAI_FAIL",
        };
        return .{ .results = results, .code = name };
    }
    for (endpoints[0..count]) |endpoint| {
        const address = net_core.Address{
            .family = if (endpoint.family == 6) .ipv6 else .ipv4,
            .bytes = endpoint.bytes,
        };
        var buffer: [64]u8 = undefined;
        const text = net_core.format_address(address, &buffer);
        _ = try node_shared.array_push(rt, results, make_address_record(rt, text, endpoint.family));
    }
    try sort_addresses(rt, results, order);
    return .{ .results = results, .code = "" };
}

//
// Resolves a hostname the way getaddrinfo does for lookup: the hosts file
// first, then A and AAAA queries to the system nameservers, in the order
// the result order asks for. Returns the addresses array and the error
// code text when none was found. The hints flags map IPv4 answers to
// IPv6 form when V4MAPPED is set with family 6, as getaddrinfo does.
//
pub fn lookup_addresses(
    rt: *Runtime,
    state: Value,
    hostname: []const u8,
    family: u32,
    hints: u32,
    order: []const u8,
) Thrown!struct { results: Value, code: []const u8 } {
    assert(hostname.len > 0);
    const results = node_shared.make_array(rt);
    if (rt.platform.os == .windows) {
        const found = try lookup_with_system(rt, results, hostname, family, order);
        return .{ .results = found.results, .code = found.code };
    }
    var hosts_text = read_system_file(rt, hosts_path(rt));
    defer hosts_text.deinit(runtime_state.system_allocator(rt));
    var entries: [64]core.AddressText = [_]core.AddressText{.{}} ** 64;
    const host_count = core.parse_hosts(hosts_text.items, hostname, family, &entries);
    var index: u32 = 0;
    while (index < host_count) : (index += 1) {
        const made = make_address_record(rt, entries[index].text(), entries[index].family);
        _ = try node_shared.array_push(rt, results, made);
    }
    if (host_count > 0) {
        try sort_addresses(rt, results, order);
        return .{ .results = results, .code = "" };
    }
    const record = make_record(rt);
    set_field(rt, record, "servers", try system_servers(rt));
    set_field_number(rt, record, "timeout", -1);
    set_field_number(rt, record, "tries", 2);
    set_field_number(rt, record, "maxTimeout", 0);
    set_field_number(rt, record, "generation", 0);
    var code: []const u8 = "ENOTFOUND";
    if (family != 6) {
        const found = try lookup_family(rt, state, record, hostname, core.RecordType.A, results);
        if (found.len > 0) {
            code = found;
        }
    }
    if (family != 4) {
        const found = try lookup_family(rt, state, record, hostname, core.RecordType.AAAA, results);
        if (found.len > 0) {
            if (try node_shared.array_length(rt, results) == 0) {
                code = found;
            }
        }
    }
    if (try node_shared.array_length(rt, results) == 0) {
        if (family == 6) {
            if (hints & hint_flags(rt.platform.os).v4mapped != 0) {
                const mapped = try lookup_family(
                    rt,
                    state,
                    record,
                    hostname,
                    core.RecordType.A,
                    results,
                );
                if (mapped.len == 0) {
                    const count = try node_shared.array_length(rt, results);
                    var position: u64 = 0;
                    while (position < count) : (position += 1) {
                        const entry = try node_shared.array_at(rt, results, position);
                        const address_value = field(rt, entry, "address");
                        var address = text_bytes(rt, address_value);
                        defer address.deinit(runtime_state.system_allocator(rt));
                        const gpa = runtime_state.system_allocator(rt);
                        var text: std.ArrayList(u8) = .empty;
                        defer text.deinit(gpa);
                        text.appendSlice(gpa, "::ffff:") catch out_of_memory(rt);
                        text.appendSlice(gpa, address.items) catch out_of_memory(rt);
                        set_field(rt, entry, "address", text_from_bytes(rt, text.items));
                        set_field_number(rt, entry, "family", 6);
                    }
                    return .{ .results = results, .code = "" };
                }
            }
        }
        return .{ .results = results, .code = code };
    }
    try sort_addresses(rt, results, order);
    return .{ .results = results, .code = "" };
}

//
// Orders lookup results by family when the order asks for it, keeping the
// order within each family, as getaddrinfo's result ordering does.
// Verbatim order leaves the results as they came.
//
pub fn sort_addresses(rt: *Runtime, results: Value, order: []const u8) Thrown!void {
    assert(order.len > 0);
    if (std.mem.eql(u8, order, "verbatim")) {
        return;
    }
    var first_family: f64 = 4;
    if (std.mem.eql(u8, order, "ipv6first")) {
        first_family = 6;
    }
    const count = try node_shared.array_length(rt, results);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, results, index);
        if (field_number(rt, entry, "family") != first_family) {
            continue;
        }
        var position = index;
        while (position > 0) : (position -= 1) {
            const before = try node_shared.array_at(rt, results, position - 1);
            if (field_number(rt, before, "family") == first_family) {
                break;
            }
            try node_shared.array_set(rt, results, position, before);
            try node_shared.array_set(rt, results, position - 1, entry);
        }
    }
    assert(try node_shared.array_length(rt, results) == count);
}

//
// Returns the service name for a port from the system services file, or
// the port number as text when no service names it, as getnameinfo does.
//
pub fn service_name(rt: *Runtime, port: u16) std.ArrayList(u8) {
    const gpa = runtime_state.system_allocator(rt);
    var result: std.ArrayList(u8) = .empty;
    var path: []const u8 = "/etc/services";
    if (rt.platform.os == .windows) {
        path = "C:\\Windows\\System32\\drivers\\etc\\services";
    }
    var text = read_system_file(rt, path);
    defer text.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text.items, '\n');
    while (lines.next()) |line| {
        const cut = core.strip_comment(line, "#");
        var position: u32 = 0;
        const name = core.next_token(cut, &position) orelse continue;
        const port_token = core.next_token(cut, &position) orelse continue;
        const slash = std.mem.indexOfScalar(u8, port_token, '/') orelse continue;
        const parsed = std.fmt.parseInt(u32, port_token[0..slash], 10) catch continue;
        if (parsed == port) {
            result.appendSlice(gpa, name) catch out_of_memory(rt);
            return result;
        }
    }
    append_number_text(rt, &result, @floatFromInt(port));
    assert(result.items.len > 0);
    return result;
}

//
// Returns the hostnames for an address from the hosts file, for
// lookupService and reverse when the system file names the address.
//
pub fn hosts_names(rt: *Runtime, address: []const u8) Thrown!Value {
    assert(address.len > 0);
    const made = node_shared.make_array(rt);
    var text = read_system_file(rt, hosts_path(rt));
    defer text.deinit(runtime_state.system_allocator(rt));
    var lines = std.mem.splitScalar(u8, text.items, '\n');
    while (lines.next()) |line| {
        const cut = core.strip_comment(line, "#");
        var position: u32 = 0;
        const first = core.next_token(cut, &position) orelse continue;
        if (!std.mem.eql(u8, first, address)) {
            continue;
        }
        while (core.next_token(cut, &position)) |name| {
            _ = try node_shared.array_push(rt, made, text_from_bytes(rt, name));
        }
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Queues a task record to run on the immediate queue, so a callback or a
// promise settlement happens after the current turn, as node's threadpool
// and c-ares completions do. The queue is the runtime's own, so replacing
// the global setImmediate does not change how dns callbacks run.
//
pub fn queue_task(rt: *Runtime, state: Value, task: Value) void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    set_field(rt, task, "state", state);
    const run = make_function(rt, state, run_task_body, "", 0, task);
    const args = array.create_array_from(rt, &.{});
    _ = event_loop.queue_immediate(rt, run, args);
}

//
// Returns the task record a queued function holds in its second slot.
//
pub fn task_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const task = define.slots_of(call.callee)[1];
    assert(value_module.is_object(task));
    return task;
}

//
// Settles a task with an error: the callback gets it, or the promise
// rejects with it, as onresolve and onlookup do in node's JavaScript.
//
pub fn settle_error(rt: *Runtime, task: Value, thrown: Value) Thrown!void {
    assert(value_module.is_object(task));
    assert(value_module.is_object(thrown));
    const callback = field(rt, task, "callback");
    if (is_function(callback)) {
        _ = try call_value(rt, callback, undefined_value, &.{thrown});
        return;
    }
    const reject = field(rt, task, "reject");
    assert(is_function(reject));
    _ = try call_value(rt, reject, undefined_value, &.{thrown});
}

//
// Settles a task with a result value for a promise, or callback arguments
// after a null error for a callback.
//
pub fn settle_result(rt: *Runtime, task: Value, result: Value, extra: Value) Thrown!void {
    assert(value_module.is_object(task));
    const callback = field(rt, task, "callback");
    if (is_function(callback)) {
        if (extra == undefined_value) {
            _ = try call_value(rt, callback, undefined_value, &.{ null_value, result });
        } else {
            _ = try call_value(rt, callback, undefined_value, &.{ null_value, result, extra });
        }
        return;
    }
    const resolve = field(rt, task, "resolve");
    assert(is_function(resolve));
    _ = try call_value(rt, resolve, undefined_value, &.{result});
}

//
// Runs a queued task: a lookup, a lookupService or a resolver query, as
// its action field names, settling its callback or promise. A resolver
// cancelled since the task was queued settles with ECANCELLED, as c-ares
// reports a cancelled query.
//
pub fn run_task_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const task = task_of(call);
    const action_value = field(rt, task, "action");
    var action = text_bytes(rt, action_value);
    defer action.deinit(runtime_state.system_allocator(rt));
    if (std.mem.eql(u8, action.items, "lookup")) {
        try run_lookup_task(rt, state, task);
        return undefined_value;
    }
    if (std.mem.eql(u8, action.items, "lookupService")) {
        try run_lookup_service_task(rt, state, task);
        return undefined_value;
    }
    assert(std.mem.eql(u8, action.items, "query"));
    try run_query_task(rt, state, task);
    return undefined_value;
}

//
// Runs a lookup task and settles it, as the GetAddrInfoReqWrap oncomplete
// in lib/dns.js does: an error, the address array when all was set, or
// the first address and its family. A promise task settles with the
// address object or array internal/dns/promises.js builds.
//
pub fn run_lookup_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const hostname_value = field(rt, task, "hostname");
    var hostname = text_bytes(rt, hostname_value);
    defer hostname.deinit(runtime_state.system_allocator(rt));
    const family: u32 = @intFromFloat(field_number(rt, task, "family"));
    const hints: u32 = @intFromFloat(field_number(rt, task, "hints"));
    const order_value = field(rt, task, "order");
    var order = text_bytes(rt, order_value);
    defer order.deinit(runtime_state.system_allocator(rt));
    const found = try lookup_addresses(rt, state, hostname.items, family, hints, order.items);
    if (found.code.len > 0) {
        const thrown = try make_dns_exception(rt, found.code, "getaddrinfo", hostname.items);
        try settle_error(rt, task, thrown);
        return;
    }
    const all = field(rt, task, "all") == value_module.true_value;
    const count = try node_shared.array_length(rt, found.results);
    assert(count > 0);
    const callback = field(rt, task, "callback");
    if (all) {
        const made = node_shared.make_array(rt);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const entry = try node_shared.array_at(rt, found.results, index);
            const item = object.create_plain_object(rt);
            set_field(rt, item, "address", field(rt, entry, "address"));
            var entry_family = field_number(rt, entry, "family");
            if (family != 0) {
                entry_family = @floatFromInt(family);
            }
            set_field_number(rt, item, "family", entry_family);
            _ = try node_shared.array_push(rt, made, item);
        }
        try settle_result(rt, task, made, undefined_value);
        return;
    }
    const first = try node_shared.array_at(rt, found.results, 0);
    const address = field(rt, first, "address");
    var result_family = field_number(rt, first, "family");
    if (family != 0) {
        result_family = @floatFromInt(family);
    }
    if (is_function(callback)) {
        const family_value = value_module.from_number(result_family);
        try settle_result(rt, task, address, family_value);
        return;
    }
    const item = object.create_plain_object(rt);
    set_field(rt, item, "address", address);
    set_field_number(rt, item, "family", result_family);
    try settle_result(rt, task, item, undefined_value);
}

//
// Runs a lookupService task: the hostname from the hosts file or a PTR
// query, and the service name for the port, as getnameinfo gives them.
//
pub fn run_lookup_service_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const address_value = field(rt, task, "hostname");
    var address = text_bytes(rt, address_value);
    defer address.deinit(runtime_state.system_allocator(rt));
    const port: u16 = @intFromFloat(field_number(rt, task, "port"));
    var hostname = undefined_value;
    if (platform_module.__socket_parse_numeric(address.items, port)) |numeric| {
        // Windows' getnameinfo answers, as node's lookupService asks it, with names such
        // as the computer's own name for a loopback address.
        var name_buffer: [1025 * 3]u8 = undefined;
        if (platform_module.socket_name_info(&rt.platform, &numeric.endpoint, &name_buffer)) |name| {
            hostname = text_from_bytes(rt, name);
        }
    }
    if (hostname == undefined_value) {
        hostname = try reverse_hostname(rt, state, address.items);
    }
    if (hostname == undefined_value) {
        hostname = address_value;
    }
    var service = service_name(rt, port);
    defer service.deinit(runtime_state.system_allocator(rt));
    const service_value = text_from_bytes(rt, service.items);
    const callback = field(rt, task, "callback");
    if (is_function(callback)) {
        try settle_result(rt, task, hostname, service_value);
        return;
    }
    const item = object.create_plain_object(rt);
    set_field(rt, item, "hostname", hostname);
    set_field(rt, item, "service", service_value);
    try settle_result(rt, task, item, undefined_value);
}

//
// Returns the first hostname for an address, from the hosts file or a PTR
// query to the system nameservers, or undefined when neither names it.
//
pub fn reverse_hostname(rt: *Runtime, state: Value, address: []const u8) Thrown!Value {
    assert(address.len > 0);
    const names = try hosts_names(rt, address);
    if (try node_shared.array_length(rt, names) > 0) {
        return try node_shared.array_at(rt, names, 0);
    }
    var reverse_buffer: [128]u8 = undefined;
    const reverse = core.reverse_name(address, &reverse_buffer) orelse return undefined_value;
    const record = make_record(rt);
    set_field(rt, record, "servers", try system_servers(rt));
    set_field_number(rt, record, "timeout", -1);
    set_field_number(rt, record, "tries", 2);
    set_field_number(rt, record, "maxTimeout", 0);
    set_field_number(rt, record, "generation", 0);
    var message: [65536]u8 = undefined;
    var answers: [64]core.Answer = [_]core.Answer{.{}} ** 64;
    const outcome = try run_query(
        rt,
        state,
        record,
        reverse,
        core.RecordType.PTR,
        &message,
        &answers,
    );
    if (outcome.code.len > 0) {
        return undefined_value;
    }
    for (answers[0..outcome.answer_count]) |*answer| {
        if (answer.record_type == core.RecordType.PTR) {
            const entry = try record_result(rt, state, &message, answer, false);
            if (entry != undefined_value) {
                return entry;
            }
        }
    }
    return undefined_value;
}

//
// Runs a resolver query task and settles it, as onresolve does in
// callback_resolver.js and promises.js. A reverse query asks for the PTR
// records of the reversed address and gives their names.
//
pub fn run_query_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(task));
    const record = field(rt, task, "record");
    const generation = field_number(rt, task, "generation");
    const binding_value = field(rt, task, "bindingName");
    var binding = text_bytes(rt, binding_value);
    defer binding.deinit(runtime_state.system_allocator(rt));
    const hostname_value = field(rt, task, "hostname");
    var hostname = text_bytes(rt, hostname_value);
    defer hostname.deinit(runtime_state.system_allocator(rt));
    if (field_number(rt, record, "generation") != generation) {
        const servers = field(rt, record, "servers");
        if (try node_shared.array_length(rt, servers) > 0) {
            const thrown = try make_dns_exception(
                rt,
                "ECANCELLED",
                binding.items,
                hostname.items,
            );
            try settle_error(rt, task, thrown);
            return;
        }
    }
    const record_type: u16 = @intFromFloat(field_number(rt, task, "recordType"));
    var query_name_buffer: [256]u8 = undefined;
    var query_name: []const u8 = hostname.items;
    if (std.mem.eql(u8, binding.items, "getHostByAddr")) {
        if (core.is_ip(hostname.items) == 0) {
            const thrown = try make_dns_exception(rt, "EINVAL", binding.items, hostname.items);
            try settle_error(rt, task, thrown);
            return;
        }
        query_name = core.reverse_name(hostname.items, &query_name_buffer) orelse {
            const thrown = try make_dns_exception(rt, "EINVAL", binding.items, hostname.items);
            try settle_error(rt, task, thrown);
            return;
        };
    }
    var message: [65536]u8 = undefined;
    var answers: [64]core.Answer = [_]core.Answer{.{}} ** 64;
    const outcome = try run_query(
        rt,
        state,
        record,
        query_name,
        record_type,
        &message,
        &answers,
    );
    if (outcome.code.len > 0) {
        const thrown = try make_dns_exception(rt, outcome.code, binding.items, hostname.items);
        try settle_error(rt, task, thrown);
        return;
    }
    const ttl = field(rt, task, "ttl") == value_module.true_value;
    const result = try query_result(
        rt,
        state,
        &message,
        answers[0..outcome.answer_count],
        record_type,
        ttl,
    );
    if (result == undefined_value) {
        const thrown = try make_dns_exception(rt, "ENODATA", binding.items, hostname.items);
        try settle_error(rt, task, thrown);
        return;
    }
    if (object.is_array(result)) {
        if (try node_shared.array_length(rt, result) == 0) {
            const thrown = try make_dns_exception(rt, "ENODATA", binding.items, hostname.items);
            try settle_error(rt, task, thrown);
            return;
        }
    }
    try settle_result(rt, task, result, undefined_value);
}

//
// Makes a promise and its resolve and reject functions, as the promises
// module makes one for each query, and returns them in a record.
//
pub fn make_promise_record(rt: *Runtime) Thrown!Value {
    const constructor = runtime_state.intrinsic(rt, .promise_constructor);
    const made = make_record(rt);
    const executor = make_function(
        rt,
        made,
        promise_executor_body,
        "",
        2,
        made,
    );
    const promise_value = try function.construct(rt, constructor, &.{executor}, constructor);
    assert(value_module.is_object(promise_value));
    set_field(rt, made, "promise", promise_value);
    assert(is_function(field(rt, made, "resolve")));
    return made;
}

//
// Stores the resolve and reject functions a promise executor is given in
// the record the executor holds in its second slot. The record is also
// the function's state slot, which this body does not read as state.
//
pub fn promise_executor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const made = task_of(call);
    assert(value_module.is_object(made));
    set_field(rt, made, "resolve", argument(call, 0));
    set_field(rt, made, "reject", argument(call, 1));
    assert(is_function(field(rt, made, "resolve")));
    return undefined_value;
}

//
// The parsed lookup options: family, hints, all and the result order, as
// lib/dns.js and internal/dns/promises.js parse them.
//
pub const LookupOptions = struct {
    family: u32,
    hints: u32,
    all: bool,
    order: []const u8,
};

//
// Parses lookup options the callback way, following lib/dns.js: a number
// is the family, an object holds hints, family (a number or the strings
// IPv4 and IPv6), all, verbatim and order, checked in that order. The
// caller has already settled which argument is the callback.
//
pub fn parse_lookup_options(
    rt: *Runtime,
    state: Value,
    options: Value,
    order_buffer: *[16]u8,
) Thrown!LookupOptions {
    assert(value_module.is_object(state));
    var result: LookupOptions = .{
        .family = 0,
        .hints = 0,
        .all = false,
        .order = "verbatim",
    };
    const default_order = try node_shared.state_get(rt, state, "dnsOrder");
    var default_bytes = text_bytes(rt, default_order);
    defer default_bytes.deinit(runtime_state.system_allocator(rt));
    @memcpy(order_buffer[0..default_bytes.items.len], default_bytes.items);
    result.order = order_buffer[0..default_bytes.items.len];
    if (value_module.is_number(options)) {
        try validate_one_of_numbers(rt, state, options, "family", &.{ 0, 4, 6 });
        result.family = @intFromFloat(value_module.to_number_unchecked(options) + 0);
        return result;
    }
    if (options == undefined_value or options == null_value) {
        return result;
    }
    if (!value_module.is_object(options)) {
        const expected = try text_array(rt, &.{ "integer", "object" });
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    }
    const hints = try node_shared.property(rt, options, "hints");
    if (!value_module.is_nullish(hints)) {
        try validate_number(rt, state, hints, "options.hints");
        const number = value_module.to_number_unchecked(hints);
        result.hints = @truncate(@as(u64, @intFromFloat(@mod(number, 4294967296.0))));
        try validate_hints(rt, state, result.hints);
    }
    const family = try node_shared.property(rt, options, "family");
    if (!value_module.is_nullish(family)) {
        var matched = false;
        if (value_module.is_string(family)) {
            var bytes = text_bytes(rt, family);
            defer bytes.deinit(runtime_state.system_allocator(rt));
            if (std.mem.eql(u8, bytes.items, "IPv4")) {
                result.family = 4;
                matched = true;
            }
            if (std.mem.eql(u8, bytes.items, "IPv6")) {
                result.family = 6;
                matched = true;
            }
        }
        if (!matched) {
            try validate_one_of_numbers(rt, state, family, "options.family", &.{ 0, 4, 6 });
            result.family = @intFromFloat(value_module.to_number_unchecked(family) + 0);
        }
    }
    const all = try node_shared.property(rt, options, "all");
    if (!value_module.is_nullish(all)) {
        try validate_boolean(rt, state, all, "options.all");
        result.all = all == value_module.true_value;
    }
    const verbatim = try node_shared.property(rt, options, "verbatim");
    if (!value_module.is_nullish(verbatim)) {
        try validate_boolean(rt, state, verbatim, "options.verbatim");
        if (verbatim == value_module.true_value) {
            result.order = "verbatim";
        } else {
            result.order = "ipv4first";
        }
    }
    const order = try node_shared.property(rt, options, "order");
    if (!value_module.is_nullish(order)) {
        try validate_one_of_strings(
            rt,
            state,
            order,
            "options.order",
            &.{ "verbatim", "ipv4first", "ipv6first" },
        );
        var bytes = text_bytes(rt, order);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        @memcpy(order_buffer[0..bytes.items.len], bytes.items);
        result.order = order_buffer[0..bytes.items.len];
    }
    assert(result.family == 0 or result.family == 4 or result.family == 6);
    return result;
}

//
// Makes a request object with node's keys in node's order and a
// constructor named as node's request wrap class, for lookup,
// lookupService and the query functions to return.
//
pub fn make_request(
    rt: *Runtime,
    state: Value,
    constructor_name: []const u8,
) Value {
    assert(constructor_name.len > 0);
    const cache_name = constructor_name;
    const cached = node_shared.state_get(rt, state, cache_name) catch undefined_value;
    var prototype = cached;
    if (!value_module.is_object(prototype)) {
        prototype = object.create_plain_object(rt);
        const constructor = make_function(
            rt,
            state,
            request_constructor_body,
            constructor_name,
            0,
            undefined_value,
        );
        node_shared.define_data(
            rt,
            prototype,
            "constructor",
            constructor,
            attribute.writable | attribute.configurable,
        );
        node_shared.state_set(rt, state, cache_name, prototype);
    }
    const made = object.create_object(rt, prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// The body of a request wrap constructor, which a program cannot reach
// except through a request's prototype chain.
//
pub fn request_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// The oncomplete function a request carries, which node's binding calls
// and a program calling it itself finds does nothing here, since the
// completion runs through the queued task.
//
pub fn oncomplete_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// dns.lookup(hostname, [options,] callback), following lib/dns.js: parse
// the arguments in node's order, answer a numeric hostname on the next
// tick, and queue the rest. Returns the request object, or an empty
// object for a numeric hostname, as node does.
//
pub fn lookup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const hostname = argument(call, 0);
    var options = argument(call, 1);
    var callback = argument(call, 2);
    if (conversions.to_boolean(hostname)) {
        try validate_string_without_null_bytes(rt, state, hostname, "hostname");
    }
    if (is_function(options)) {
        callback = options;
        options = undefined_value;
    } else if (value_module.is_number(options)) {
        try validate_function(rt, state, callback, "callback");
    } else if (options != undefined_value and options != null_value and
        !value_module.is_object(options))
    {
        if (call.arguments.len == 2) {
            try validate_function(rt, state, options, "callback");
        } else {
            try validate_function(rt, state, callback, "callback");
        }
        const expected = try text_array(rt, &.{ "integer", "object" });
        return throw_invalid_arg_type(rt, state, "options", expected, options);
    } else {
        try validate_function(rt, state, callback, "callback");
    }
    var order_buffer: [16]u8 = undefined;
    const parsed = try parse_lookup_options(rt, state, options, &order_buffer);
    if (!conversions.to_boolean(hostname)) {
        return throw_invalid_arg_value(
            rt,
            state,
            "hostname",
            "must be a non-empty string",
            hostname,
        );
    }
    var hostname_bytes = text_bytes(rt, hostname);
    defer hostname_bytes.deinit(runtime_state.system_allocator(rt));
    const matched_family = core.is_ip(hostname_bytes.items);
    if (matched_family != 0) {
        const task = make_record(rt);
        set_field(rt, task, "action", node_shared.text_value(rt, "numericLookup"));
        set_field(rt, task, "callback", callback);
        set_field(rt, task, "hostname", hostname);
        set_field_number(rt, task, "family", @floatFromInt(matched_family));
        var all_value = value_module.false_value;
        if (parsed.all) {
            all_value = value_module.true_value;
        }
        set_field(rt, task, "all", all_value);
        queue_next_tick(rt, state, task);
        return object.create_plain_object(rt);
    }
    const req = make_request(rt, state, "GetAddrInfoReqWrap");
    set_field(rt, req, "callback", callback);
    set_field_number(rt, req, "family", @floatFromInt(parsed.family));
    set_field(rt, req, "hostname", hostname);
    const oncomplete = make_function(rt, state, oncomplete_body, "oncomplete", 2, undefined_value);
    set_field(rt, req, "oncomplete", oncomplete);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "lookup"));
    set_field(rt, task, "callback", callback);
    set_field(rt, task, "hostname", hostname);
    set_field_number(rt, task, "family", @floatFromInt(parsed.family));
    set_field_number(rt, task, "hints", @floatFromInt(parsed.hints));
    set_field(rt, task, "order", text_from_bytes(rt, parsed.order));
    var all_value = value_module.false_value;
    if (parsed.all) {
        all_value = value_module.true_value;
    }
    set_field(rt, task, "all", all_value);
    queue_task(rt, state, task);
    assert(value_module.is_object(req));
    return req;
}

//
// Queues a numeric lookup callback on the next tick, as lib/dns.js does
// with process.nextTick for a hostname that is already an address.
//
pub fn queue_next_tick(rt: *Runtime, state: Value, task: Value) void {
    assert(value_module.is_object(task));
    set_field(rt, task, "state", state);
    const run = make_function(rt, state, numeric_lookup_body, "", 0, task);
    const process = node_shared.state_get(rt, state, "process") catch unreachable;
    const next_tick = node_shared.property(rt, process, "nextTick") catch unreachable;
    _ = call_value(rt, next_tick, process, &.{run}) catch unreachable;
}

//
// Runs a numeric lookup callback: the address and family, or the address
// array when all was set.
//
pub fn numeric_lookup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = task_of(call);
    const callback = field(rt, task, "callback");
    const hostname = field(rt, task, "hostname");
    const family = field_number(rt, task, "family");
    if (field(rt, task, "all") == value_module.true_value) {
        const item = object.create_plain_object(rt);
        set_field(rt, item, "address", hostname);
        set_field_number(rt, item, "family", family);
        const made = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, made, item);
        _ = try call_value(rt, callback, undefined_value, &.{ null_value, made });
        return undefined_value;
    }
    const family_value = value_module.from_number(family);
    _ = try call_value(rt, callback, undefined_value, &.{ null_value, hostname, family_value });
    return undefined_value;
}

//
// dns.lookupService(address, port, callback), following lib/dns.js: the
// count check first, then address, port and callback validation, then
// the queued getnameinfo work. Returns the request object.
//
pub fn lookup_service_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    if (call.arguments.len != 3) {
        return throw_missing_args(rt, state, &.{ "address", "port", "callback" });
    }
    const address = argument(call, 0);
    const port_value = argument(call, 1);
    const callback = argument(call, 2);
    try validate_string(rt, state, address, "address");
    var address_bytes = text_bytes(rt, address);
    defer address_bytes.deinit(runtime_state.system_allocator(rt));
    if (core.is_ip(address_bytes.items) == 0) {
        return throw_invalid_arg_value(rt, state, "address", "", address);
    }
    const port = try validate_port(rt, state, port_value);
    try validate_function(rt, state, callback, "callback");
    const req = make_request(rt, state, "GetNameInfoReqWrap");
    set_field(rt, req, "callback", callback);
    set_field(rt, req, "hostname", address);
    set_field_number(rt, req, "port", port);
    const oncomplete = make_function(
        rt,
        state,
        oncomplete_body,
        "onlookupservice",
        3,
        undefined_value,
    );
    set_field(rt, req, "oncomplete", oncomplete);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "lookupService"));
    set_field(rt, task, "callback", callback);
    set_field(rt, task, "hostname", address);
    set_field_number(rt, task, "port", port);
    queue_task(rt, state, task);
    assert(value_module.is_object(req));
    return req;
}

//
// Returns the query kind for a binding name, which the query functions
// hold in their second slot.
//
pub fn kind_of_binding(binding: []const u8) QueryKind {
    assert(binding.len > 0);
    for (query_kinds) |kind| {
        if (std.mem.eql(u8, kind.binding, binding)) {
            return kind;
        }
    }
    unreachable;
}

//
// Returns whether the called function is one of the bound module
// functions, which run on the default resolver whatever this is, as
// node's bindDefaultResolver binds them. make_bound_function marks them
// in the third slot.
//
pub fn is_bound(call: *const NativeCall) bool {
    assert(value_module.is_object(call.callee));
    return define.slots_of(call.callee)[2] == value_module.true_value;
}

//
// Returns the resolver record a query runs on: the instance record when
// this is a Resolver instance, and the default resolver otherwise, which
// is where the bound module functions land. A this that is neither is
// node's TypeError from reading _handle of it, reported as such.
//
pub fn record_for_query(
    rt: *Runtime,
    state: Value,
    this: Value,
    bound: bool,
    reading: []const u8,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (bound) {
        return default_resolver(rt, state);
    }
    if (try record_of_instance(rt, state, this)) |record| {
        return record;
    }
    if (this == undefined_value or this == null_value) {
        return default_resolver(rt, state);
    }
    if (value_module.is_object(this)) {
        const handle = node_shared.property(rt, this, "_handle") catch undefined_value;
        if (handle == undefined_value) {
            const gpa = runtime_state.system_allocator(rt);
            var message: std.ArrayList(u8) = .empty;
            defer message.deinit(gpa);
            const head = "Cannot read properties of undefined (reading '";
            message.appendSlice(gpa, head) catch out_of_memory(rt);
            message.appendSlice(gpa, reading) catch out_of_memory(rt);
            message.appendSlice(gpa, "')") catch out_of_memory(rt);
            return errors.throw_type_error(rt, message.items);
        }
    }
    return default_resolver(rt, state);
}

//
// The query function the resolver factory makes, callback form, following
// callback_resolver.js: name and callback validation in node's order,
// the ttl option read from a third argument's place, the request object
// returned, and the work queued.
//
pub fn query_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var binding = held_text(rt, call);
    defer binding.deinit(runtime_state.system_allocator(rt));
    const kind = kind_of_binding(binding.items);
    const name = argument(call, 0);
    var callback = argument(call, 1);
    var options = undefined_value;
    if (call.arguments.len > 2) {
        options = callback;
        callback = argument(call, 2);
    }
    try validate_string_without_null_bytes(rt, state, name, "name");
    try validate_function(rt, state, callback, "callback");
    const record = try record_for_query(rt, state, call.this, is_bound(call), kind.binding);
    if (std.mem.eql(u8, kind.binding, "getHostByAddr")) {
        var name_bytes = text_bytes(rt, name);
        defer name_bytes.deinit(runtime_state.system_allocator(rt));
        if (core.is_ip(name_bytes.items) == 0) {
            const thrown = try make_dns_exception(
                rt,
                "EINVAL",
                kind.binding,
                name_bytes.items,
            );
            return runtime_state.throw_value(rt, thrown);
        }
    }
    var ttl = false;
    if (value_module.is_object(options)) {
        const ttl_value = try node_shared.property(rt, options, "ttl");
        ttl = conversions.to_boolean(ttl_value);
    }
    const req = make_request(rt, state, "QueryReqWrap");
    set_field(rt, req, "bindingName", text_from_bytes(rt, binding.items));
    set_field(rt, req, "callback", callback);
    set_field(rt, req, "hostname", name);
    const oncomplete = make_function(rt, state, oncomplete_body, "onresolve", 3, undefined_value);
    set_field(rt, req, "oncomplete", oncomplete);
    var ttl_value = value_module.false_value;
    if (ttl) {
        ttl_value = value_module.true_value;
    }
    set_field(rt, req, "ttl", ttl_value);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "query"));
    set_field(rt, task, "callback", callback);
    set_field(rt, task, "record", record);
    set_field_number(rt, task, "generation", field_number(rt, record, "generation"));
    set_field(rt, task, "bindingName", text_from_bytes(rt, binding.items));
    set_field(rt, task, "hostname", name);
    set_field_number(rt, task, "recordType", @floatFromInt(kind.record_type));
    set_field(rt, task, "ttl", ttl_value);
    queue_task(rt, state, task);
    assert(value_module.is_object(req));
    return req;
}

//
// Resolver.prototype.resolve(hostname, [rrtype,] callback), following
// callback_resolver.js: a string rrtype picks the query, a function is
// the callback for an A query, and anything else throws node's errors.
//
pub fn resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const hostname = argument(call, 0);
    var rrtype = argument(call, 1);
    var callback = argument(call, 2);
    if (value_module.is_string(rrtype)) {
        var bytes = text_bytes(rt, rrtype);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        for (query_kinds) |kind| {
            const type_name = core.record_type_name(kind.record_type) orelse continue;
            if (std.mem.eql(u8, bytes.items, type_name)) {
                return call_query(rt, state, call.this, is_bound(call), kind, hostname, callback);
            }
        }
        return throw_invalid_arg_value(rt, state, "rrtype", "", rrtype);
    }
    if (is_function(rrtype)) {
        callback = rrtype;
        rrtype = undefined_value;
        return call_query(rt, state, call.this, is_bound(call), query_kinds[1], hostname, callback);
    }
    const expected = node_shared.text_value(rt, "string");
    return throw_invalid_arg_type(rt, state, "rrtype", expected, rrtype);
}

//
// Calls the query function for a kind with this, hostname and callback,
// as resolve does through the resolveMap.
//
pub fn call_query(
    rt: *Runtime,
    state: Value,
    this: Value,
    bound: bool,
    kind: QueryKind,
    hostname: Value,
    callback: Value,
) Thrown!Value {
    assert(kind.binding.len > 0);
    const query = make_function(
        rt,
        state,
        query_body,
        kind.binding,
        2,
        node_shared.text_value(rt, kind.binding),
    );
    if (bound) {
        define.slots_of(query)[2] = value_module.true_value;
    }
    return call_value(rt, query, this, &.{ hostname, callback });
}

//
// dns.promises.lookup(hostname, [options]), following
// internal/dns/promises.js: the same parsing as the callback form except
// family takes only numbers, an empty hostname rejects, and a numeric
// hostname resolves at once.
//
pub fn promises_lookup_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const hostname = argument(call, 0);
    const options = argument(call, 1);
    if (conversions.to_boolean(hostname)) {
        try validate_string_without_null_bytes(rt, state, hostname, "hostname");
    }
    var order_buffer: [16]u8 = undefined;
    const parsed = try parse_promises_lookup_options(rt, state, options, &order_buffer);
    const made = try make_promise_record(rt);
    if (!conversions.to_boolean(hostname)) {
        const thrown = try make_invalid_arg_value(
            rt,
            state,
            "hostname",
            "must be a non-empty string",
            hostname,
        );
        const reject = field(rt, made, "reject");
        _ = try call_value(rt, reject, undefined_value, &.{thrown});
        return field(rt, made, "promise");
    }
    var hostname_bytes = text_bytes(rt, hostname);
    defer hostname_bytes.deinit(runtime_state.system_allocator(rt));
    const matched_family = core.is_ip(hostname_bytes.items);
    if (matched_family != 0) {
        const item = object.create_plain_object(rt);
        set_field(rt, item, "address", hostname);
        set_field_number(rt, item, "family", @floatFromInt(matched_family));
        var result = item;
        if (parsed.all) {
            result = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, result, item);
        }
        const resolve = field(rt, made, "resolve");
        _ = try call_value(rt, resolve, undefined_value, &.{result});
        return field(rt, made, "promise");
    }
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "lookup"));
    set_field(rt, task, "resolve", field(rt, made, "resolve"));
    set_field(rt, task, "reject", field(rt, made, "reject"));
    set_field(rt, task, "hostname", hostname);
    set_field_number(rt, task, "family", @floatFromInt(parsed.family));
    set_field_number(rt, task, "hints", @floatFromInt(parsed.hints));
    set_field(rt, task, "order", text_from_bytes(rt, parsed.order));
    var all_value = value_module.false_value;
    if (parsed.all) {
        all_value = value_module.true_value;
    }
    set_field(rt, task, "all", all_value);
    queue_task(rt, state, task);
    return field(rt, made, "promise");
}

//
// Parses promises lookup options, which differ from the callback form in
// family: only the numbers 0, 4 and 6, with no IPv4 or IPv6 strings, as
// internal/dns/promises.js validates it.
//
pub fn parse_promises_lookup_options(
    rt: *Runtime,
    state: Value,
    options: Value,
    order_buffer: *[16]u8,
) Thrown!LookupOptions {
    assert(value_module.is_object(state));
    if (value_module.is_object(options)) {
        const family = try node_shared.property(rt, options, "family");
        if (!value_module.is_nullish(family)) {
            if (value_module.is_string(family)) {
                try validate_one_of_numbers(rt, state, family, "options.family", &.{ 0, 4, 6 });
            }
        }
    }
    return parse_lookup_options(rt, state, options, order_buffer);
}

//
// Makes an ERR_INVALID_ARG_VALUE error without throwing it, for the
// promises lookup rejection.
//
pub fn make_invalid_arg_value(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    reason: []const u8,
    received: Value,
) Thrown!Value {
    assert(name.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    const name_value = node_shared.text_value(rt, name);
    const reason_value = node_shared.text_value(rt, reason);
    const made = try function.construct(
        rt,
        constructor,
        &.{ name_value, received, reason_value },
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// dns.promises.lookupService(address, port), following
// internal/dns/promises.js: count, address and port validation in node's
// order, then the queued work settling the promise.
//
pub fn promises_lookup_service_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    if (call.arguments.len != 2) {
        return throw_missing_args(rt, state, &.{ "address", "port" });
    }
    const address = argument(call, 0);
    const port_value = argument(call, 1);
    try validate_string(rt, state, address, "address");
    var address_bytes = text_bytes(rt, address);
    defer address_bytes.deinit(runtime_state.system_allocator(rt));
    if (core.is_ip(address_bytes.items) == 0) {
        return throw_invalid_arg_value(rt, state, "address", "", address);
    }
    const port = try validate_port(rt, state, port_value);
    const made = try make_promise_record(rt);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "lookupService"));
    set_field(rt, task, "resolve", field(rt, made, "resolve"));
    set_field(rt, task, "reject", field(rt, made, "reject"));
    set_field(rt, task, "hostname", address);
    set_field_number(rt, task, "port", port);
    queue_task(rt, state, task);
    return field(rt, made, "promise");
}

//
// The promises query function, following internal/dns/promises.js: name
// validation, the ttl option, and a promise the queued work settles.
//
pub fn promises_query_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var binding = held_text(rt, call);
    defer binding.deinit(runtime_state.system_allocator(rt));
    const kind = kind_of_binding(binding.items);
    const name = argument(call, 0);
    const options = argument(call, 1);
    try validate_string_without_null_bytes(rt, state, name, "name");
    const record = try record_for_query(rt, state, call.this, is_bound(call), kind.binding);
    var ttl = false;
    if (value_module.is_object(options)) {
        const ttl_value = try node_shared.property(rt, options, "ttl");
        ttl = conversions.to_boolean(ttl_value);
    }
    const made = try make_promise_record(rt);
    const task = make_record(rt);
    set_field(rt, task, "action", node_shared.text_value(rt, "query"));
    set_field(rt, task, "resolve", field(rt, made, "resolve"));
    set_field(rt, task, "reject", field(rt, made, "reject"));
    set_field(rt, task, "record", record);
    set_field_number(rt, task, "generation", field_number(rt, record, "generation"));
    set_field(rt, task, "bindingName", text_from_bytes(rt, binding.items));
    set_field(rt, task, "hostname", name);
    set_field_number(rt, task, "recordType", @floatFromInt(kind.record_type));
    var ttl_value = value_module.false_value;
    if (ttl) {
        ttl_value = value_module.true_value;
    }
    set_field(rt, task, "ttl", ttl_value);
    queue_task(rt, state, task);
    return field(rt, made, "promise");
}

//
// Promises Resolver.prototype.resolve(hostname, [rrtype]), following
// internal/dns/promises.js.
//
pub fn promises_resolve_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const hostname = argument(call, 0);
    const rrtype = argument(call, 1);
    if (rrtype != undefined_value) {
        try validate_string(rt, state, rrtype, "rrtype");
        var bytes = text_bytes(rt, rrtype);
        defer bytes.deinit(runtime_state.system_allocator(rt));
        for (query_kinds) |kind| {
            const type_name = core.record_type_name(kind.record_type) orelse continue;
            if (std.mem.eql(u8, bytes.items, type_name)) {
                return call_promises_query(rt, state, call.this, is_bound(call), kind, hostname);
            }
        }
        return throw_invalid_arg_value(rt, state, "rrtype", "", rrtype);
    }
    return call_promises_query(rt, state, call.this, is_bound(call), query_kinds[1], hostname);
}

//
// Calls the promises query function for a kind.
//
pub fn call_promises_query(
    rt: *Runtime,
    state: Value,
    this: Value,
    bound: bool,
    kind: QueryKind,
    hostname: Value,
) Thrown!Value {
    assert(kind.binding.len > 0);
    const query = make_function(
        rt,
        state,
        promises_query_body,
        kind.binding,
        2,
        node_shared.text_value(rt, kind.binding),
    );
    if (bound) {
        define.slots_of(query)[2] = value_module.true_value;
    }
    return call_value(rt, query, this, &.{hostname});
}

//
// Validates Resolver options the way ResolverBase does: timeout, tries
// and maxTimeout in that order, each read from a spread of the options,
// so a non-object options value reads as no options. Returns the three
// values in a record.
//
pub fn validate_resolver_options(
    rt: *Runtime,
    state: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = make_record(rt);
    var timeout_value = undefined_value;
    var tries_value = undefined_value;
    var max_timeout_value = undefined_value;
    if (value_module.is_object(options)) {
        timeout_value = try node_shared.property(rt, options, "timeout");
        tries_value = try node_shared.property(rt, options, "tries");
        max_timeout_value = try node_shared.property(rt, options, "maxTimeout");
    }
    var timeout: f64 = -1;
    if (timeout_value != undefined_value) {
        timeout = try validate_int32(rt, state, timeout_value, "options.timeout", -1, 2147483647);
    }
    var tries: f64 = 4;
    if (tries_value != undefined_value) {
        tries = try validate_int32(rt, state, tries_value, "options.tries", 1, 2147483647);
    }
    var max_timeout: f64 = 0;
    if (max_timeout_value != undefined_value) {
        max_timeout = try validate_int32(
            rt,
            state,
            max_timeout_value,
            "options.maxTimeout",
            0,
            4294967295,
        );
    }
    set_field_number(rt, made, "timeout", timeout);
    set_field_number(rt, made, "tries", tries);
    set_field_number(rt, made, "maxTimeout", max_timeout);
    assert(field_number(rt, made, "tries") == tries);
    return made;
}

//
// The Resolver constructor body, shared by the callback and promises
// classes: validate the options, make the record and the _handle object
// node gives each instance, and keep the record in the WeakMap.
//
pub fn resolver_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    try node_shared.require_new(rt, call, "Resolver");
    const options = argument(call, 0);
    const validated = try validate_resolver_options(rt, state, options);
    const prototype = try node_shared.prototype_from_new_target(
        rt,
        call,
        field(rt, call.callee, "prototype"),
    );
    const instance = object.create_object(rt, prototype);
    const record = try make_resolver_record(
        rt,
        state,
        field_number(rt, validated, "timeout"),
        field_number(rt, validated, "tries"),
        field_number(rt, validated, "maxTimeout"),
    );
    const instances = try node_shared.state_get(rt, state, "instances");
    _ = try node_shared.call_weak_map(rt, instances, "set", &.{ instance, record });
    const handle = make_handle(rt, state, record);
    node_shared.define_data(rt, instance, "_handle", handle, attribute.default_data);
    assert(value_module.is_object(instance));
    return instance;
}

//
// Makes the _handle object a Resolver instance carries, with the channel
// methods node's ChannelWrap gives it, each bound to the record through
// its second slot.
//
pub fn make_handle(rt: *Runtime, state: Value, record: Value) Value {
    assert(value_module.is_object(record));
    const made = object.create_plain_object(rt);
    const names = [_][]const u8{ "cancel", "getServers", "setServers", "setLocalAddress" };
    for (names) |name| {
        const method = make_function(rt, state, handle_method_body, name, 1, record);
        node_shared.define_data(rt, made, name, method, attribute.default_data);
    }
    for (query_kinds) |kind| {
        const method = make_function(
            rt,
            state,
            handle_method_body,
            kind.binding,
            2,
            record,
        );
        node_shared.define_data(rt, made, kind.binding, method, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// A _handle method body: getServers and setServers work on the record,
// cancel bumps its generation, and the query methods are not called
// through the handle by this module, so they return undefined.
//
pub fn handle_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = task_of(call);
    const name_value = node_shared.property(rt, call.callee, "name") catch undefined_value;
    var name = text_bytes(rt, name_value);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (std.mem.eql(u8, name.items, "getServers")) {
        return servers_list(rt, record);
    }
    if (std.mem.eql(u8, name.items, "setServers")) {
        try set_servers(rt, state, record, argument(call, 0));
        return undefined_value;
    }
    if (std.mem.eql(u8, name.items, "cancel")) {
        const generation = field_number(rt, record, "generation");
        set_field_number(rt, record, "generation", generation + 1);
        return undefined_value;
    }
    assert(name.items.len > 0);
    return undefined_value;
}

//
// ResolverBase.prototype.cancel: cancels the resolver's outstanding
// queries, which settle with ECANCELLED.
//
pub fn cancel_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try record_for_query(rt, state, call.this, is_bound(call), "cancel");
    const generation = field_number(rt, record, "generation");
    set_field_number(rt, record, "generation", generation + 1);
    assert(field_number(rt, record, "generation") == generation + 1);
    return undefined_value;
}

//
// ResolverBase.prototype.getServers, and the bound module getServers:
// the resolver's servers as node reports them.
//
pub fn get_servers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try record_for_query(rt, state, call.this, is_bound(call), "getServers");
    return servers_list(rt, record);
}

//
// ResolverBase.prototype.setServers: validate and replace the servers.
//
pub fn set_servers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try record_for_query(rt, state, call.this, is_bound(call), "setServers");
    try set_servers(rt, state, record, argument(call, 0));
    return undefined_value;
}

//
// ResolverBase.prototype.setLocalAddress(ipv4, [ipv6]): validate the
// addresses in node's order and keep them on the record. The platform
// exchange does not bind a source address yet, which docs/dns.md
// records, so the values are held but do not change where queries leave
// from.
//
pub fn set_local_address_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const record = try record_for_query(rt, state, call.this, is_bound(call), "setLocalAddress");
    const ipv4 = argument(call, 0);
    const ipv6 = argument(call, 1);
    try validate_string_without_null_bytes(rt, state, ipv4, "ipv4");
    if (ipv6 != undefined_value) {
        try validate_string_without_null_bytes(rt, state, ipv6, "ipv6");
    }
    var ipv4_bytes = text_bytes(rt, ipv4);
    defer ipv4_bytes.deinit(runtime_state.system_allocator(rt));
    const first_family = core.is_ip(ipv4_bytes.items);
    if (first_family == 0) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "Invalid IP address.",
        );
    }
    if (ipv6 != undefined_value) {
        var ipv6_bytes = text_bytes(rt, ipv6);
        defer ipv6_bytes.deinit(runtime_state.system_allocator(rt));
        const second_family = core.is_ip(ipv6_bytes.items);
        if (second_family == 0) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Invalid IP address.",
            );
        }
        if (second_family == first_family) {
            var message: []const u8 = "Cannot specify two IPv4 addresses.";
            if (first_family == 6) {
                message = "Cannot specify two IPv6 addresses.";
            }
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                message,
            );
        }
    }
    set_field(rt, record, "local4", ipv4);
    set_field(rt, record, "local6", ipv6);
    assert(field(rt, record, "local4") == ipv4);
    return undefined_value;
}

//
// dns.getDefaultResultOrder: the order lookup results come back in.
//
pub fn get_default_result_order_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const order = try node_shared.state_get(rt, state, "dnsOrder");
    assert(value_module.is_string(order));
    return order;
}

//
// dns.setDefaultResultOrder(order): validate and keep the order, as
// internal/dns/utils.js does.
//
pub fn set_default_result_order_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const value = argument(call, 0);
    try validate_one_of_strings(
        rt,
        state,
        value,
        "dnsOrder",
        &.{ "verbatim", "ipv4first", "ipv6first" },
    );
    node_shared.state_set(rt, state, "dnsOrder", value);
    assert(try node_shared.state_get(rt, state, "dnsOrder") == value);
    return undefined_value;
}

//
// dns.setServers(servers), following defaultResolverSetServers in
// lib/dns.js: make a fresh Resolver, set its servers, make it the
// default, and rebind the module functions to it. The promises module's
// setServers does the same for its own Resolver class, as
// internal/dns/promises.js does, sharing the default record here.
//
pub fn set_default_servers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const servers = argument(call, 0);
    const record = try make_resolver_record(rt, state, -1, 4, 0);
    try set_servers(rt, state, record, servers);
    node_shared.state_set(rt, state, "defaultResolver", record);
    try rebind_default_resolver(rt, state);
    assert(try default_resolver(rt, state) == record);
    return undefined_value;
}

//
// Rebinds the resolver functions on both module objects to the default
// resolver, as bindDefaultResolver does after setServers: fresh bound
// functions in resolverKeys order, replacing the old properties.
//
pub fn rebind_default_resolver(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const module_object = try node_shared.state_get(rt, state, "moduleObject");
    if (value_module.is_object(module_object)) {
        try bind_resolver_keys(rt, state, module_object, false);
    }
    const promises_object = try node_shared.state_get(rt, state, "promisesObject");
    if (value_module.is_object(promises_object)) {
        try bind_resolver_keys(rt, state, promises_object, true);
    }
}

//
// Binds the resolver keys onto a module object as bound functions named
// as node's bound functions are, in resolverKeys order. The callback
// module's resolve has length 3 and the promises module's length 2, as
// the functions they bind do.
//
pub fn bind_resolver_keys(
    rt: *Runtime,
    state: Value,
    target: Value,
    promises: bool,
) Thrown!void {
    assert(value_module.is_object(target));
    for (resolver_keys) |key| {
        const bound = try make_bound_function(rt, state, key, promises);
        try node_shared.set_property(rt, target, key, bound);
    }
    assert(value_module.is_object(target));
}

//
// Marks a function as bound to the default resolver, in its third slot,
// and returns it.
//
pub fn mark_bound(made: Value) Value {
    assert(value_module.is_object(made));
    define.slots_of(made)[2] = value_module.true_value;
    assert(define.slots_of(made)[2] == value_module.true_value);
    return made;
}

//
// Makes one bound resolver function for a module object: named bound and
// the binding name, with the length node's bound function has, running
// on the default resolver record.
//
pub fn make_bound_function(
    rt: *Runtime,
    state: Value,
    key: []const u8,
    promises: bool,
) Thrown!Value {
    assert(key.len > 0);
    const gpa = runtime_state.system_allocator(rt);
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(gpa);
    name.appendSlice(gpa, "bound ") catch out_of_memory(rt);
    if (std.mem.eql(u8, key, "getServers")) {
        name.appendSlice(gpa, "getServers") catch out_of_memory(rt);
        const made = make_function(rt, state, get_servers_body, name.items, 0, undefined_value);
        return mark_bound(made);
    }
    if (std.mem.eql(u8, key, "resolve")) {
        name.appendSlice(gpa, "resolve") catch out_of_memory(rt);
        if (promises) {
            const made = make_function(
                rt,
                state,
                promises_resolve_body,
                name.items,
                2,
                undefined_value,
            );
            return mark_bound(made);
        }
        const made = make_function(rt, state, resolve_body, name.items, 3, undefined_value);
        return mark_bound(made);
    }
    for (query_kinds) |kind| {
        if (std.mem.eql(u8, kind.method, key)) {
            name.appendSlice(gpa, kind.binding) catch out_of_memory(rt);
            const held = node_shared.text_value(rt, kind.binding);
            if (promises) {
                const made = make_function(rt, state, promises_query_body, name.items, 2, held);
                return mark_bound(made);
            }
            const made = make_function(rt, state, query_body, name.items, 2, held);
            return mark_bound(made);
        }
    }
    unreachable;
}

//
// Makes the Resolver class for one module, following createResolverClass:
// Resolver extends ResolverBase, the query methods are assigned on
// Resolver.prototype in node's order so they are enumerable, and resolve
// is assigned last. The promises class's methods settle promises.
//
pub fn make_resolver_class(rt: *Runtime, state: Value, promises: bool) Thrown!Value {
    assert(value_module.is_object(state));
    const base_prototype = object.create_plain_object(rt);
    const base = node_shared.create_class(
        rt,
        resolver_base_body,
        "ResolverBase",
        0,
        base_prototype,
        0,
        state,
    );
    node_shared.define_data(
        rt,
        base_prototype,
        "constructor",
        base,
        attribute.writable | attribute.configurable,
    );
    _ = node_shared.define_method_on(rt, base_prototype, "cancel", cancel_body, 0, state, false);
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "getServers",
        get_servers_body,
        0,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "setServers",
        set_servers_body,
        1,
        state,
        false,
    );
    _ = node_shared.define_method_on(
        rt,
        base_prototype,
        "setLocalAddress",
        set_local_address_body,
        2,
        state,
        false,
    );
    const prototype = object.create_object(rt, base_prototype);
    const resolver = node_shared.create_class(
        rt,
        resolver_constructor_body,
        "Resolver",
        0,
        prototype,
        base,
        state,
    );
    node_shared.define_data(
        rt,
        prototype,
        "constructor",
        resolver,
        attribute.writable | attribute.configurable,
    );
    for (query_kinds) |kind| {
        var method: Value = undefined;
        const held = node_shared.text_value(rt, kind.binding);
        if (promises) {
            method = make_function(rt, state, promises_query_body, kind.binding, 2, held);
        } else {
            method = make_function(rt, state, query_body, kind.binding, 2, held);
        }
        node_shared.define_data(rt, prototype, kind.method, method, attribute.default_data);
    }
    var resolve_method: Value = undefined;
    if (promises) {
        resolve_method = make_function(
            rt,
            state,
            promises_resolve_body,
            "resolve",
            2,
            undefined_value,
        );
    } else {
        resolve_method = make_function(rt, state, resolve_body, "resolve", 3, undefined_value);
    }
    node_shared.define_data(rt, prototype, "resolve", resolve_method, attribute.default_data);
    assert(value_module.is_object(resolver));
    return resolver;
}

//
// The ResolverBase constructor body, reached only through a Resolver
// instance's prototype chain or a subclass call.
//
pub fn resolver_base_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return resolver_constructor_body(rt, call);
}

//
// Defines one module property in export order: a writable, enumerable,
// configurable data property, as node's module object assignment makes.
//
pub fn define_export(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    node_shared.define_data(rt, target, name, value, attribute.default_data);
}

//
// Sets the Symbol(customPromisifyArgs) property lookup and lookupService
// carry, naming the callback arguments util.promisify collects, as
// lib/dns.js defines it.
//
pub fn define_promisify_args(
    rt: *Runtime,
    target: Value,
    first: []const u8,
    second: []const u8,
) Thrown!void {
    assert(first.len > 0);
    const symbol_constructor = runtime_state.intrinsic(rt, .symbol_constructor);
    const for_method = try node_shared.property(rt, symbol_constructor, "for");
    const key_text = node_shared.text_value(rt, "nodejs.util.promisify.custom");
    const key = try call_value(rt, for_method, symbol_constructor, &.{key_text});
    const made = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, first));
    _ = try node_shared.array_push(rt, made, node_shared.text_value(rt, second));
    object.define_property_with_attributes(rt, target, key, made, attribute.default_data);
    assert(value_module.is_object(target));
}

//
// Builds one module object in node's key order: lookup, lookupService,
// Resolver, the result order functions, setServers, the constants and
// error codes both modules carry, then the bound resolver functions.
// The promises module leaves the hint constants out and its lookup
// functions settle promises.
//
pub fn build_module(rt: *Runtime, state: Value, promises: bool) Thrown!Value {
    assert(value_module.is_object(state));
    const made = object.create_plain_object(rt);
    if (promises) {
        const lookup = make_function(
            rt,
            state,
            promises_lookup_body,
            "lookup",
            2,
            undefined_value,
        );
        define_export(rt, made, "lookup", lookup);
        const lookup_service = make_function(
            rt,
            state,
            promises_lookup_service_body,
            "lookupService",
            2,
            undefined_value,
        );
        define_export(rt, made, "lookupService", lookup_service);
    } else {
        const lookup = make_function(rt, state, lookup_body, "lookup", 3, undefined_value);
        try define_promisify_args(rt, lookup, "address", "family");
        define_export(rt, made, "lookup", lookup);
        const lookup_service = make_function(
            rt,
            state,
            lookup_service_body,
            "lookupService",
            3,
            undefined_value,
        );
        try define_promisify_args(rt, lookup_service, "hostname", "service");
        define_export(rt, made, "lookupService", lookup_service);
    }
    const resolver = try make_resolver_class(rt, state, promises);
    define_export(rt, made, "Resolver", resolver);
    const get_order = make_function(
        rt,
        state,
        get_default_result_order_body,
        "getDefaultResultOrder",
        0,
        undefined_value,
    );
    define_export(rt, made, "getDefaultResultOrder", get_order);
    const set_order = make_function(
        rt,
        state,
        set_default_result_order_body,
        "setDefaultResultOrder",
        1,
        undefined_value,
    );
    define_export(rt, made, "setDefaultResultOrder", set_order);
    const set_servers_fn = make_function(
        rt,
        state,
        set_default_servers_body,
        "defaultResolverSetServers",
        1,
        undefined_value,
    );
    define_export(rt, made, "setServers", set_servers_fn);
    if (!promises) {
        const flags = hint_flags(rt.platform.os);
        define_export(rt, made, "ADDRCONFIG", value_module.from_number(@floatFromInt(flags.addrconfig)));
        define_export(rt, made, "ALL", value_module.from_number(@floatFromInt(flags.all)));
        define_export(rt, made, "V4MAPPED", value_module.from_number(@floatFromInt(flags.v4mapped)));
    }
    for (error_code_names, error_code_values) |name, code| {
        define_export(rt, made, name, node_shared.text_value(rt, code));
    }
    try bind_resolver_keys(rt, state, made, promises);
    assert(value_module.is_object(made));
    return made;
}

//
// The promises getter on the dns module object: the dns/promises module
// object, made once and kept, as lib/dns.js defines it with a getter
// that returns the same object every time.
//
pub fn promises_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const existing = try node_shared.state_get(rt, state, "promisesObject");
    if (value_module.is_object(existing)) {
        return existing;
    }
    const made = try build_module(rt, state, true);
    node_shared.state_set(rt, state, "promisesObject", made);
    assert(value_module.is_object(made));
    return made;
}

//
// Evaluates node:dns: builds the module object, defines the promises
// getter last, and fills the exports in table order.
//
pub fn evaluate_dns(rt: *Runtime, index: u64) Thrown!void {
    const state = try state_for(rt, index);
    const existing = try node_shared.state_get(rt, state, "moduleObject");
    var made = existing;
    if (!value_module.is_object(made)) {
        made = try build_module(rt, state, false);
        node_shared.state_set(rt, state, "moduleObject", made);
        node_shared.define_accessor_on(
            rt,
            made,
            "promises",
            promises_getter_body,
            null,
            state,
            true,
        );
    }
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(made));
}

//
// Evaluates node:dns/promises: the same module object the dns promises
// getter returns, built once and shared.
//
pub fn evaluate_dns_promises(rt: *Runtime, index: u64) Thrown!void {
    const state = try state_for(rt, index);
    const existing = try node_shared.state_get(rt, state, "promisesObject");
    var made = existing;
    if (!value_module.is_object(made)) {
        made = try build_module(rt, state, true);
        node_shared.state_set(rt, state, "promisesObject", made);
    }
    try node_modules.set_export(rt, index, "default", made);
    for (promises_export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(made));
}

//
// The unit tests for this file, beside it.
//
comptime {
    _ = @import("node-dns.test.zig");
    _ = @import("node-dns-core.test.zig");
}

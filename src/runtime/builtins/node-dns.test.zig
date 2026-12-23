//
// Tests node-dns.zig: the export tables in node's order, the query kinds,
// the response code mapping, server parsing and listing, the module
// objects' key order and function names and lengths, the Resolver class
// form, and the validation errors, against a full runtime. The wire
// format itself is node-dns-core.test.zig's to test, and asking a
// nameserver is the smoke examples' and the platform layer's.
//

const std = @import("std");
const builtin = @import("builtin");
const array = @import("../array.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function_module = @import("../function.zig");
const node_dns = @import("node-dns.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A process.nextTick for the test state: queues its callback on the
// immediate queue, as the real process queues it on the tick queue.
//
fn next_tick_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const callback = define.argument(call, 0);
    const args = node_shared.make_array(rt);
    _ = event_loop.queue_immediate(rt, callback, args);
    return undefined_value;
}

//
// Makes a dns state for the tests: the error constructors from
// node-errors, a plain object standing in for Buffer and process, and
// the shared fields finish_state fills.
//
fn make_state(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    const errors_state = try node_errors.create_errors(rt);
    const names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_MISSING_ARGS",
        "ERR_OUT_OF_RANGE", "describeReceived",
    };
    for (names) |name| {
        const held = try node_shared.state_get(rt, errors_state, name);
        node_shared.state_set(rt, state, name, held);
    }
    node_shared.state_set(rt, state, "Buffer", object.create_plain_object(rt));
    const process = object.create_plain_object(rt);
    const next_tick = node_shared.make_plain_function(rt, next_tick_body, "nextTick", 1, state);
    node_dns.set_field(rt, process, "nextTick", next_tick);
    node_shared.state_set(rt, state, "process", process);
    try node_dns.finish_state(rt, state);
    return state;
}

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks an object's own enumerable string keys are `expected`, in
// order, as Object.keys gives them.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{target});
    try testing.expectEqual(@as(u64, expected.len), array.length_of(keys));
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

test "the export tables hold node's names in node's order" {
    //
    // The dns names end with promises, the promises names leave the
    // constants and promises out, and the error code names pair with
    // their values.
    //
    try testing.expectEqual(@as(usize, 50), node_dns.export_names.len);
    try testing.expectEqualStrings("lookup", node_dns.export_names[0]);
    try testing.expectEqualStrings("promises", node_dns.export_names[49]);
    try testing.expectEqual(@as(usize, 46), node_dns.promises_export_names.len);
    try testing.expectEqualStrings("reverse", node_dns.promises_export_names[45]);
    try testing.expectEqual(
        node_dns.error_code_names.len,
        node_dns.error_code_values.len,
    );
    try testing.expectEqualStrings("ENODATA", node_dns.error_code_values[0]);
    try testing.expectEqualStrings("ECANCELLED", node_dns.error_code_values[23]);
    try testing.expectEqual(@as(u32, 32), node_dns.ai_addrconfig);
    try testing.expectEqual(@as(u32, 16), node_dns.ai_all);
    try testing.expectEqual(@as(u32, 8), node_dns.ai_v4mapped);
    try testing.expectEqual(@as(u32, 8), node_dns.hint_flags(.linux).v4mapped);
    try testing.expectEqual(@as(u32, 0x400), node_dns.hint_flags(.macos).addrconfig);
    try testing.expectEqual(@as(u32, 0x100), node_dns.hint_flags(.windows).all);
    try testing.expectEqual(@as(u32, 0x800), node_dns.hint_flags(.windows).v4mapped);
}

test "the query kinds follow createResolverClass order" {
    //
    // Each kind pairs a method name with its binding name and record
    // type, in the order node assigns them on Resolver.prototype.
    //
    const methods = [_][]const u8{
        "resolveAny", "resolve4", "resolve6", "resolveCaa", "resolveCname",
        "resolveMx", "resolveNs", "resolveTlsa", "resolveTxt", "resolveSrv",
        "resolvePtr", "resolveNaptr", "resolveSoa", "reverse",
    };
    try testing.expectEqual(methods.len, node_dns.query_kinds.len);
    for (methods, node_dns.query_kinds) |method, kind| {
        try testing.expectEqualStrings(method, kind.method);
        try testing.expect(kind.binding.len > 0);
        try testing.expect(kind.record_type > 0);
    }
    try testing.expectEqualStrings("queryA", node_dns.query_kinds[1].binding);
    try testing.expectEqualStrings("getHostByAddr", node_dns.query_kinds[13].binding);
}

test "response codes map to node's error codes" {
    //
    // The five codes c-ares names, and EBADRESP for the rest.
    //
    try testing.expectEqualStrings("EFORMERR", node_dns.code_of_rcode(1));
    try testing.expectEqualStrings("ESERVFAIL", node_dns.code_of_rcode(2));
    try testing.expectEqualStrings("ENOTFOUND", node_dns.code_of_rcode(3));
    try testing.expectEqualStrings("ENOTIMP", node_dns.code_of_rcode(4));
    try testing.expectEqualStrings("EREFUSED", node_dns.code_of_rcode(5));
    try testing.expectEqualStrings("EBADRESP", node_dns.code_of_rcode(6));
    try testing.expectEqualStrings("EBADRESP", node_dns.code_of_rcode(15));
}

test "servers parse, list and validate as node's do" {
    //
    // A plain address, an address with a port and a bracketed IPv6
    // address with a port list as node lists them, port 53 stays bare,
    // and a bad address and a bad port throw node's errors.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const record = try node_dns.make_resolver_record(rt, state, -1, 4, 0);
    const servers = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "127.0.0.1"));
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "10.0.0.1:5353"));
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "[::1]:5353"));
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "::1"));
    try node_dns.set_servers(rt, state, record, servers);
    const listed = try node_dns.servers_list(rt, record);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, listed));
    try expect_text(rt, try node_shared.array_at(rt, listed, 0), "127.0.0.1");
    try expect_text(rt, try node_shared.array_at(rt, listed, 1), "10.0.0.1:5353");
    try expect_text(rt, try node_shared.array_at(rt, listed, 2), "[::1]:5353");
    try expect_text(rt, try node_shared.array_at(rt, listed, 3), "::1");
    const bad = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, bad, node_shared.text_value(rt, "not-an-address"));
    try testing.expectError(
        error.Thrown,
        node_dns.set_servers(rt, state, record, bad),
    );
    const kept = try node_dns.servers_list(rt, record);
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, kept));
    const bad_port = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, bad_port, node_shared.text_value(rt, "127.0.0.1:70000"));
    try testing.expectError(
        error.Thrown,
        node_dns.set_servers(rt, state, record, bad_port),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.set_servers(rt, state, record, node_shared.text_value(rt, "127.0.0.1")),
    );
}

test "the module objects hold node's keys, names and lengths" {
    //
    // Both module objects in node's key order, the bound functions with
    // node's bound names, and the constants and error codes in place.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, false);
    try expect_keys(rt, made, node_dns.export_names[0..49]);
    const lookup = try property(rt, made, "lookup");
    try expect_text(rt, try property(rt, lookup, "name"), "lookup");
    try testing.expectEqual(
        @as(f64, 3),
        value_module.to_number_unchecked(try property(rt, lookup, "length")),
    );
    const resolve4 = try property(rt, made, "resolve4");
    try expect_text(rt, try property(rt, resolve4, "name"), "bound queryA");
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try property(rt, resolve4, "length")),
    );
    const set_servers = try property(rt, made, "setServers");
    try expect_text(rt, try property(rt, set_servers, "name"), "defaultResolverSetServers");
    try testing.expectEqual(
        @as(f64, @floatFromInt(node_dns.hint_flags(rt.platform.os).addrconfig)),
        value_module.to_number_unchecked(try property(rt, made, "ADDRCONFIG")),
    );
    try expect_text(rt, try property(rt, made, "NOTFOUND"), "ENOTFOUND");
    const promises = try node_dns.build_module(rt, state, true);
    try expect_keys(rt, promises, &node_dns.promises_export_names);
    const promises_lookup = try property(rt, promises, "lookup");
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try property(rt, promises_lookup, "length")),
    );
    try testing.expectEqual(
        undefined_value,
        try property(rt, promises, "ADDRCONFIG"),
    );
}

test "the Resolver class has node's form" {
    //
    // Resolver extends ResolverBase, its prototype methods are node's in
    // node's order and enumerable, and the base methods are not.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const resolver = try node_dns.make_resolver_class(rt, state, false);
    try expect_text(rt, try property(rt, resolver, "name"), "Resolver");
    const base = try object.get_prototype_of(rt, resolver);
    try expect_text(rt, try property(rt, base, "name"), "ResolverBase");
    const prototype = try property(rt, resolver, "prototype");
    const base_prototype = try object.get_prototype_of(rt, prototype);
    try testing.expectEqual(try property(rt, base, "prototype"), base_prototype);
    const method_names = [_][]const u8{
        "resolveAny", "resolve4", "resolve6", "resolveCaa", "resolveCname",
        "resolveMx", "resolveNs", "resolveTlsa", "resolveTxt", "resolveSrv",
        "resolvePtr", "resolveNaptr", "resolveSoa", "reverse", "resolve",
    };
    try expect_keys(rt, prototype, &method_names);
    const cancel = try property(rt, base_prototype, "cancel");
    try testing.expect(object.is_callable(cancel));
    var descriptor: object.PropertyDescriptor = .{};
    const key = define.key_of(rt, "cancel");
    try testing.expect(try object.get_own_property(rt, base_prototype, key, &descriptor));
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
}

test "resolver options validate in node's order" {
    //
    // The defaults, a set of given values, and the errors for a bad
    // tries and a fractional timeout.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const defaults = try node_dns.validate_resolver_options(rt, state, undefined_value);
    try testing.expectEqual(@as(f64, -1), node_dns.field_number(rt, defaults, "timeout"));
    try testing.expectEqual(@as(f64, 4), node_dns.field_number(rt, defaults, "tries"));
    try testing.expectEqual(@as(f64, 0), node_dns.field_number(rt, defaults, "maxTimeout"));
    const options = object.create_plain_object(rt);
    node_dns.set_field_number(rt, options, "timeout", 100);
    node_dns.set_field_number(rt, options, "tries", 2);
    node_dns.set_field_number(rt, options, "maxTimeout", 500);
    const given = try node_dns.validate_resolver_options(rt, state, options);
    try testing.expectEqual(@as(f64, 100), node_dns.field_number(rt, given, "timeout"));
    try testing.expectEqual(@as(f64, 2), node_dns.field_number(rt, given, "tries"));
    const bad = object.create_plain_object(rt);
    node_dns.set_field_number(rt, bad, "tries", 0);
    try testing.expectError(
        error.Thrown,
        node_dns.validate_resolver_options(rt, state, bad),
    );
    const fractional = object.create_plain_object(rt);
    node_dns.set_field_number(rt, fractional, "timeout", 1.5);
    try testing.expectError(
        error.Thrown,
        node_dns.validate_resolver_options(rt, state, fractional),
    );
}

test "the validation helpers throw node's errors" {
    //
    // String, function, boolean, number, one-of, hints, port and int32
    // validation each accept a good value and throw on a bad one.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const text = node_shared.text_value(rt, "localhost");
    try node_dns.validate_string(rt, state, text, "name");
    try testing.expectError(
        error.Thrown,
        node_dns.validate_string(rt, state, value_module.from_number(5), "name"),
    );
    try node_dns.validate_string_without_null_bytes(rt, state, text, "name");
    const with_null = node_shared.text_value(rt, "a\x00b");
    try testing.expectError(
        error.Thrown,
        node_dns.validate_string_without_null_bytes(rt, state, with_null, "name"),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_function(rt, state, text, "callback"),
    );
    try node_dns.validate_boolean(rt, state, value_module.true_value, "all");
    try testing.expectError(
        error.Thrown,
        node_dns.validate_boolean(rt, state, text, "all"),
    );
    try node_dns.validate_number(rt, state, value_module.from_number(3), "hints");
    try testing.expectError(
        error.Thrown,
        node_dns.validate_number(rt, state, text, "hints"),
    );
    try node_dns.validate_one_of_numbers(
        rt,
        state,
        value_module.from_number(4),
        "family",
        &.{ 0, 4, 6 },
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_one_of_numbers(
            rt,
            state,
            value_module.from_number(5),
            "family",
            &.{ 0, 4, 6 },
        ),
    );
    try node_dns.validate_one_of_strings(
        rt,
        state,
        node_shared.text_value(rt, "verbatim"),
        "order",
        &.{ "verbatim", "ipv4first" },
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_one_of_strings(
            rt,
            state,
            node_shared.text_value(rt, "sideways"),
            "order",
            &.{ "verbatim", "ipv4first" },
        ),
    );
    const flags = node_dns.hint_flags(rt.platform.os);
    try node_dns.validate_hints(rt, state, flags.all | flags.v4mapped);
    try testing.expectError(error.Thrown, node_dns.validate_hints(rt, state, 999));
    try testing.expectEqual(
        @as(f64, 80),
        try node_dns.validate_port(rt, state, value_module.from_number(80)),
    );
    try testing.expectEqual(
        @as(f64, 443),
        try node_dns.validate_port(rt, state, node_shared.text_value(rt, "443")),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_port(rt, state, value_module.from_number(70000)),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_port(rt, state, node_shared.text_value(rt, "x")),
    );
    try testing.expectEqual(
        @as(f64, 4),
        try node_dns.validate_int32(
            rt,
            state,
            value_module.from_number(4),
            "options.tries",
            1,
            2147483647,
        ),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.validate_int32(
            rt,
            state,
            value_module.from_number(0),
            "options.tries",
            1,
            2147483647,
        ),
    );
}

test "a dns exception carries node's properties in node's order" {
    //
    // Message, code, syscall, hostname and errno undefined, with the
    // own keys errno, code, syscall, hostname.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const made = try node_dns.make_dns_exception(rt, "ENOTFOUND", "queryA", "x.invalid");
    try expect_text(rt, try property(rt, made, "message"), "queryA ENOTFOUND x.invalid");
    try expect_text(rt, try property(rt, made, "code"), "ENOTFOUND");
    try expect_text(rt, try property(rt, made, "syscall"), "queryA");
    try expect_text(rt, try property(rt, made, "hostname"), "x.invalid");
    try testing.expectEqual(undefined_value, try property(rt, made, "errno"));
    try expect_keys(rt, made, &.{ "errno", "code", "syscall", "hostname" });
}

test "lookup options parse as node's do" {
    //
    // A number family, an object with every option, the IPv4 string
    // family, verbatim giving the order, and the errors for a bad
    // family, hints and options type.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    var order_buffer: [16]u8 = undefined;
    const by_number = try node_dns.parse_lookup_options(
        rt,
        state,
        value_module.from_number(6),
        &order_buffer,
    );
    try testing.expectEqual(@as(u32, 6), by_number.family);
    try testing.expect(!by_number.all);
    const options = object.create_plain_object(rt);
    node_dns.set_field_number(rt, options, "family", 4);
    node_dns.set_field_number(rt, options, "hints", @floatFromInt(node_dns.hint_flags(rt.platform.os).all));
    node_dns.set_field(rt, options, "all", value_module.true_value);
    node_dns.set_field(rt, options, "order", node_shared.text_value(rt, "ipv6first"));
    const parsed = try node_dns.parse_lookup_options(rt, state, options, &order_buffer);
    try testing.expectEqual(@as(u32, 4), parsed.family);
    try testing.expectEqual(node_dns.hint_flags(rt.platform.os).all, parsed.hints);
    try testing.expect(parsed.all);
    try testing.expectEqualStrings("ipv6first", parsed.order);
    const string_family = object.create_plain_object(rt);
    node_dns.set_field(rt, string_family, "family", node_shared.text_value(rt, "IPv6"));
    const by_string = try node_dns.parse_lookup_options(
        rt,
        state,
        string_family,
        &order_buffer,
    );
    try testing.expectEqual(@as(u32, 6), by_string.family);
    const verbatim = object.create_plain_object(rt);
    node_dns.set_field(rt, verbatim, "verbatim", value_module.false_value);
    const by_verbatim = try node_dns.parse_lookup_options(rt, state, verbatim, &order_buffer);
    try testing.expectEqualStrings("ipv4first", by_verbatim.order);
    try testing.expectError(
        error.Thrown,
        node_dns.parse_lookup_options(
            rt,
            state,
            value_module.from_number(5),
            &order_buffer,
        ),
    );
    try testing.expectError(
        error.Thrown,
        node_dns.parse_lookup_options(
            rt,
            state,
            node_shared.text_value(rt, "x"),
            &order_buffer,
        ),
    );
}

test "lookup results sort by family when the order asks" {
    //
    // Verbatim leaves the order, ipv4first and ipv6first move their
    // family first keeping the order within each family.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const results = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, results, node_dns.make_address_record(rt, "::1", 6));
    _ = try node_shared.array_push(rt, results, node_dns.make_address_record(rt, "127.0.0.1", 4));
    _ = try node_shared.array_push(rt, results, node_dns.make_address_record(rt, "::2", 6));
    try node_dns.sort_addresses(rt, results, "verbatim");
    const first = try node_shared.array_at(rt, results, 0);
    try expect_text(rt, try property(rt, first, "address"), "::1");
    try node_dns.sort_addresses(rt, results, "ipv4first");
    const moved = try node_shared.array_at(rt, results, 0);
    try expect_text(rt, try property(rt, moved, "address"), "127.0.0.1");
    try node_dns.sort_addresses(rt, results, "ipv6first");
    const back = try node_shared.array_at(rt, results, 0);
    try expect_text(rt, try property(rt, back, "address"), "::1");
    const third = try node_shared.array_at(rt, results, 2);
    try expect_text(rt, try property(rt, third, "address"), "127.0.0.1");
}


//
// A callback that records its three arguments and a call count on the
// record in its state, so a test can read what a dns callback received.
//
fn record_callback_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const record = node_shared.state_of(call);
    node_dns.set_field(rt, record, "first", define.argument(call, 0));
    node_dns.set_field(rt, record, "second", define.argument(call, 1));
    node_dns.set_field(rt, record, "third", define.argument(call, 2));
    const count = node_dns.field_number(rt, record, "count");
    node_dns.set_field_number(rt, record, "count", count + 1);
    return undefined_value;
}

//
// Makes a recording callback and the record it writes to.
//
fn make_recorder(rt: *Runtime) struct { callback: Value, record: Value } {
    const record = object.create_plain_object(rt);
    node_dns.set_field_number(rt, record, "count", 0);
    const callback = node_shared.make_plain_function(
        rt,
        record_callback_body,
        "record",
        3,
        record,
    );
    return .{
        .callback = callback,
        .record = record,
    };
}

//
// Runs the immediate queue and the microtasks, as one turn of the loop
// does after a dns call queues its work.
//
fn drain_queue(rt: *Runtime) !void {
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.run_immediates(rt),
    );
    try testing.expectEqual(
        event_loop.Outcome.completed,
        event_loop.drain_microtasks(rt),
    );
}

test "lookup and lookupService call back with numeric and localhost answers" {
    //
    // The callback forms over the module object: a numeric address, the
    // all form, localhost by family and a service name, each settling
    // on the immediate queue with a null error.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, false);
    const lookup = try property(rt, made, "lookup");
    const one = make_recorder(rt);
    _ = try node_dns.call_value(rt, lookup, made, &.{
        node_shared.text_value(rt, "127.0.0.1"),
        one.callback,
    });
    try testing.expectEqual(@as(f64, 0), node_dns.field_number(rt, one.record, "count"));
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 1), node_dns.field_number(rt, one.record, "count"));
    try testing.expectEqual(
        value_module.null_value,
        node_dns.field(rt, one.record, "first"),
    );
    try expect_text(rt, node_dns.field(rt, one.record, "second"), "127.0.0.1");
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(
        node_dns.field(rt, one.record, "third"),
    ));
    const all = make_recorder(rt);
    const options = object.create_plain_object(rt);
    node_dns.set_field(rt, options, "all", value_module.true_value);
    _ = try node_dns.call_value(rt, lookup, made, &.{
        node_shared.text_value(rt, "::1"),
        options,
        all.callback,
    });
    try drain_queue(rt);
    const addresses = node_dns.field(rt, all.record, "second");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, addresses));
    const entry = try node_shared.array_at(rt, addresses, 0);
    try expect_text(rt, try property(rt, entry, "address"), "::1");
    try testing.expectEqual(@as(f64, 6), value_module.to_number_unchecked(
        try property(rt, entry, "family"),
    ));
    const service = make_recorder(rt);
    const lookup_service = try property(rt, made, "lookupService");
    _ = try node_dns.call_value(rt, lookup_service, made, &.{
        node_shared.text_value(rt, "127.0.0.1"),
        value_module.from_number(80),
        service.callback,
    });
    try drain_queue(rt);
    try testing.expectEqual(
        value_module.null_value,
        node_dns.field(rt, service.record, "first"),
    );
    try expect_text(rt, node_dns.field(rt, service.record, "third"), "http");
}

test "the promises forms settle with node's objects" {
    //
    // lookup and lookupService from the promises module, read through
    // then callbacks the microtask queue runs.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, true);
    const lookup = try property(rt, made, "lookup");
    const promise = try node_dns.call_value(rt, lookup, made, &.{
        node_shared.text_value(rt, "127.0.0.1"),
    });
    const seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, promise, "then", &.{seen.callback});
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 1), node_dns.field_number(rt, seen.record, "count"));
    const result = node_dns.field(rt, seen.record, "first");
    try expect_text(rt, try property(rt, result, "address"), "127.0.0.1");
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(
        try property(rt, result, "family"),
    ));
    const lookup_service = try property(rt, made, "lookupService");
    const service_promise = try node_dns.call_value(rt, lookup_service, made, &.{
        node_shared.text_value(rt, "127.0.0.1"),
        value_module.from_number(443),
    });
    const service_seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, service_promise, "then", &.{service_seen.callback});
    try drain_queue(rt);
    const service_result = node_dns.field(rt, service_seen.record, "first");
    try expect_text(rt, try property(rt, service_result, "service"), "https");
}

test "a Resolver instance answers its methods and cancel settles a query" {
    //
    // Construction through the class, setServers and getServers on the
    // instance, setLocalAddress, and a queued query cancelled before
    // the queue runs settling with node's cancelled error.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, false);
    const resolver_class = try property(rt, made, "Resolver");
    const instance = try function_module.construct(rt, resolver_class, &.{}, resolver_class);
    const servers = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "127.0.0.1"));
    _ = try node_shared.call_method(rt, instance, "setServers", &.{servers});
    const listed = try node_shared.call_method(rt, instance, "getServers", &.{});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listed));
    try expect_text(rt, try node_shared.array_at(rt, listed, 0), "127.0.0.1");
    _ = try node_shared.call_method(rt, instance, "setLocalAddress", &.{
        node_shared.text_value(rt, "127.0.0.1"),
        node_shared.text_value(rt, "::1"),
    });
    const seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, instance, "resolve4", &.{
        node_shared.text_value(rt, "localhost"),
        seen.callback,
    });
    _ = try node_shared.call_method(rt, instance, "cancel", &.{});
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 1), node_dns.field_number(rt, seen.record, "count"));
    const failure = node_dns.field(rt, seen.record, "first");
    try expect_text(rt, try property(rt, failure, "code"), "ECANCELLED");
    try expect_text(rt, try property(rt, failure, "syscall"), "queryA");
    try expect_text(rt, try property(rt, failure, "hostname"), "localhost");
}

test "the exports throw node's validation errors" {
    //
    // Each export's first checks through the module objects, and the
    // result order and default servers functions in place.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, false);
    const recorder = make_recorder(rt);
    const bad_calls = [_]struct { name: []const u8, arguments: []const Value }{
        .{
            .name = "lookup",
            .arguments = &.{node_shared.text_value(rt, "localhost")},
        },
        .{
            .name = "lookupService",
            .arguments = &.{
                node_shared.text_value(rt, "bad"),
                value_module.from_number(80),
                recorder.callback,
            },
        },
        .{
            .name = "resolve",
            .arguments = &.{
                node_shared.text_value(rt, "localhost"),
                node_shared.text_value(rt, "BOGUS"),
                recorder.callback,
            },
        },
        .{
            .name = "resolve4",
            .arguments = &.{ value_module.from_number(5), recorder.callback },
        },
        .{
            .name = "reverse",
            .arguments = &.{ node_shared.text_value(rt, "bad"), recorder.callback },
        },
        .{
            .name = "setServers",
            .arguments = &.{node_shared.text_value(rt, "127.0.0.1")},
        },
        .{
            .name = "setDefaultResultOrder",
            .arguments = &.{node_shared.text_value(rt, "sideways")},
        },
    };
    for (bad_calls) |bad| {
        const target = try property(rt, made, bad.name);
        try testing.expectError(
            error.Thrown,
            node_dns.call_value(rt, target, made, bad.arguments),
        );
    }
    const get_order = try property(rt, made, "getDefaultResultOrder");
    const order = try node_dns.call_value(rt, get_order, made, &.{});
    try expect_text(rt, order, "verbatim");
    const set_order = try property(rt, made, "setDefaultResultOrder");
    _ = try node_dns.call_value(rt, set_order, made, &.{
        node_shared.text_value(rt, "ipv4first"),
    });
    const changed = try node_dns.call_value(rt, get_order, made, &.{});
    try expect_text(rt, changed, "ipv4first");
    _ = try node_dns.call_value(rt, set_order, made, &.{
        node_shared.text_value(rt, "verbatim"),
    });
    const set_servers = try property(rt, made, "setServers");
    const servers = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, "127.0.0.1"));
    _ = try node_dns.call_value(rt, set_servers, made, &.{servers});
    const get_servers = try property(rt, made, "getServers");
    const listed = try node_dns.call_value(rt, get_servers, made, &.{});
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, listed));
    try expect_text(rt, try node_shared.array_at(rt, listed, 0), "127.0.0.1");
}

//
// Checks the module helpers directly: text conversion both ways, number
// text, record fields, coded errors, address records, server parsing for
// each written form, query kind lookup and service names for a port with
// no service entry.
//
test "module helpers cover text records servers and kinds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made_text = node_dns.text_from_bytes(rt, "localhost");
    try expect_text(rt, made_text, "localhost");
    var round_trip = node_dns.text_bytes(rt, made_text);
    defer round_trip.deinit(runtime_state.system_allocator(rt));
    try testing.expectEqualStrings("localhost", round_trip.items);
    var empty_bytes = node_dns.text_bytes(rt, node_shared.text_value(rt, ""));
    defer empty_bytes.deinit(runtime_state.system_allocator(rt));
    try testing.expectEqual(@as(usize, 0), empty_bytes.items.len);
    try testing.expect(node_dns.is_function(made_text) == false);
    const recorder = make_recorder(rt);
    try testing.expect(node_dns.is_function(recorder.callback));
    try testing.expect(!node_dns.is_function(value_module.from_number(1)));
    try testing.expect(!node_dns.is_function(undefined_value));
    const record = node_dns.make_record(rt);
    node_dns.set_field(rt, record, "name", node_shared.text_value(rt, "held"));
    node_dns.set_field_number(rt, record, "count", 3);
    try expect_text(rt, node_dns.field(rt, record, "name"), "held");
    try testing.expectEqual(@as(f64, 3), node_dns.field_number(rt, record, "count"));
    try testing.expectEqual(undefined_value, node_dns.field(rt, record, "missing"));
    const numbers = [_]struct { value: f64, text: []const u8 }{
        .{ .value = 0, .text = "0" },
        .{ .value = 53, .text = "53" },
        .{ .value = -1, .text = "-1" },
        .{ .value = 65535, .text = "65535" },
    };
    for (numbers) |case| {
        var list: std.ArrayList(u8) = .empty;
        defer list.deinit(runtime_state.system_allocator(rt));
        node_dns.append_number_text(rt, &list, case.value);
        try testing.expectEqualStrings(case.text, list.items);
    }
    const coded = try node_dns.make_coded_error(
        rt,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "bad value",
    );
    try expect_text(rt, try property(rt, coded, "code"), "ERR_INVALID_ARG_VALUE");
    try expect_text(rt, try property(rt, coded, "message"), "bad value");
    try expect_text(rt, try property(rt, coded, "name"), "TypeError");
    const address4 = node_dns.make_address_record(rt, "127.0.0.1", 4);
    try expect_text(rt, try property(rt, address4, "address"), "127.0.0.1");
    try testing.expectEqual(
        @as(f64, 4),
        value_module.to_number_unchecked(try property(rt, address4, "family")),
    );
    const address6 = node_dns.make_address_record(rt, "::1", 6);
    try expect_text(rt, try property(rt, address6, "address"), "::1");
    try testing.expectEqual(
        @as(f64, 6),
        value_module.to_number_unchecked(try property(rt, address6, "family")),
    );
    const server_cases = [_]struct {
        given: []const u8,
        address: []const u8,
        port: f64,
    }{
        .{ .given = "127.0.0.1", .address = "127.0.0.1", .port = 53 },
        .{ .given = "127.0.0.1:53", .address = "127.0.0.1", .port = 53 },
        .{ .given = "10.0.0.1:5353", .address = "10.0.0.1", .port = 5353 },
        .{ .given = "::1", .address = "::1", .port = 53 },
        .{ .given = "[::1]", .address = "::1", .port = 53 },
        .{ .given = "[::1]:5353", .address = "::1", .port = 5353 },
        .{ .given = "[2001:db8::1]:8053", .address = "2001:db8::1", .port = 8053 },
    };
    for (server_cases, 0..) |case, index| {
        const parsed = try node_dns.parse_server(
            rt,
            state,
            node_shared.text_value(rt, case.given),
            index,
        );
        try expect_text(rt, node_dns.field(rt, parsed, "address"), case.address);
        try testing.expectEqual(case.port, node_dns.field_number(rt, parsed, "port"));
    }
    const bad_servers = [_][]const u8{
        "not-an-address", "127.0.0.1:70000", "[::1]:70000", "999.0.0.1",
        "",               "[not-an-address]", "localhost:53",
    };
    for (bad_servers, 0..) |given, index| {
        try testing.expectError(
            error.Thrown,
            node_dns.parse_server(rt, state, node_shared.text_value(rt, given), index),
        );
        rt.pending_exception = undefined_value;
    }
    try testing.expectError(
        error.Thrown,
        node_dns.parse_server(rt, state, value_module.from_number(5), 0),
    );
    rt.pending_exception = undefined_value;
    for (node_dns.query_kinds) |kind| {
        const found = node_dns.kind_of_binding(kind.binding);
        try testing.expectEqualStrings(kind.method, found.method);
        try testing.expectEqual(kind.record_type, found.record_type);
    }
    var service = node_dns.service_name(rt, 59999);
    defer service.deinit(runtime_state.system_allocator(rt));
    try testing.expectEqualStrings("59999", service.items);
    const no_names = try node_dns.hosts_names(rt, "192.0.2.123");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, no_names));
    const exception = try node_dns.make_dns_exception(rt, "ESERVFAIL", "queryTxt", "x.test");
    try expect_text(rt, try property(rt, exception, "message"), "queryTxt ESERVFAIL x.test");
    try expect_text(rt, try property(rt, exception, "code"), "ESERVFAIL");
    try expect_text(rt, try property(rt, exception, "syscall"), "queryTxt");
    try expect_text(rt, try property(rt, exception, "hostname"), "x.test");
}

//
// Checks validation edges beyond the first checks: port bounds and kinds,
// int32 bounds and fractions, hints combinations, resolver option bounds
// and lookup option combinations, each accepting its edge values and
// throwing past them.
//
test "validation helpers cover bounds kinds and combinations" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const good_ports = [_]f64{ 0, 1, 53, 65535 };
    for (good_ports) |port| {
        try testing.expectEqual(
            port,
            try node_dns.validate_port(rt, state, value_module.from_number(port)),
        );
    }
    try testing.expectEqual(
        @as(f64, 0),
        try node_dns.validate_port(rt, state, node_shared.text_value(rt, "0")),
    );
    try testing.expectEqual(
        @as(f64, 65535),
        try node_dns.validate_port(rt, state, node_shared.text_value(rt, "65535")),
    );
    const bad_ports = [_]Value{
        value_module.from_number(-1),
        value_module.from_number(65536),
        value_module.from_number(1.5),
        node_shared.text_value(rt, ""),
        node_shared.text_value(rt, "x"),
        node_shared.text_value(rt, "70000"),
        undefined_value,
        value_module.null_value,
        value_module.true_value,
    };
    for (bad_ports) |port| {
        try testing.expectError(error.Thrown, node_dns.validate_port(rt, state, port));
        rt.pending_exception = undefined_value;
    }
    try testing.expectEqual(
        @as(f64, -1),
        try node_dns.validate_int32(
            rt,
            state,
            value_module.from_number(-1),
            "options.timeout",
            -1,
            2147483647,
        ),
    );
    try testing.expectEqual(
        @as(f64, 2147483647),
        try node_dns.validate_int32(
            rt,
            state,
            value_module.from_number(2147483647),
            "options.timeout",
            -1,
            2147483647,
        ),
    );
    const bad_ints = [_]Value{
        value_module.from_number(-2),
        value_module.from_number(2147483648),
        value_module.from_number(1.5),
        node_shared.text_value(rt, "1"),
        undefined_value,
    };
    for (bad_ints) |given| {
        try testing.expectError(
            error.Thrown,
            node_dns.validate_int32(rt, state, given, "options.timeout", -1, 2147483647),
        );
        rt.pending_exception = undefined_value;
    }
    const flags = node_dns.hint_flags(rt.platform.os);
    const good_hints = [_]u32{
        0,
        flags.addrconfig,
        flags.all,
        flags.v4mapped,
        flags.addrconfig | flags.all | flags.v4mapped,
    };
    for (good_hints) |hints| {
        try node_dns.validate_hints(rt, state, hints);
    }
    const bad_hints = [_]u32{ 1, 2, 4, 64, 999 };
    for (bad_hints) |hints| {
        try testing.expectError(error.Thrown, node_dns.validate_hints(rt, state, hints));
        rt.pending_exception = undefined_value;
    }
    const resolver_cases = [_]struct {
        name: []const u8,
        value: f64,
        valid: bool,
    }{
        .{ .name = "timeout", .value = -1, .valid = true },
        .{ .name = "timeout", .value = 0, .valid = true },
        .{ .name = "timeout", .value = -2, .valid = false },
        .{ .name = "timeout", .value = 1.5, .valid = false },
        .{ .name = "tries", .value = 1, .valid = true },
        .{ .name = "tries", .value = 0, .valid = false },
        .{ .name = "tries", .value = -1, .valid = false },
        .{ .name = "maxTimeout", .value = 0, .valid = true },
        .{ .name = "maxTimeout", .value = 4294967295, .valid = true },
        .{ .name = "maxTimeout", .value = -1, .valid = false },
        .{ .name = "maxTimeout", .value = 0.5, .valid = false },
    };
    for (resolver_cases) |case| {
        const options = object.create_plain_object(rt);
        node_dns.set_field_number(rt, options, case.name, case.value);
        if (case.valid) {
            const given = try node_dns.validate_resolver_options(rt, state, options);
            try testing.expectEqual(case.value, node_dns.field_number(rt, given, case.name));
        } else {
            try testing.expectError(
                error.Thrown,
                node_dns.validate_resolver_options(rt, state, options),
            );
            rt.pending_exception = undefined_value;
        }
    }
    const non_object = try node_dns.validate_resolver_options(
        rt,
        state,
        value_module.from_number(5),
    );
    try testing.expectEqual(@as(f64, -1), node_dns.field_number(rt, non_object, "timeout"));
    try testing.expectEqual(@as(f64, 4), node_dns.field_number(rt, non_object, "tries"));
    var order_buffer: [16]u8 = undefined;
    const defaults = try node_dns.parse_lookup_options(
        rt,
        state,
        undefined_value,
        &order_buffer,
    );
    try testing.expectEqual(@as(u32, 0), defaults.family);
    try testing.expectEqual(@as(u32, 0), defaults.hints);
    try testing.expect(!defaults.all);
    try testing.expectEqualStrings("verbatim", defaults.order);
    const null_defaults = try node_dns.parse_lookup_options(
        rt,
        state,
        value_module.null_value,
        &order_buffer,
    );
    try testing.expectEqual(@as(u32, 0), null_defaults.family);
    const verbatim_true = object.create_plain_object(rt);
    node_dns.set_field(rt, verbatim_true, "verbatim", value_module.true_value);
    const by_verbatim = try node_dns.parse_lookup_options(
        rt,
        state,
        verbatim_true,
        &order_buffer,
    );
    try testing.expectEqualStrings("verbatim", by_verbatim.order);
    const ipv4_family = object.create_plain_object(rt);
    node_dns.set_field(rt, ipv4_family, "family", node_shared.text_value(rt, "IPv4"));
    const by_ipv4 = try node_dns.parse_lookup_options(rt, state, ipv4_family, &order_buffer);
    try testing.expectEqual(@as(u32, 4), by_ipv4.family);
    const bad_option_fields = [_]struct { name: []const u8, value: Value }{
        .{ .name = "family", .value = value_module.from_number(5) },
        .{ .name = "family", .value = node_shared.text_value(rt, "IPv5") },
        .{ .name = "hints", .value = value_module.from_number(999) },
        .{ .name = "hints", .value = node_shared.text_value(rt, "all") },
        .{ .name = "all", .value = value_module.from_number(1) },
        .{ .name = "verbatim", .value = value_module.from_number(1) },
        .{ .name = "order", .value = node_shared.text_value(rt, "sideways") },
        .{ .name = "order", .value = value_module.from_number(1) },
    };
    for (bad_option_fields) |case| {
        const options = object.create_plain_object(rt);
        node_dns.set_field(rt, options, case.name, case.value);
        try testing.expectError(
            error.Thrown,
            node_dns.parse_lookup_options(rt, state, options, &order_buffer),
        );
        rt.pending_exception = undefined_value;
    }
}

//
// Checks the promises forms and resolver methods at their validation
// edges: bad rrtype, bad address and port, missing arguments, a rejected
// empty hostname lookup, local address errors and result order errors,
// with the order restored after.
//
test "promises and resolver methods cover validation edges" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const promises = try node_dns.build_module(rt, state, true);
    const recorder = make_recorder(rt);
    const bad_calls = [_]struct { name: []const u8, arguments: []const Value }{
        .{
            .name = "resolve",
            .arguments = &.{
                node_shared.text_value(rt, "localhost"),
                node_shared.text_value(rt, "BOGUS"),
            },
        },
        .{
            .name = "resolve",
            .arguments = &.{ node_shared.text_value(rt, "localhost"), value_module.from_number(5) },
        },
        .{ .name = "resolve4", .arguments = &.{value_module.from_number(5)} },
        .{ .name = "resolve4", .arguments = &.{node_shared.text_value(rt, "a\x00b")} },
        .{
            .name = "lookupService",
            .arguments = &.{ node_shared.text_value(rt, "bad"), value_module.from_number(80) },
        },
        .{
            .name = "lookupService",
            .arguments = &.{
                node_shared.text_value(rt, "127.0.0.1"),
                value_module.from_number(70000),
            },
        },
        .{ .name = "lookupService", .arguments = &.{node_shared.text_value(rt, "127.0.0.1")} },
        .{ .name = "lookup", .arguments = &.{value_module.from_number(5)} },
        .{
            .name = "lookup",
            .arguments = &.{ node_shared.text_value(rt, "a\x00b") },
        },
        .{ .name = "setServers", .arguments = &.{node_shared.text_value(rt, "127.0.0.1")} },
        .{
            .name = "setDefaultResultOrder",
            .arguments = &.{node_shared.text_value(rt, "sideways")},
        },
        .{ .name = "setDefaultResultOrder", .arguments = &.{value_module.from_number(1)} },
    };
    for (bad_calls) |bad| {
        const target = try property(rt, promises, bad.name);
        try testing.expectError(
            error.Thrown,
            node_dns.call_value(rt, target, promises, bad.arguments),
        );
        rt.pending_exception = undefined_value;
    }
    const lookup = try property(rt, promises, "lookup");
    const rejected = try node_dns.call_value(rt, lookup, promises, &.{
        node_shared.text_value(rt, ""),
    });
    _ = try node_shared.call_method(rt, rejected, "then", &.{
        recorder.callback,
        recorder.callback,
    });
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 1), node_dns.field_number(rt, recorder.record, "count"));
    const failure = node_dns.field(rt, recorder.record, "first");
    try expect_text(rt, try property(rt, failure, "code"), "ERR_INVALID_ARG_VALUE");
    const all_options = object.create_plain_object(rt);
    node_dns.set_field(rt, all_options, "all", value_module.true_value);
    const all_promise = try node_dns.call_value(rt, lookup, promises, &.{
        node_shared.text_value(rt, "::1"),
        all_options,
    });
    const all_seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, all_promise, "then", &.{all_seen.callback});
    try drain_queue(rt);
    const addresses = node_dns.field(rt, all_seen.record, "first");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, addresses));
    const entry = try node_shared.array_at(rt, addresses, 0);
    try expect_text(rt, try property(rt, entry, "address"), "::1");
    const made = try node_dns.build_module(rt, state, false);
    const resolver_class = try property(rt, made, "Resolver");
    const instance = try function_module.construct(rt, resolver_class, &.{}, resolver_class);
    const bad_local = [_][]const Value{
        &.{node_shared.text_value(rt, "bad")},
        &.{ node_shared.text_value(rt, "127.0.0.1"), node_shared.text_value(rt, "10.0.0.1") },
        &.{ node_shared.text_value(rt, "::1"), node_shared.text_value(rt, "::2") },
        &.{ node_shared.text_value(rt, "127.0.0.1"), node_shared.text_value(rt, "bad") },
        &.{value_module.from_number(5)},
    };
    for (bad_local) |arguments| {
        try testing.expectError(
            error.Thrown,
            node_shared.call_method(rt, instance, "setLocalAddress", arguments),
        );
        rt.pending_exception = undefined_value;
    }
    _ = try node_shared.call_method(rt, instance, "setLocalAddress", &.{
        node_shared.text_value(rt, "::1"),
        node_shared.text_value(rt, "127.0.0.1"),
    });
    const empty_servers = node_shared.make_array(rt);
    _ = try node_shared.call_method(rt, instance, "setServers", &.{empty_servers});
    const listed = try node_shared.call_method(rt, instance, "getServers", &.{});
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, listed));
    const get_order = try property(rt, made, "getDefaultResultOrder");
    const set_order = try property(rt, made, "setDefaultResultOrder");
    _ = try node_dns.call_value(rt, set_order, made, &.{
        node_shared.text_value(rt, "ipv6first"),
    });
    const changed = try node_dns.call_value(rt, get_order, made, &.{});
    try expect_text(rt, changed, "ipv6first");
    _ = try node_dns.call_value(rt, set_order, made, &.{
        node_shared.text_value(rt, "verbatim"),
    });
    const restored = try node_dns.call_value(rt, get_order, made, &.{});
    try expect_text(rt, restored, "verbatim");
}

//
// A nameserver on a loopback UDP socket for the query tests, run on a thread of its own:
// it answers each query with records made up for the name and type asked, until a datagram
// reading "stop" arrives. "nx.test" answers NXDOMAIN, "empty.test" answers with no
// records, "bad.test" answers with a truncated message, "alias.test" answers an A query
// with a CNAME to "target.test", and every other name gets the record of the type asked,
// or one of each type for ANY.
//
const DnsResponder = struct {
    descriptor: i32,
    failed: bool,
    //
    // How many queries the thread has answered. It counts each one before sending the reply,
    // and atomically, so the test reads the whole count once the replies it waited for came:
    // counted after the send, the test could read it before the thread got there.
    //
    answered: std.atomic.Value(u32),
};

//
// Appends `name` to `out` in the wire format: each label after its length, then a zero.
//
fn put_name(out: *std.ArrayList(u8), name: []const u8) void {
    var labels = std.mem.splitScalar(u8, name, '.');
    while (labels.next()) |label| {
        out.append(testing.allocator, @intCast(label.len)) catch unreachable;
        out.appendSlice(testing.allocator, label) catch unreachable;
    }
    out.append(testing.allocator, 0) catch unreachable;
}

fn put_u16(out: *std.ArrayList(u8), value: u16) void {
    out.append(testing.allocator, @intCast(value >> 8)) catch unreachable;
    out.append(testing.allocator, @intCast(value & 0xff)) catch unreachable;
}

fn put_u32(out: *std.ArrayList(u8), value: u32) void {
    put_u16(out, @intCast(value >> 16));
    put_u16(out, @intCast(value & 0xffff));
}

fn put_text(out: *std.ArrayList(u8), text: []const u8) void {
    out.append(testing.allocator, @intCast(text.len)) catch unreachable;
    out.appendSlice(testing.allocator, text) catch unreachable;
}

//
// Appends one answer for the question's name (a pointer to offset 12) of `record_type`
// with its made-up data.
//
fn put_answer(out: *std.ArrayList(u8), record_type: u16) void {
    put_u16(out, 0xc00c);
    put_u16(out, record_type);
    put_u16(out, 1);
    put_u32(out, 300);
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(testing.allocator);
    switch (record_type) {
        1 => data.appendSlice(testing.allocator, &.{ 192, 0, 2, 7 }) catch unreachable,
        28 => data.appendSlice(testing.allocator, &.{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 }) catch unreachable,
        2 => put_name(&data, "ns1.example.com"),
        5 => put_name(&data, "target.test"),
        12 => put_name(&data, "host.example.com"),
        15 => {
            put_u16(&data, 10);
            put_name(&data, "mail.example.com");
        },
        16 => {
            put_text(&data, "v=spf1 -all");
            put_text(&data, "second");
        },
        6 => {
            put_name(&data, "ns1.example.com");
            put_name(&data, "admin.example.com");
            put_u32(&data, 2026122001);
            put_u32(&data, 7200);
            put_u32(&data, 3600);
            put_u32(&data, 1209600);
            put_u32(&data, 300);
        },
        33 => {
            put_u16(&data, 5);
            put_u16(&data, 20);
            put_u16(&data, 5060);
            put_name(&data, "sip.example.com");
        },
        35 => {
            put_u16(&data, 100);
            put_u16(&data, 50);
            put_text(&data, "S");
            put_text(&data, "SIP+D2U");
            put_text(&data, "");
            put_name(&data, "_sip._udp.example.com");
        },
        257 => {
            data.append(testing.allocator, 128) catch unreachable;
            put_text(&data, "issue");
            data.appendSlice(testing.allocator, "ca.example.net") catch unreachable;
        },
        else => unreachable,
    }
    put_u16(out, @intCast(data.items.len));
    out.appendSlice(testing.allocator, data.items) catch unreachable;
}

//
// Builds the response to `query` in `out`.
//
fn build_response(out: *std.ArrayList(u8), query: []const u8) void {
    // The question: its name runs from offset 12 to its zero label, then type and class.
    var end: usize = 12;
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(testing.allocator);
    while (end < query.len and query[end] != 0) {
        const length = query[end];
        if (name.items.len > 0) {
            name.append(testing.allocator, '.') catch unreachable;
        }
        name.appendSlice(testing.allocator, query[end + 1 .. end + 1 + length]) catch unreachable;
        end += 1 + length;
    }
    const question_end = end + 5;
    const record_type = (@as(u16, query[end + 1]) << 8) | query[end + 2];
    out.appendSlice(testing.allocator, query[0..2]) catch unreachable;
    if (std.mem.eql(u8, name.items, "bad.test")) {
        out.appendSlice(testing.allocator, &.{ 0x81, 0x80, 0, 1 }) catch unreachable;
        return;
    }
    var rcode: u8 = 0;
    if (std.mem.eql(u8, name.items, "nx.test")) {
        rcode = 3;
    }
    if (std.mem.eql(u8, name.items, "refused.test")) {
        rcode = 5;
    }
    var types: []const u16 = &.{record_type};
    if (std.mem.eql(u8, name.items, "empty.test") or rcode != 0) {
        types = &.{};
    } else if (std.mem.eql(u8, name.items, "alias.test") and record_type == 1) {
        types = &.{5};
    } else if (record_type == 255) {
        types = &.{ 1, 28, 2, 5, 12, 15, 16, 6, 33, 35, 257 };
    }
    out.appendSlice(testing.allocator, &.{ 0x81, 0x80 | rcode }) catch unreachable;
    put_u16(out, 1);
    put_u16(out, @intCast(types.len));
    put_u16(out, 0);
    put_u16(out, 0);
    out.appendSlice(testing.allocator, query[12..question_end]) catch unreachable;
    for (types) |answer_type| {
        put_answer(out, answer_type);
    }
}

fn dns_responder(responder: *DnsResponder) void {
    const linux = std.os.linux;
    while (true) {
        var query: [512]u8 = undefined;
        var source: linux.sockaddr.in = undefined;
        var source_length: linux.socklen_t = @sizeOf(linux.sockaddr.in);
        const received = linux.recvfrom(responder.descriptor, &query, query.len, 0, @ptrCast(&source), &source_length);
        if (linux.errno(received) != .SUCCESS) {
            responder.failed = true;
            return;
        }
        if (std.mem.eql(u8, query[0..received], "stop")) {
            return;
        }
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(testing.allocator);
        build_response(&response, query[0..received]);
        _ = responder.answered.fetchAdd(1, .release);
        const sent = linux.sendto(responder.descriptor, response.items.ptr, response.items.len, 0, @ptrCast(&source), source_length);
        if (linux.errno(sent) != .SUCCESS) {
            responder.failed = true;
            return;
        }
    }
}

//
// Opens the responder's socket on 127.0.0.1 and returns its descriptor and port, or null
// where the sandbox refuses UDP sends, as some do.
//
fn open_responder() ?struct { descriptor: i32, port: u16 } {
    const linux = std.os.linux;
    const opened = linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0);
    if (linux.errno(opened) != .SUCCESS) {
        return null;
    }
    const descriptor: i32 = @intCast(opened);
    const bind_address: linux.sockaddr.in = .{ .family = linux.AF.INET, .port = 0, .addr = @bitCast([4]u8{ 127, 0, 0, 1 }) };
    if (linux.errno(linux.bind(descriptor, @ptrCast(&bind_address), @sizeOf(linux.sockaddr.in))) != .SUCCESS) {
        _ = linux.close(descriptor);
        return null;
    }
    var bound: linux.sockaddr.in = undefined;
    var bound_length: linux.socklen_t = @sizeOf(linux.sockaddr.in);
    if (linux.errno(linux.getsockname(descriptor, @ptrCast(&bound), &bound_length)) != .SUCCESS) {
        _ = linux.close(descriptor);
        return null;
    }
    // Probe with one datagram, which the sandbox may refuse, and drain it.
    const probe = linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0);
    const sent = linux.sendto(@intCast(probe), "probe", 5, 0, @ptrCast(&bound), @sizeOf(linux.sockaddr.in));
    _ = linux.close(@intCast(probe));
    if (linux.errno(sent) != .SUCCESS) {
        _ = linux.close(descriptor);
        return null;
    }
    var drained: [16]u8 = undefined;
    _ = linux.recvfrom(descriptor, &drained, drained.len, 0, null, null);
    return .{ .descriptor = descriptor, .port = std.mem.bigToNative(u16, bound.port) };
}

fn stop_responder(port: u16) void {
    const linux = std.os.linux;
    const address: linux.sockaddr.in = .{ .family = linux.AF.INET, .port = std.mem.nativeToBig(u16, port), .addr = @bitCast([4]u8{ 127, 0, 0, 1 }) };
    const opened = linux.socket(linux.AF.INET, linux.SOCK.DGRAM, 0);
    _ = linux.sendto(@intCast(opened), "stop", 4, 0, @ptrCast(&address), @sizeOf(linux.sockaddr.in));
    _ = linux.close(@intCast(opened));
}

//
// Calls `method` of `instance` with `name` and a recorder, runs the queue and returns the
// recorder's record.
//
fn resolve_with(rt: *Runtime, instance: Value, method: []const u8, name: []const u8) !Value {
    const seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, instance, method, &.{ node_shared.text_value(rt, name), seen.callback });
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 1), node_dns.field_number(rt, seen.record, "count"));
    return seen.record;
}

//
// Checks that a recorder got no error and returns the result it got.
//
fn result_of(rt: *Runtime, record: Value) !Value {
    try testing.expectEqual(value_module.null_value, node_dns.field(rt, record, "first"));
    return node_dns.field(rt, record, "second");
}

fn expect_number(rt: *Runtime, target: Value, name: []const u8, expected: f64) !void {
    const value = try property(rt, target, name);
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

test "a Resolver's queries read each record type from a nameserver as c-ares hands them to node" {
    //
    // Each resolve method against a loopback nameserver: the A and AAAA addresses, with
    // their ttl when asked, the NS, CNAME and PTR names, MX, TXT, SOA, SRV, NAPTR and CAA
    // objects with node's fields, resolveAny's typed records, and the error codes node
    // gives for NXDOMAIN, REFUSED, an empty answer and a truncated message.
    //
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const opened = open_responder() orelse return error.SkipZigTest;
    var responder: DnsResponder = .{ .descriptor = opened.descriptor, .failed = false, .answered = .init(0) };
    const thread = try std.Thread.spawn(.{}, dns_responder, .{&responder});
    var joined = false;
    defer {
        if (!joined) {
            stop_responder(opened.port);
            thread.join();
        }
        _ = std.os.linux.close(opened.descriptor);
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, false);
    const resolver_class = try property(rt, made, "Resolver");
    const options = object.create_plain_object(rt);
    node_dns.set_field_number(rt, options, "timeout", 2000);
    node_dns.set_field_number(rt, options, "tries", 1);
    const instance = try function_module.construct(rt, resolver_class, &.{options}, resolver_class);
    const servers = node_shared.make_array(rt);
    var server_text: [32]u8 = undefined;
    const server = try std.fmt.bufPrint(&server_text, "127.0.0.1:{d}", .{opened.port});
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, server));
    _ = try node_shared.call_method(rt, instance, "setServers", &.{servers});

    const a = try result_of(rt, try resolve_with(rt, instance, "resolve4", "host.test"));
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, a));
    try expect_text(rt, try node_shared.array_at(rt, a, 0), "192.0.2.7");

    const aaaa = try result_of(rt, try resolve_with(rt, instance, "resolve6", "host.test"));
    try expect_text(rt, try node_shared.array_at(rt, aaaa, 0), "2001:db8::1");

    // The ttl option gives address objects.
    const ttl_seen = make_recorder(rt);
    const ttl_options = object.create_plain_object(rt);
    node_dns.set_field(rt, ttl_options, "ttl", value_module.true_value);
    _ = try node_shared.call_method(rt, instance, "resolve4", &.{ node_shared.text_value(rt, "host.test"), ttl_options, ttl_seen.callback });
    try drain_queue(rt);
    const with_ttl = try node_shared.array_at(rt, try result_of(rt, ttl_seen.record), 0);
    try expect_text(rt, try property(rt, with_ttl, "address"), "192.0.2.7");
    try expect_number(rt, with_ttl, "ttl", 300);
    try expect_keys(rt, with_ttl, &.{ "address", "ttl" });

    const ns = try result_of(rt, try resolve_with(rt, instance, "resolveNs", "host.test"));
    try expect_text(rt, try node_shared.array_at(rt, ns, 0), "ns1.example.com");
    const cname = try result_of(rt, try resolve_with(rt, instance, "resolveCname", "host.test"));
    try expect_text(rt, try node_shared.array_at(rt, cname, 0), "target.test");
    const ptr = try result_of(rt, try resolve_with(rt, instance, "resolvePtr", "host.test"));
    try expect_text(rt, try node_shared.array_at(rt, ptr, 0), "host.example.com");

    const mx = try node_shared.array_at(rt, try result_of(rt, try resolve_with(rt, instance, "resolveMx", "host.test")), 0);
    try expect_keys(rt, mx, &.{ "priority", "exchange" });
    try expect_number(rt, mx, "priority", 10);
    try expect_text(rt, try property(rt, mx, "exchange"), "mail.example.com");

    const txt = try node_shared.array_at(rt, try result_of(rt, try resolve_with(rt, instance, "resolveTxt", "host.test")), 0);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, txt));
    try expect_text(rt, try node_shared.array_at(rt, txt, 0), "v=spf1 -all");
    try expect_text(rt, try node_shared.array_at(rt, txt, 1), "second");

    // resolveSoa gives the one SOA object, not an array.
    const soa = try result_of(rt, try resolve_with(rt, instance, "resolveSoa", "host.test"));
    try expect_keys(rt, soa, &.{ "nsname", "hostmaster", "serial", "refresh", "retry", "expire", "minttl" });
    try expect_text(rt, try property(rt, soa, "hostmaster"), "admin.example.com");
    try expect_number(rt, soa, "serial", 2026122001);
    try expect_number(rt, soa, "expire", 1209600);

    const srv = try node_shared.array_at(rt, try result_of(rt, try resolve_with(rt, instance, "resolveSrv", "host.test")), 0);
    try expect_keys(rt, srv, &.{ "priority", "weight", "port", "name" });
    try expect_number(rt, srv, "port", 5060);
    try expect_text(rt, try property(rt, srv, "name"), "sip.example.com");

    const naptr = try node_shared.array_at(rt, try result_of(rt, try resolve_with(rt, instance, "resolveNaptr", "host.test")), 0);
    try expect_keys(rt, naptr, &.{ "order", "preference", "flags", "service", "regexp", "replacement" });
    try expect_text(rt, try property(rt, naptr, "service"), "SIP+D2U");
    try expect_text(rt, try property(rt, naptr, "regexp"), "");
    try expect_text(rt, try property(rt, naptr, "replacement"), "_sip._udp.example.com");

    const caa = try node_shared.array_at(rt, try result_of(rt, try resolve_with(rt, instance, "resolveCaa", "host.test")), 0);
    try expect_keys(rt, caa, &.{ "critical", "issue" });
    try testing.expectEqual(value_module.true_value, try property(rt, caa, "critical"));
    try expect_text(rt, try property(rt, caa, "issue"), "ca.example.net");

    // resolveAny types each record and keeps their order.
    const any = try result_of(rt, try resolve_with(rt, instance, "resolveAny", "host.test"));
    try testing.expectEqual(@as(u64, 11), try node_shared.array_length(rt, any));
    const expected_types = [_][]const u8{ "A", "AAAA", "NS", "CNAME", "PTR", "MX", "TXT", "SOA", "SRV", "NAPTR", "CAA" };
    for (expected_types, 0..) |type_name, index| {
        const entry = try node_shared.array_at(rt, any, index);
        try expect_text(rt, try property(rt, entry, "type"), type_name);
    }
    const any_a = try node_shared.array_at(rt, any, 0);
    try expect_keys(rt, any_a, &.{ "type", "address", "ttl" });
    const any_txt = try node_shared.array_at(rt, any, 6);
    try expect_keys(rt, any_txt, &.{ "type", "entries" });
    const any_mx = try node_shared.array_at(rt, any, 5);
    try expect_keys(rt, any_mx, &.{ "type", "priority", "exchange" });

    // The generic resolve picks the query by its rrtype.
    const by_type = make_recorder(rt);
    _ = try node_shared.call_method(rt, instance, "resolve", &.{ node_shared.text_value(rt, "host.test"), node_shared.text_value(rt, "MX"), by_type.callback });
    try drain_queue(rt);
    const by_type_mx = try node_shared.array_at(rt, try result_of(rt, by_type.record), 0);
    try expect_text(rt, try property(rt, by_type_mx, "exchange"), "mail.example.com");

    // The errors carry node's codes, syscall and hostname.
    const failures = [_]struct { name: []const u8, method: []const u8, code: []const u8, syscall: []const u8 }{
        .{ .name = "nx.test", .method = "resolve4", .code = "ENOTFOUND", .syscall = "queryA" },
        .{ .name = "refused.test", .method = "resolveMx", .code = "EREFUSED", .syscall = "queryMx" },
        .{ .name = "empty.test", .method = "resolveTxt", .code = "ENODATA", .syscall = "queryTxt" },
        .{ .name = "bad.test", .method = "resolveSrv", .code = "EBADRESP", .syscall = "querySrv" },
    };
    for (failures) |failure| {
        const record = try resolve_with(rt, instance, failure.method, failure.name);
        const thrown = node_dns.field(rt, record, "first");
        try testing.expect(value_module.is_object(thrown));
        try expect_text(rt, try property(rt, thrown, "code"), failure.code);
        try expect_text(rt, try property(rt, thrown, "syscall"), failure.syscall);
        try expect_text(rt, try property(rt, thrown, "hostname"), failure.name);
    }

    stop_responder(opened.port);
    thread.join();
    joined = true;
    try testing.expect(!responder.failed);
    try testing.expectEqual(@as(u32, 18), responder.answered.load(.acquire));
}

test "lookup_family follows a CNAME to its target and run_query reports a name too long" {
    //
    // An A query answered with a CNAME is asked again for the CNAME's target, as c-ares
    // follows it, and a name the wire format cannot hold fails with EBADNAME before any
    // server is asked.
    //
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const opened = open_responder() orelse return error.SkipZigTest;
    var responder: DnsResponder = .{ .descriptor = opened.descriptor, .failed = false, .answered = .init(0) };
    const thread = try std.Thread.spawn(.{}, dns_responder, .{&responder});
    defer {
        stop_responder(opened.port);
        thread.join();
        _ = std.os.linux.close(opened.descriptor);
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const record = try node_dns.make_resolver_record(rt, state, 2000, 1, 0);
    const servers = node_shared.make_array(rt);
    var server_text: [32]u8 = undefined;
    const server = try std.fmt.bufPrint(&server_text, "127.0.0.1:{d}", .{opened.port});
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, server));
    try node_dns.set_servers(rt, state, record, servers);
    const results = node_shared.make_array(rt);
    const code = try node_dns.lookup_family(rt, state, record, "alias.test", 1, results);
    try testing.expectEqualStrings("", code);
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, results));
    const entry = try node_shared.array_at(rt, results, 0);
    try expect_text(rt, try property(rt, entry, "address"), "192.0.2.7");
    try expect_number(rt, entry, "family", 4);
    try testing.expectEqual(@as(u32, 2), responder.answered.load(.acquire));

    const missing = node_shared.make_array(rt);
    try testing.expectEqualStrings("ENOTFOUND", try node_dns.lookup_family(rt, state, record, "nx.test", 28, missing));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, missing));

    var message: [512]u8 = undefined;
    var answers: [4]@import("node-dns-core.zig").Answer = undefined;
    const long_label = "a" ** 70;
    const outcome = try node_dns.run_query(rt, state, record, long_label ++ ".test", 1, &message, &answers);
    try testing.expectEqualStrings("EBADNAME", outcome.code);
}

test "a promises Resolver settles its queries with the records and rejects with node's errors" {
    //
    // The promises Resolver against a loopback nameserver: resolveMx fulfils with the MX
    // objects, resolve4 with ttl with address objects, resolve with an rrtype picks the
    // query, and an NXDOMAIN answer rejects with ENOTFOUND and the query's syscall.
    //
    if (builtin.os.tag != .linux) {
        return error.SkipZigTest;
    }
    const opened = open_responder() orelse return error.SkipZigTest;
    var responder: DnsResponder = .{ .descriptor = opened.descriptor, .failed = false, .answered = .init(0) };
    const thread = try std.Thread.spawn(.{}, dns_responder, .{&responder});
    defer {
        stop_responder(opened.port);
        thread.join();
        _ = std.os.linux.close(opened.descriptor);
    }
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const made = try node_dns.build_module(rt, state, true);
    const resolver_class = try property(rt, made, "Resolver");
    const instance = try function_module.construct(rt, resolver_class, &.{}, resolver_class);
    const servers = node_shared.make_array(rt);
    var server_text: [32]u8 = undefined;
    const server = try std.fmt.bufPrint(&server_text, "127.0.0.1:{d}", .{opened.port});
    _ = try node_shared.array_push(rt, servers, node_shared.text_value(rt, server));
    _ = try node_shared.call_method(rt, instance, "setServers", &.{servers});

    const mx_promise = try node_shared.call_method(rt, instance, "resolveMx", &.{node_shared.text_value(rt, "host.test")});
    const mx_seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, mx_promise, "then", &.{mx_seen.callback});
    try drain_queue(rt);
    const mx = try node_shared.array_at(rt, node_dns.field(rt, mx_seen.record, "first"), 0);
    try expect_number(rt, mx, "priority", 10);
    try expect_text(rt, try property(rt, mx, "exchange"), "mail.example.com");

    const ttl_options = object.create_plain_object(rt);
    node_dns.set_field(rt, ttl_options, "ttl", value_module.true_value);
    const ttl_promise = try node_shared.call_method(rt, instance, "resolve6", &.{ node_shared.text_value(rt, "host.test"), ttl_options });
    const ttl_seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, ttl_promise, "then", &.{ttl_seen.callback});
    try drain_queue(rt);
    const with_ttl = try node_shared.array_at(rt, node_dns.field(rt, ttl_seen.record, "first"), 0);
    try expect_text(rt, try property(rt, with_ttl, "address"), "2001:db8::1");
    try expect_number(rt, with_ttl, "ttl", 300);

    const typed_promise = try node_shared.call_method(rt, instance, "resolve", &.{ node_shared.text_value(rt, "host.test"), node_shared.text_value(rt, "SRV") });
    const typed_seen = make_recorder(rt);
    _ = try node_shared.call_method(rt, typed_promise, "then", &.{typed_seen.callback});
    try drain_queue(rt);
    const srv = try node_shared.array_at(rt, node_dns.field(rt, typed_seen.record, "first"), 0);
    try expect_number(rt, srv, "weight", 20);

    const failed_promise = try node_shared.call_method(rt, instance, "resolveNs", &.{node_shared.text_value(rt, "nx.test")});
    const failed_seen = make_recorder(rt);
    const ignored = make_recorder(rt);
    _ = try node_shared.call_method(rt, failed_promise, "then", &.{ ignored.callback, failed_seen.callback });
    try drain_queue(rt);
    try testing.expectEqual(@as(f64, 0), node_dns.field_number(rt, ignored.record, "count"));
    const thrown = node_dns.field(rt, failed_seen.record, "first");
    try expect_text(rt, try property(rt, thrown, "code"), "ENOTFOUND");
    try expect_text(rt, try property(rt, thrown, "syscall"), "queryNs");
    try testing.expectEqual(@as(u32, 4), responder.answered.load(.acquire));
}

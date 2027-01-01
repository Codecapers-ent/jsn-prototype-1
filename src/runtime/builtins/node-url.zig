//
// Implements the URL, URLSearchParams and URLPattern globals and the node:url module
// in Zig, on the WHATWG parser in node-url-parser.zig and the pattern compiler in
// node-url-pattern.zig, as docs/url.md explains. Each instance's state lives in a
// WeakMap only this module reaches, as the other globals modules keep theirs. The
// legacy url.parse, url.resolve and Url class are left out, as node deprecates them
// (DEP0169 and DEP0156), and docs/scope.md lists them.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const global_functions = @import("global-functions.zig");
const iteration = @import("../iteration.zig");
const node_modules = @import("node-modules.zig");
const node_path = @import("node-path.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const idna = @import("node-idna.zig");
const parser = @import("node-url-parser.zig");
const pattern = @import("node-url-pattern.zig");
const platform_module = @import("../platform.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Defines the URL, URLSearchParams and URLPattern globals, writable, not enumerable
// and configurable, as node gives them, and fills the internal module's exports. The
// dependency is node:internal/errors.
//
pub fn evaluate_url_globals(rt: *Runtime, index: u64) Thrown!void {
    const state = try make_module_state(rt, index);
    const params_class = try create_params_class(rt, state);
    node_shared.state_set(rt, state, "URLSearchParams", params_class);
    const url_class = try create_url_class(rt, state);
    node_shared.state_set(rt, state, "URL", url_class);
    const pattern_class = try create_pattern_class(rt, state);
    node_shared.state_set(rt, state, "URLPattern", pattern_class);
    node_shared.define_global(rt, "URL", url_class, false);
    node_shared.define_global(rt, "URLSearchParams", params_class, false);
    node_shared.define_global(rt, "URLPattern", pattern_class, false);
    try node_modules.set_export(rt, index, "URL", url_class);
    try node_modules.set_export(rt, index, "URLPattern", pattern_class);
    try node_modules.set_export(rt, index, "URLSearchParams", params_class);
    assert(value_module.is_object(url_class));
    assert(value_module.is_object(params_class));
}

//
// Fills node:url's exports: the classes from the globals module and the module
// functions, with a default object holding them in node's order. The dependencies
// are node:internal/globals/url, node:internal/errors and node:buffer, in that
// order.
//
pub fn evaluate_url_module(rt: *Runtime, index: u64) Thrown!void {
    const url_class = try node_modules.dependency_export(rt, index, 0, "URL");
    const pattern_class = try node_modules.dependency_export(rt, index, 0, "URLPattern");
    const params_class = try node_modules.dependency_export(rt, index, 0, "URLSearchParams");
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "URL", url_class);
    node_shared.state_set(rt, state, "URLSearchParams", params_class);
    const error_names = [_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_MISSING_ARGS" };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 1, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const buffer = try node_modules.dependency_export(rt, index, 2, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const made = object.create_plain_object(rt);
    try node_modules.set_export(rt, index, "default", made);
    const entries = [_]struct { name: []const u8, body: ?define.NativeBody, length: u32 }{
        .{ .name = "URL", .body = null, .length = 0 },
        .{ .name = "URLPattern", .body = null, .length = 0 },
        .{ .name = "URLSearchParams", .body = null, .length = 0 },
        .{ .name = "domainToASCII", .body = domain_to_ascii_body, .length = 1 },
        .{ .name = "domainToUnicode", .body = domain_to_unicode_body, .length = 1 },
        .{ .name = "pathToFileURL", .body = path_to_file_url_body, .length = 2 },
        .{ .name = "fileURLToPath", .body = file_url_to_path_body, .length = 1 },
        .{ .name = "fileURLToPathBuffer", .body = file_url_to_path_buffer_body, .length = 1 },
        .{ .name = "format", .body = format_body, .length = 2 },
        .{ .name = "urlToHttpOptions", .body = url_to_http_options_body, .length = 1 },
    };
    const classes = [_]Value{ url_class, pattern_class, params_class };
    inline for (entries, 0..) |entry, position| {
        var held: Value = undefined;
        if (entry.body) |body| {
            held = node_shared.make_plain_function(rt, body, entry.name, entry.length, state);
        } else {
            held = classes[position];
        }
        assert(value_module.is_object(held));
        try node_modules.set_export(rt, index, entry.name, held);
        node_modules.define_enumerable(rt, made, entry.name, held);
    }
    assert(value_module.is_object(made));
}

//
// Makes the shared state of the globals module: the WeakMaps of instance state and
// the error constructors taken from node:internal/errors.
//
pub fn make_module_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "urls", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "params", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "patterns", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "objectUrls", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "objectUrlCount", value_module.from_number(0));
    const error_names = [_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_MISSING_ARGS" };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const create = try node_modules.dependency_export(rt, index, 1, "createObjectURL");
    node_shared.state_set(rt, state, "createObjectURL", create);
    const revoke = try node_modules.dependency_export(rt, index, 1, "revokeObjectURL");
    node_shared.state_set(rt, state, "revokeObjectURL", revoke);
    assert(value_module.is_object(state));
    return state;
}

//
// Returns the allocator for one operation's temporary text, ending the process when
// memory runs out, as the other native modules do.
//
pub fn allocator_of(rt: *Runtime) Allocator {
    const held = runtime_state.system_allocator(rt);
    assert(@intFromPtr(rt.system_memory.platform) == @intFromPtr(&rt.platform));
    return held;
}

//
// Ends the process for an allocation failure in a URL operation.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(@intFromPtr(rt.system_memory.platform) == @intFromPtr(&rt.platform));
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Converts a JavaScript value to the UTF-8 text a URL operation reads: the string
// conversion node runs, with a lone surrogate read as U+FFFD, as a USVString is.
// Owned by the caller.
//
pub fn text_argument(rt: *Runtime, value: Value) Thrown![]u8 {
    const text = try conversions.to_string(rt, value);
    assert(value_module.is_string(text));
    return utf8_of_string(rt, text);
}

//
// Returns the UTF-8 text of a JavaScript string, with a lone surrogate read as
// U+FFFD. Owned by the caller.
//
pub fn utf8_of_string(rt: *Runtime, text: Value) []u8 {
    assert(value_module.is_string(text));
    const allocator = allocator_of(rt);
    const units = string.units_of(rt, text);
    const count = string.units_length(units);
    var out: ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < count) {
        var code_point: u21 = string.unit_at(units, index);
        index += 1;
        if (code_point >= 0xd800 and code_point <= 0xdbff) {
            if (index < count) {
                const low = string.unit_at(units, index);
                if (low >= 0xdc00 and low <= 0xdfff) {
                    code_point = 0x10000 + ((code_point - 0xd800) << 10) + (low - 0xdc00);
                    index += 1;
                } else {
                    code_point = 0xfffd;
                }
            } else {
                code_point = 0xfffd;
            }
        } else if (code_point >= 0xdc00 and code_point <= 0xdfff) {
            code_point = 0xfffd;
        }
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(code_point, &buffer) catch 3;
        out.appendSlice(allocator, buffer[0..length]) catch out_of_memory(rt);
    }
    const result = out.toOwnedSlice(allocator) catch out_of_memory(rt);
    assert(result.len >= count or count == 0);
    return result;
}

//
// Returns the JavaScript string of UTF-8 text.
//
pub fn value_of_utf8(rt: *Runtime, text: []const u8) Value {
    assert(text.len <= std.math.maxInt(u32));
    const allocator = allocator_of(rt);
    var units: ArrayList(u16) = .empty;
    defer units.deinit(allocator);
    var index: usize = 0;
    while (index < text.len) {
        const decoded = parser.decode_code_point(text, index);
        index += decoded.length;
        if (decoded.code_point < 0x10000) {
            units.append(allocator, @intCast(decoded.code_point)) catch out_of_memory(rt);
        } else {
            const rest = decoded.code_point - 0x10000;
            units.append(allocator, @intCast(0xd800 + (rest >> 10))) catch out_of_memory(rt);
            units.append(allocator, @intCast(0xdc00 + (rest & 0x3ff))) catch out_of_memory(rt);
        }
    }
    const result = string.string_from_utf16(rt, units.items);
    assert(value_module.is_string(result));
    return result;
}

//
// Throws the TypeError node gives a URL that does not parse, with its code and the
// input it refused.
//
pub fn throw_invalid_url(rt: *Runtime, input: []const u8) Thrown {
    assert(input.len <= std.math.maxInt(u32));
    return throw_coded(rt, "ERR_INVALID_URL", "Invalid URL", input);
}

//
// Throws a TypeError with node's code and message, and the input property node puts
// on a URL error when one is given.
//
pub fn throw_coded(rt: *Runtime, code: []const u8, message: []const u8, input: ?[]const u8) Thrown {
    assert(code.len > 0);
    assert(message.len > 0);
    const made = errors.create_error(rt, .type_error, message);
    node_shared.define_data(
        rt,
        made,
        "code",
        node_shared.text_value(rt, code),
        attribute.default_data,
    );
    if (input) |text| {
        node_shared.define_data(rt, made, "input", value_of_utf8(rt, text), attribute.default_data);
    }
    return runtime_state.throw_value(rt, made);
}

//
// Throws the TypeError a URL method gives a receiver that is not an instance, with
// the message node gives it.
//
pub fn throw_invalid_receiver(rt: *Runtime, class_name: []const u8) Thrown {
    assert(class_name.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Receiver must be an instance of class ");
    errors.append_text(rt, &message, class_name);
    return errors.throw_built(rt, .type_error, &message);
}

//
// Stores a parsed URL in a fresh state object: each part as a string, the host,
// query and fragment as null when absent, the port as a number or null, and the
// path as an array of segments or one opaque string. The search params object is
// added by the caller that makes the instance.
//
pub fn make_url_state(rt: *Runtime, url: *const parser.Url) Value {
    assert(url.scheme.len > 0);
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "scheme", value_of_utf8(rt, url.scheme));
    node_shared.state_set(rt, state, "username", value_of_utf8(rt, url.username));
    node_shared.state_set(rt, state, "password", value_of_utf8(rt, url.password));
    node_shared.state_set(rt, state, "host", nullable_text(rt, url.host));
    if (url.port) |port| {
        node_shared.state_set(rt, state, "port", value_module.from_number(@floatFromInt(port)));
    } else {
        node_shared.state_set(rt, state, "port", null_value);
    }
    switch (url.path) {
        .list => |segments| {
            const list = node_shared.make_array(rt);
            for (segments) |segment| {
                _ = node_shared.array_push(rt, list, value_of_utf8(rt, segment)) catch unreachable;
            }
            node_shared.state_set(rt, state, "path", list);
            node_shared.state_set(rt, state, "opaque", value_module.false_value);
        },
        .opaque_path => |text| {
            node_shared.state_set(rt, state, "path", value_of_utf8(rt, text));
            node_shared.state_set(rt, state, "opaque", value_module.true_value);
        },
    }
    node_shared.state_set(rt, state, "query", nullable_text(rt, url.query));
    node_shared.state_set(rt, state, "fragment", nullable_text(rt, url.fragment));
    assert(value_module.is_object(state));
    return state;
}

//
// Returns a string value for `text`, or null when there is none.
//
pub fn nullable_text(rt: *Runtime, text: ?[]const u8) Value {
    assert(text == null or text.?.len <= std.math.maxInt(u32));
    if (text) |held| {
        return value_of_utf8(rt, held);
    }
    return null_value;
}

//
// Writes a parsed URL into an instance's state object, keeping the search params
// object it holds and refreshing its pairs from the query.
//
pub fn store_url_state(rt: *Runtime, state: Value, url: *const parser.Url) Thrown!void {
    assert(url.scheme.len > 0);
    const fresh = make_url_state(rt, url);
    const names = [_][]const u8{
        "scheme", "username", "password", "host", "port", "path", "opaque", "query", "fragment",
    };
    for (names) |name| {
        node_shared.state_set(rt, state, name, try node_shared.state_get(rt, fresh, name));
    }
    const params = try node_shared.state_get(rt, state, "searchParams");
    if (value_module.is_object(params)) {
        try refresh_params(rt, params, url.query);
    }
    assert(value_module.is_object(state));
}

//
// Reads an instance's state object back into a parsed URL, owned by the caller.
//
pub fn read_url_state(rt: *Runtime, state: Value) Thrown!parser.Url {
    assert(value_module.is_object(state));
    const allocator = allocator_of(rt);
    var url: parser.Url = .{
        .scheme = try state_text(rt, state, "scheme"),
        .username = undefined,
        .password = undefined,
        .host = null,
        .port = null,
        .path = .{ .list = &.{} },
        .query = null,
        .fragment = null,
    };
    url.username = try state_text(rt, state, "username");
    url.password = try state_text(rt, state, "password");
    url.host = try state_nullable_text(rt, state, "host");
    const port = try node_shared.state_get(rt, state, "port");
    if (port != null_value) {
        const number = try conversions.to_number(rt, port);
        url.port = @intFromFloat(number);
    }
    const is_opaque = try node_shared.state_get(rt, state, "opaque");
    const path = try node_shared.state_get(rt, state, "path");
    if (is_opaque == value_module.true_value) {
        url.path = .{ .opaque_path = utf8_of_string(rt, path) };
    } else {
        const count = try node_shared.array_length(rt, path);
        const segments = allocator.alloc([]u8, @intCast(count)) catch out_of_memory(rt);
        for (segments) |*segment| {
            segment.* = &.{};
        }
        url.path = .{ .list = segments };
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const held = try node_shared.array_at(rt, path, index);
            segments[@intCast(index)] = utf8_of_string(rt, held);
        }
    }
    url.query = try state_nullable_text(rt, state, "query");
    url.fragment = try state_nullable_text(rt, state, "fragment");
    assert(url.scheme.len > 0);
    return url;
}

//
// Returns the UTF-8 text a state object holds under `name`, owned by the caller.
//
pub fn state_text(rt: *Runtime, state: Value, name: []const u8) Thrown![]u8 {
    assert(name.len > 0);
    const held = try node_shared.state_get(rt, state, name);
    assert(value_module.is_string(held));
    return utf8_of_string(rt, held);
}

//
// Returns the UTF-8 text a state object holds under `name`, or null when it holds
// null. Owned by the caller.
//
pub fn state_nullable_text(rt: *Runtime, state: Value, name: []const u8) Thrown!?[]u8 {
    assert(name.len > 0);
    const held = try node_shared.state_get(rt, state, name);
    if (held == null_value) {
        return null;
    }
    assert(value_module.is_string(held));
    return utf8_of_string(rt, held);
}

//
// Returns the state object of the URL instance `this`, or throws the receiver error
// node gives.
//
pub fn url_instance_state(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return throw_invalid_receiver(rt, "URL");
    }
    const map = try node_shared.state_get(rt, state, "urls");
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return throw_invalid_receiver(rt, "URL");
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Makes a URL instance holding `url`, with its search params object linked back to
// it, on the prototype a new call gives.
//
pub fn make_url_instance(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    url: *const parser.Url,
) Thrown!Value {
    assert(url.scheme.len > 0);
    const instance = object.create_object(rt, prototype);
    const held = make_url_state(rt, url);
    const params = try make_params_instance(rt, state, url.query, instance);
    node_shared.state_set(rt, held, "searchParams", params);
    const map = try node_shared.state_get(rt, state, "urls");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    assert(value_module.is_object(instance));
    return instance;
}

//
// Parses `input` against `base_text`, throwing node's invalid URL error, naming
// `input`, when either does not parse.
//
pub fn parse_or_throw(
    rt: *Runtime,
    input: []const u8,
    base_text: ?[]const u8,
) Thrown!parser.Url {
    assert(input.len <= std.math.maxInt(u32));
    const allocator = allocator_of(rt);
    var base: ?parser.Url = null;
    if (base_text) |text| {
        base = parser.parse(allocator, text, null) catch out_of_memory(rt);
        if (base == null) {
            return throw_invalid_url(rt, input);
        }
    }
    defer if (base) |*held| held.deinit(allocator);
    const base_pointer: ?*const parser.Url = if (base) |*held| held else null;
    const parsed = parser.parse(allocator, input, base_pointer) catch out_of_memory(rt);
    if (parsed) |url| {
        assert(url.scheme.len > 0);
        return url;
    }
    return throw_invalid_url(rt, input);
}

//
// Makes the URL class: its prototype with toString, the accessors in node's order,
// toJSON and its Symbol.toStringTag, and the parse, canParse, createObjectURL and
// revokeObjectURL statics.
//
pub fn create_url_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        url_constructor,
        "URL",
        1,
        prototype,
        0,
        state,
    );
    node_shared.define_kept_method(rt, prototype, "toString", url_to_string, 0, state, true, @src());
    const accessors = [_]struct {
        name: []const u8,
        getter: define.NativeBody,
        setter: ?define.NativeBody,
    }{
        .{ .name = "href", .getter = url_get_href, .setter = url_set_href },
        .{ .name = "origin", .getter = url_get_origin, .setter = null },
        .{ .name = "protocol", .getter = url_get_protocol, .setter = url_set_protocol },
        .{ .name = "username", .getter = url_get_username, .setter = url_set_username },
        .{ .name = "password", .getter = url_get_password, .setter = url_set_password },
        .{ .name = "host", .getter = url_get_host, .setter = url_set_host },
        .{ .name = "hostname", .getter = url_get_hostname, .setter = url_set_hostname },
        .{ .name = "port", .getter = url_get_port, .setter = url_set_port },
        .{ .name = "pathname", .getter = url_get_pathname, .setter = url_set_pathname },
        .{ .name = "search", .getter = url_get_search, .setter = url_set_search },
        .{ .name = "searchParams", .getter = url_get_search_params, .setter = null },
        .{ .name = "hash", .getter = url_get_hash, .setter = url_set_hash },
    };
    inline for (accessors) |accessor| {
        node_shared.define_accessor_on(
            rt,
            prototype,
            accessor.name,
            accessor.getter,
            accessor.setter,
            state,
            true,
        );
    }
    node_shared.define_kept_method(rt, prototype, "toJSON", url_to_string, 0, state, true, @src());
    node_shared.define_tag(rt, prototype, "URL");
    _ = node_shared.define_static_method(rt, constructor, "parse", url_parse_static, 1, state);
    _ = node_shared.define_static_method(rt, constructor, "canParse", url_can_parse, 1, state);
    _ = node_shared.define_static_method(
        rt,
        constructor,
        "createObjectURL",
        url_create_object_url,
        1,
        state,
    );
    _ = node_shared.define_static_method(
        rt,
        constructor,
        "revokeObjectURL",
        url_revoke_object_url,
        1,
        state,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// The URL constructor: parses its first argument against the optional base, as node
// does, refusing a call without new and a call with no argument.
//
pub fn url_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "URL");
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "url");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const allocator = allocator_of(rt);
    const input = try text_argument(rt, argument(call, 0));
    defer allocator.free(input);
    var base_text: ?[]u8 = null;
    defer if (base_text) |text| allocator.free(text);
    if (argument(call, 1) != undefined_value) {
        base_text = try text_argument(rt, argument(call, 1));
    }
    var url = try parse_or_throw(rt, input, base_text);
    defer url.deinit(allocator);
    const fallback = try node_shared.state_get(rt, state, "URL");
    const fallback_prototype = try node_shared.property(rt, fallback, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback_prototype);
    const instance = try make_url_instance(rt, state, prototype, &url);
    assert(value_module.is_object(instance));
    return instance;
}

//
// URL.parse(url, base): the URL the arguments parse to, or null when they do not.
//
pub fn url_parse_static(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "url");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const allocator = allocator_of(rt);
    const input = try text_argument(rt, argument(call, 0));
    defer allocator.free(input);
    var base_text: ?[]u8 = null;
    defer if (base_text) |text| allocator.free(text);
    if (argument(call, 1) != undefined_value) {
        base_text = try text_argument(rt, argument(call, 1));
    }
    var base: ?parser.Url = null;
    if (base_text) |text| {
        base = parser.parse(allocator, text, null) catch out_of_memory(rt);
        if (base == null) {
            return null_value;
        }
    }
    defer if (base) |*held| held.deinit(allocator);
    const base_pointer: ?*const parser.Url = if (base) |*held| held else null;
    const parsed = parser.parse(allocator, input, base_pointer) catch out_of_memory(rt);
    if (parsed == null) {
        return null_value;
    }
    var url = parsed.?;
    defer url.deinit(allocator);
    const url_class = try node_shared.state_get(rt, state, "URL");
    const prototype = try node_shared.property(rt, url_class, "prototype");
    return make_url_instance(rt, state, prototype, &url);
}

//
// URL.canParse(url, base): whether the arguments parse to a URL.
//
pub fn url_can_parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    if (call.arguments.len == 0) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        const name = node_shared.text_value(rt, "url");
        return node_shared.throw_node_error(rt, constructor, &.{name});
    }
    const allocator = allocator_of(rt);
    const input = try text_argument(rt, argument(call, 0));
    defer allocator.free(input);
    var base_text: ?[]u8 = null;
    defer if (base_text) |text| allocator.free(text);
    if (argument(call, 1) != undefined_value) {
        base_text = try text_argument(rt, argument(call, 1));
    }
    var base: ?parser.Url = null;
    if (base_text) |text| {
        base = parser.parse(allocator, text, null) catch out_of_memory(rt);
        if (base == null) {
            return value_module.false_value;
        }
    }
    defer if (base) |*held| held.deinit(allocator);
    const base_pointer: ?*const parser.Url = if (base) |*held| held else null;
    const parsed = parser.parse(allocator, input, base_pointer) catch out_of_memory(rt);
    if (parsed) |held| {
        var url = held;
        url.deinit(allocator);
        return value_module.true_value;
    }
    return value_module.false_value;
}

//
// URL.createObjectURL(obj): a blob: URL naming a Blob, as node gives, from the
// registry the web streams module keeps, which buffer.resolveObjectURL reads.
//
pub fn url_create_object_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const create = try node_shared.state_get(rt, state, "createObjectURL");
    assert(value_module.is_object(create));
    return function.call(rt, create, undefined_value, &.{argument(call, 0)});
}

//
// URL.revokeObjectURL(url): drops the Blob the URL names, when it names one.
//
pub fn url_revoke_object_url(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const revoke = try node_shared.state_get(rt, state, "revokeObjectURL");
    assert(value_module.is_object(revoke));
    return function.call(rt, revoke, undefined_value, &.{argument(call, 0)});
}

//
// Returns the part of the URL instance a getter reads, as a string value. The part
// names the getter: href, origin, protocol, username, password, host, hostname,
// port, pathname, search or hash.
//
pub fn url_part(rt: *Runtime, call: *const NativeCall, part: []const u8) Thrown!Value {
    assert(part.len > 0);
    const state = node_shared.state_of(call);
    const held = try url_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    var url = try read_url_state(rt, held);
    defer url.deinit(allocator);
    const text = try url_part_text(rt, &url, part);
    defer allocator.free(text);
    const result = value_of_utf8(rt, text);
    assert(value_module.is_string(result));
    return result;
}

//
// Returns the text of one part of a parsed URL, owned by the caller.
//
pub fn url_part_text(rt: *Runtime, url: *const parser.Url, part: []const u8) Thrown![]u8 {
    assert(part.len > 0);
    const allocator = allocator_of(rt);
    if (std.mem.eql(u8, part, "href")) {
        return parser.serialize(allocator, url, false) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "origin")) {
        return parser.origin_of(allocator, url) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "protocol")) {
        return std.mem.concat(allocator, u8, &.{ url.scheme, ":" }) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "username")) {
        return allocator.dupe(u8, url.username) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "password")) {
        return allocator.dupe(u8, url.password) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "hostname")) {
        return allocator.dupe(u8, url.host orelse "") catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "host")) {
        if (url.port) |port| {
            return std.fmt.allocPrint(
                allocator,
                "{s}:{d}",
                .{ url.host orelse "", port },
            ) catch out_of_memory(rt);
        }
        return allocator.dupe(u8, url.host orelse "") catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "port")) {
        if (url.port) |port| {
            return std.fmt.allocPrint(allocator, "{d}", .{port}) catch out_of_memory(rt);
        }
        return allocator.dupe(u8, "") catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "pathname")) {
        return parser.pathname_of(allocator, url) catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "search")) {
        if (url.query) |query| {
            if (query.len > 0) {
                return std.mem.concat(allocator, u8, &.{ "?", query }) catch out_of_memory(rt);
            }
        }
        return allocator.dupe(u8, "") catch out_of_memory(rt);
    }
    if (std.mem.eql(u8, part, "hash")) {
        if (url.fragment) |fragment| {
            if (fragment.len > 0) {
                return std.mem.concat(
                    allocator,
                    u8,
                    &.{ "#", fragment },
                ) catch out_of_memory(rt);
            }
        }
        return allocator.dupe(u8, "") catch out_of_memory(rt);
    }
    assert(false);
    unreachable;
}

//
// Sets the part of the URL instance a setter writes, from the setter's argument
// read as a string, and returns undefined.
//
pub fn url_set_part(rt: *Runtime, call: *const NativeCall, part: []const u8) Thrown!Value {
    assert(part.len > 0);
    const state = node_shared.state_of(call);
    const held = try url_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const value = try text_argument(rt, argument(call, 0));
    defer allocator.free(value);
    var url = try read_url_state(rt, held);
    defer url.deinit(allocator);
    if (std.mem.eql(u8, part, "href")) {
        var parsed = try parse_or_throw(rt, value, null);
        defer parsed.deinit(allocator);
        try store_url_state(rt, held, &parsed);
        return undefined_value;
    }
    if (std.mem.eql(u8, part, "protocol")) {
        parser.set_protocol(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "username")) {
        parser.set_username(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "password")) {
        parser.set_password(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "host")) {
        parser.set_host_value(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "hostname")) {
        _ = parser.set_hostname(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "port")) {
        parser.set_port(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "pathname")) {
        parser.set_pathname(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "search")) {
        _ = parser.set_search(allocator, &url, value) catch out_of_memory(rt);
    } else if (std.mem.eql(u8, part, "hash")) {
        parser.set_hash(allocator, &url, value) catch out_of_memory(rt);
    } else {
        assert(false);
        unreachable;
    }
    try store_url_state(rt, held, &url);
    assert(url.scheme.len > 0);
    return undefined_value;
}

//
// The href getter.
//
pub fn url_get_href(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "href");
}

//
// The href setter.
//
pub fn url_set_href(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "href");
}

//
// The origin getter.
//
pub fn url_get_origin(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "origin");
}

//
// The protocol getter.
//
pub fn url_get_protocol(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "protocol");
}

//
// The protocol setter.
//
pub fn url_set_protocol(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "protocol");
}

//
// The username getter.
//
pub fn url_get_username(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "username");
}

//
// The username setter.
//
pub fn url_set_username(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "username");
}

//
// The password getter.
//
pub fn url_get_password(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "password");
}

//
// The password setter.
//
pub fn url_set_password(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "password");
}

//
// The host getter.
//
pub fn url_get_host(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "host");
}

//
// The host setter.
//
pub fn url_set_host(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "host");
}

//
// The hostname getter.
//
pub fn url_get_hostname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "hostname");
}

//
// The hostname setter.
//
pub fn url_set_hostname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "hostname");
}

//
// The port getter.
//
pub fn url_get_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "port");
}

//
// The port setter.
//
pub fn url_set_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "port");
}

//
// The pathname getter.
//
pub fn url_get_pathname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "pathname");
}

//
// The pathname setter.
//
pub fn url_set_pathname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "pathname");
}

//
// The search getter.
//
pub fn url_get_search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "search");
}

//
// The search setter.
//
pub fn url_set_search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "search");
}

//
// The searchParams getter: the params object the instance holds.
//
pub fn url_get_search_params(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try url_instance_state(rt, state, call.this);
    const params = try node_shared.state_get(rt, held, "searchParams");
    assert(value_module.is_object(params));
    return params;
}

//
// The hash getter.
//
pub fn url_get_hash(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "hash");
}

//
// The hash setter.
//
pub fn url_set_hash(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_set_part(rt, call, "hash");
}

//
// URL.prototype.toString and toJSON: the href.
//
pub fn url_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return url_part(rt, call, "href");
}

//
// Makes the URLSearchParams class: its prototype with the size getter, the methods
// in node's order, the inspect custom method, its Symbol.toStringTag and
// Symbol.iterator as entries.
//
pub fn create_params_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        params_constructor,
        "URLSearchParams",
        0,
        prototype,
        0,
        state,
    );
    node_shared.define_accessor_on(rt, prototype, "size", params_get_size, null, state, true);
    const methods = [_]struct { name: []const u8, body: define.NativeBody, length: u32 }{
        .{ .name = "append", .body = params_append, .length = 2 },
        .{ .name = "delete", .body = params_delete, .length = 1 },
        .{ .name = "get", .body = params_get, .length = 1 },
        .{ .name = "getAll", .body = params_get_all, .length = 1 },
        .{ .name = "has", .body = params_has, .length = 1 },
        .{ .name = "set", .body = params_set, .length = 2 },
        .{ .name = "sort", .body = params_sort, .length = 0 },
        .{ .name = "entries", .body = params_entries, .length = 0 },
        .{ .name = "forEach", .body = params_for_each, .length = 1 },
        .{ .name = "keys", .body = params_keys, .length = 0 },
        .{ .name = "values", .body = params_values, .length = 0 },
        .{ .name = "toString", .body = params_to_string, .length = 0 },
    };
    var entries_function: Value = undefined;
    inline for (methods) |method| {
        const made = node_shared.define_method_on(
            rt,
            prototype,
            method.name,
            method.body,
            method.length,
            state,
            true,
        );
        if (std.mem.eql(u8, method.name, "entries")) {
            entries_function = made;
        }
    }
    const inspect_key = try inspect_custom_key(rt);
    const inspect_function = define.create_function(
        rt,
        params_inspect,
        define.key_of(rt, "inspect"),
        2,
    );
    define.slots_of(inspect_function)[0] = state;
    object.define_property_with_attributes(
        rt,
        prototype,
        inspect_key,
        inspect_function,
        attribute.writable | attribute.configurable,
    );
    node_shared.define_tag(rt, prototype, "URLSearchParams");
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_property_with_attributes(
        rt,
        prototype,
        iterator_key,
        entries_function,
        attribute.writable | attribute.configurable,
    );
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Returns the Symbol(nodejs.util.inspect.custom) key, from the global registry node
// keeps it in.
//
pub fn inspect_custom_key(rt: *Runtime) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    const symbol_constructor = try node_shared.property(rt, global, "Symbol");
    const for_function = try node_shared.property(rt, symbol_constructor, "for");
    const name = node_shared.text_value(rt, "nodejs.util.inspect.custom");
    const key = try function.call(rt, for_function, symbol_constructor, &.{name});
    assert(value_module.is_symbol(key));
    return key;
}

//
// The URLSearchParams constructor: a query string, a sequence of pairs, a record of
// names to values, or another URLSearchParams, as node reads each.
//
pub fn params_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "URLSearchParams");
    const list = node_shared.make_array(rt);
    const input = argument(call, 0);
    if (input != undefined_value) {
        try fill_params_list(rt, state, list, input);
    }
    const fallback = try node_shared.state_get(rt, state, "URLSearchParams");
    const fallback_prototype = try node_shared.property(rt, fallback, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback_prototype);
    const instance = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "list", list);
    node_shared.state_set(rt, held, "url", null_value);
    const map = try node_shared.state_get(rt, state, "params");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    assert(value_module.is_object(instance));
    return instance;
}

//
// Fills a params list from a constructor argument: a string parsed as a query, an
// iterable of pairs, or a record whose own enumerable string keys are the names.
//
pub fn fill_params_list(rt: *Runtime, state: Value, list: Value, input: Value) Thrown!void {
    assert(value_module.is_object(list));
    if (value_module.is_string(input)) {
        const allocator = allocator_of(rt);
        const text = utf8_of_string(rt, input);
        defer allocator.free(text);
        var rest = text;
        if (rest.len > 0 and rest[0] == '?') {
            rest = rest[1..];
        }
        const pairs = parser.parse_query_pairs(allocator, rest) catch out_of_memory(rt);
        defer {
            for (pairs) |pair| {
                allocator.free(pair.name);
                allocator.free(pair.value);
            }
            allocator.free(pairs);
        }
        for (pairs) |pair| {
            try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value));
        }
        return;
    }
    if (value_module.is_object(input)) {
        const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
        const method = try object.get_property(rt, input, iterator_key);
        if (method != undefined_value and method != null_value) {
            try fill_params_from_sequence(rt, state, list, input, method);
            return;
        }
        try fill_params_from_record(rt, list, input);
        return;
    }
    const text = try text_argument(rt, input);
    defer allocator_of(rt).free(text);
    const pairs = parser.parse_query_pairs(allocator_of(rt), text) catch out_of_memory(rt);
    defer {
        for (pairs) |pair| {
            allocator_of(rt).free(pair.name);
            allocator_of(rt).free(pair.value);
        }
        allocator_of(rt).free(pairs);
    }
    for (pairs) |pair| {
        try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value));
    }
    assert(value_module.is_object(state));
}

//
// Fills a params list from a sequence of pairs, refusing a pair that is not an
// iterable of two, with node's error.
//
pub fn fill_params_from_sequence(
    rt: *Runtime,
    state: Value,
    list: Value,
    input: Value,
    method: Value,
) Thrown!void {
    assert(value_module.is_object(list));
    const record = try iteration.get_iterator_with_method(rt, input, method);
    while (true) {
        const step = try iteration.step(rt, record);
        if (step == value_module.empty_value) {
            break;
        }
        const pair = step;
        if (!value_module.is_object(pair)) {
            iteration.close_on_throw(rt, record);
            return throw_invalid_tuple(rt);
        }
        const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
        const pair_method = object.get_property(rt, pair, iterator_key) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        if (pair_method == undefined_value or pair_method == null_value) {
            iteration.close_on_throw(rt, record);
            return throw_invalid_tuple(rt);
        }
        const pair_record = iteration.get_iterator_with_method(rt, pair, pair_method) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        const name = iteration.step(rt, pair_record) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        const value = iteration.step(rt, pair_record) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        const extra = iteration.step(rt, pair_record) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        if (name == value_module.empty_value or value == value_module.empty_value or
            extra != value_module.empty_value)
        {
            iteration.close_on_throw(rt, record);
            return throw_invalid_tuple(rt);
        }
        const name_text = text_argument(rt, name) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        defer allocator_of(rt).free(name_text);
        const value_text = text_argument(rt, value) catch {
            iteration.close_on_throw(rt, record);
            return error.Thrown;
        };
        defer allocator_of(rt).free(value_text);
        try push_pair(rt, list, value_of_utf8(rt, name_text), value_of_utf8(rt, value_text));
    }
    assert(value_module.is_object(state));
}

//
// Throws the TypeError node gives a query pair that is not a pair.
//
pub fn throw_invalid_tuple(rt: *Runtime) Thrown {
    assert(@intFromPtr(rt.system_memory.platform) == @intFromPtr(&rt.platform));
    return throw_coded(
        rt,
        "ERR_INVALID_TUPLE",
        "Each query pair must be an iterable [name, value] tuple",
        null,
    );
}

//
// Fills a params list from a record: its own enumerable string keys in order, each
// value read as a string.
//
pub fn fill_params_from_record(rt: *Runtime, list: Value, input: Value) Thrown!void {
    assert(value_module.is_object(list));
    const global = runtime_state.intrinsic(rt, .global_object);
    const object_constructor = try node_shared.property(rt, global, "Object");
    const keys_function = try node_shared.property(rt, object_constructor, "keys");
    const keys = try function.call(rt, keys_function, object_constructor, &.{input});
    const count = try node_shared.array_length(rt, keys);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const key = try node_shared.array_at(rt, keys, index);
        const held = try object.get_property(rt, input, key);
        const allocator = allocator_of(rt);
        const name_text = utf8_of_string(rt, key);
        defer allocator.free(name_text);
        const value_text = try text_argument(rt, held);
        defer allocator.free(value_text);
        try push_pair(rt, list, value_of_utf8(rt, name_text), value_of_utf8(rt, value_text));
    }
    assert(index == count);
}

//
// Adds a name and value pair to a params list.
//
pub fn push_pair(rt: *Runtime, list: Value, name: Value, value: Value) Thrown!void {
    assert(value_module.is_object(list));
    const pair = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, pair, name);
    _ = try node_shared.array_push(rt, pair, value);
    _ = try node_shared.array_push(rt, list, pair);
    assert(try node_shared.array_length(rt, pair) == 2);
}

//
// Makes a URLSearchParams instance for a URL's query, linked back to the URL
// instance so edits update its query.
//
pub fn make_params_instance(
    rt: *Runtime,
    state: Value,
    query: ?[]const u8,
    url_instance: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const list = node_shared.make_array(rt);
    if (query) |text| {
        const allocator = allocator_of(rt);
        const pairs = parser.parse_query_pairs(allocator, text) catch out_of_memory(rt);
        defer {
            for (pairs) |pair| {
                allocator.free(pair.name);
                allocator.free(pair.value);
            }
            allocator.free(pairs);
        }
        for (pairs) |pair| {
            try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value));
        }
    }
    const params_class = try node_shared.state_get(rt, state, "URLSearchParams");
    const prototype = try node_shared.property(rt, params_class, "prototype");
    const instance = object.create_object(rt, prototype);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "list", list);
    node_shared.state_set(rt, held, "url", url_instance);
    const map = try node_shared.state_get(rt, state, "params");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    assert(value_module.is_object(instance));
    return instance;
}

//
// Refreshes a params instance's pairs from a URL query that changed under it.
//
pub fn refresh_params(rt: *Runtime, params: Value, query: ?[]const u8) Thrown!void {
    assert(value_module.is_object(params));
    const global = runtime_state.intrinsic(rt, .global_object);
    _ = global;
    const list = node_shared.make_array(rt);
    if (query) |text| {
        const allocator = allocator_of(rt);
        const pairs = parser.parse_query_pairs(allocator, text) catch out_of_memory(rt);
        defer {
            for (pairs) |pair| {
                allocator.free(pair.name);
                allocator.free(pair.value);
            }
            allocator.free(pairs);
        }
        for (pairs) |pair| {
            try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value));
        }
    }
    const state = try params_state_of_instance(rt, params);
    node_shared.state_set(rt, state, "list", list);
    assert(value_module.is_object(list));
}

//
// Returns the state object of a params instance, reached through the module state
// the instance's class holds. The refresh path knows the instance came from a URL,
// so it reads the state from the params WeakMap the URL state reaches through its
// searchParams link: the module state is kept on the params state itself.
//
pub fn params_state_of_instance(rt: *Runtime, params: Value) Thrown!Value {
    assert(value_module.is_object(params));
    const prototype = try object.get_prototype_of(rt, params);
    const constructor = try node_shared.property(rt, prototype, "constructor");
    const state = define.slots_of(constructor)[0];
    const map = try node_shared.state_get(rt, state, "params");
    const held = try node_shared.call_weak_map(rt, map, "get", &.{params});
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the state object of the URLSearchParams instance `this`, or throws the
// receiver error node gives.
//
pub fn params_instance_state(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return throw_invalid_receiver(rt, "URLSearchParams");
    }
    const map = try node_shared.state_get(rt, state, "params");
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return throw_invalid_receiver(rt, "URLSearchParams");
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Writes a params instance's pairs back into its URL's query, when it belongs to a
// URL: an empty list clears the query.
//
pub fn sync_params_to_url(rt: *Runtime, state: Value, held: Value) Thrown!void {
    assert(value_module.is_object(held));
    const url_instance = try node_shared.state_get(rt, held, "url");
    if (url_instance == null_value) {
        return;
    }
    const url_state = try url_instance_state(rt, state, url_instance);
    const list = try node_shared.state_get(rt, held, "list");
    const allocator = allocator_of(rt);
    const text = try serialize_params_list(rt, list);
    defer allocator.free(text);
    const count = try node_shared.array_length(rt, list);
    if (count == 0) {
        node_shared.state_set(rt, url_state, "query", null_value);
    } else {
        node_shared.state_set(rt, url_state, "query", value_of_utf8(rt, text));
    }
    assert(value_module.is_object(url_state));
}

//
// Serialises a params list as a query string, owned by the caller.
//
pub fn serialize_params_list(rt: *Runtime, list: Value) Thrown![]u8 {
    assert(value_module.is_object(list));
    const allocator = allocator_of(rt);
    const count = try node_shared.array_length(rt, list);
    const pairs = allocator.alloc(parser.QueryPair, @intCast(count)) catch out_of_memory(rt);
    defer {
        for (pairs) |pair| {
            allocator.free(pair.name);
            allocator.free(pair.value);
        }
        allocator.free(pairs);
    }
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, list, index);
        const name = try node_shared.array_at(rt, pair, 0);
        const value = try node_shared.array_at(rt, pair, 1);
        pairs[@intCast(index)] = .{
            .name = utf8_of_string(rt, name),
            .value = utf8_of_string(rt, value),
        };
    }
    const result = parser.serialize_query_pairs(allocator, pairs) catch out_of_memory(rt);
    assert(result.len > 0 or count == 0);
    return result;
}

//
// Reads the name and value arguments a params method takes, refusing a call with
// too few, with node's missing-arguments error. The texts are owned by the caller.
//
pub fn params_name_value(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    names: []const []const u8,
) Thrown!struct { name: []u8, value: ?[]u8 } {
    assert(names.len >= 1);
    if (call.arguments.len < names.len) {
        const constructor = try node_shared.state_get(rt, state, "ERR_MISSING_ARGS");
        var arguments: [2]Value = undefined;
        for (names, 0..) |name, index| {
            arguments[index] = node_shared.text_value(rt, name);
        }
        return node_shared.throw_node_error(rt, constructor, arguments[0..names.len]);
    }
    const name = try text_argument(rt, argument(call, 0));
    var value: ?[]u8 = null;
    if (names.len > 1) {
        value = try text_argument(rt, argument(call, 1));
    }
    assert(name.len <= std.math.maxInt(u32));
    return .{ .name = name, .value = value };
}

//
// The size getter: the number of pairs.
//
pub fn params_get_size(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const list = try node_shared.state_get(rt, held, "list");
    const count = try node_shared.array_length(rt, list);
    assert(count >= 0);
    return value_module.from_number(@floatFromInt(count));
}

//
// append(name, value): adds a pair at the end.
//
pub fn params_append(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{ "name", "value" });
    defer allocator.free(pair.name);
    defer allocator.free(pair.value.?);
    const list = try node_shared.state_get(rt, held, "list");
    try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value.?));
    try sync_params_to_url(rt, state, held);
    return undefined_value;
}

//
// delete(name, value): removes every pair with the name, or with the name and
// value when a value is given.
//
pub fn params_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{"name"});
    defer allocator.free(pair.name);
    var wanted: ?[]u8 = null;
    defer if (wanted) |text| allocator.free(text);
    if (call.arguments.len > 1 and argument(call, 1) != undefined_value) {
        wanted = try text_argument(rt, argument(call, 1));
    }
    const list = try node_shared.state_get(rt, held, "list");
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) {
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        var matches = std.mem.eql(u8, name, pair.name);
        if (matches and wanted != null) {
            const value = utf8_of_string(rt, try node_shared.array_at(rt, entry, 1));
            defer allocator.free(value);
            matches = std.mem.eql(u8, value, wanted.?);
        }
        if (matches) {
            _ = try node_shared.array_remove_at(rt, list, index);
        } else {
            index += 1;
        }
    }
    try sync_params_to_url(rt, state, held);
    return undefined_value;
}

//
// get(name): the first value with the name, or null.
//
pub fn params_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{"name"});
    defer allocator.free(pair.name);
    const list = try node_shared.state_get(rt, held, "list");
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        if (std.mem.eql(u8, name, pair.name)) {
            return node_shared.array_at(rt, entry, 1);
        }
    }
    assert(index == count);
    return null_value;
}

//
// getAll(name): every value with the name, in order.
//
pub fn params_get_all(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{"name"});
    defer allocator.free(pair.name);
    const list = try node_shared.state_get(rt, held, "list");
    const result = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        if (std.mem.eql(u8, name, pair.name)) {
            _ = try node_shared.array_push(rt, result, try node_shared.array_at(rt, entry, 1));
        }
    }
    assert(value_module.is_object(result));
    return result;
}

//
// has(name, value): whether a pair holds the name, and the value when one is
// given.
//
pub fn params_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{"name"});
    defer allocator.free(pair.name);
    var wanted: ?[]u8 = null;
    defer if (wanted) |text| allocator.free(text);
    if (call.arguments.len > 1 and argument(call, 1) != undefined_value) {
        wanted = try text_argument(rt, argument(call, 1));
    }
    const list = try node_shared.state_get(rt, held, "list");
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        if (!std.mem.eql(u8, name, pair.name)) {
            continue;
        }
        if (wanted == null) {
            return value_module.true_value;
        }
        const value = utf8_of_string(rt, try node_shared.array_at(rt, entry, 1));
        defer allocator.free(value);
        if (std.mem.eql(u8, value, wanted.?)) {
            return value_module.true_value;
        }
    }
    assert(index == count);
    return value_module.false_value;
}

//
// set(name, value): the first pair with the name takes the value and the rest with
// the name go, or a pair is added when none holds the name.
//
pub fn params_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const pair = try params_name_value(rt, state, call, &.{ "name", "value" });
    defer allocator.free(pair.name);
    defer allocator.free(pair.value.?);
    const list = try node_shared.state_get(rt, held, "list");
    var found = false;
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) {
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        if (!std.mem.eql(u8, name, pair.name)) {
            index += 1;
            continue;
        }
        if (!found) {
            found = true;
            try node_shared.array_set(rt, entry, 1, value_of_utf8(rt, pair.value.?));
            index += 1;
        } else {
            _ = try node_shared.array_remove_at(rt, list, index);
        }
    }
    if (!found) {
        try push_pair(rt, list, value_of_utf8(rt, pair.name), value_of_utf8(rt, pair.value.?));
    }
    try sync_params_to_url(rt, state, held);
    return undefined_value;
}

//
// sort(): orders the pairs by name, keeping the order of pairs with one name.
//
pub fn params_sort(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const list = try node_shared.state_get(rt, held, "list");
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, list, index);
        var at = index;
        while (at > 0) {
            const before = try node_shared.array_at(rt, list, at - 1);
            const before_name = try node_shared.array_at(rt, before, 0);
            const entry_name = try node_shared.array_at(rt, entry, 0);
            if (string.compare(rt, before_name, entry_name) != .gt) {
                break;
            }
            try node_shared.array_set(rt, list, at, before);
            at -= 1;
        }
        try node_shared.array_set(rt, list, at, entry);
    }
    try sync_params_to_url(rt, state, held);
    assert(index >= count or count == 0);
    return undefined_value;
}

//
// toString(): the pairs serialised as a query string.
//
pub fn params_to_string(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const list = try node_shared.state_get(rt, held, "list");
    const allocator = allocator_of(rt);
    const text = try serialize_params_list(rt, list);
    defer allocator.free(text);
    const result = value_of_utf8(rt, text);
    assert(value_module.is_string(result));
    return result;
}

//
// The inspect custom method: URLSearchParams { 'name' => 'value', ... }, as node
// writes it.
//
pub fn params_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const list = try node_shared.state_get(rt, held, "list");
    const allocator = allocator_of(rt);
    var out: ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    out.appendSlice(allocator, "URLSearchParams {") catch out_of_memory(rt);
    const count = try node_shared.array_length(rt, list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        if (index > 0) {
            out.append(allocator, ',') catch out_of_memory(rt);
        }
        const entry = try node_shared.array_at(rt, list, index);
        const name = utf8_of_string(rt, try node_shared.array_at(rt, entry, 0));
        defer allocator.free(name);
        const value = utf8_of_string(rt, try node_shared.array_at(rt, entry, 1));
        defer allocator.free(value);
        out.appendSlice(allocator, " '") catch out_of_memory(rt);
        out.appendSlice(allocator, name) catch out_of_memory(rt);
        out.appendSlice(allocator, "' => '") catch out_of_memory(rt);
        out.appendSlice(allocator, value) catch out_of_memory(rt);
        out.append(allocator, '\'') catch out_of_memory(rt);
    }
    if (count > 0) {
        out.append(allocator, ' ') catch out_of_memory(rt);
    }
    out.append(allocator, '}') catch out_of_memory(rt);
    const result = value_of_utf8(rt, out.items);
    assert(value_module.is_string(result));
    return result;
}

//
// forEach(callback, thisArg): calls the callback with value, name and the params
// for each pair, in order, reading the list as it stands at each step.
//
pub fn params_for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const callback = argument(call, 0);
    if (!object.is_callable(callback)) {
        return errors.throw_type_error(rt, "The \"callback\" argument must be of type function");
    }
    const this_arg = argument(call, 1);
    var index: u64 = 0;
    while (true) {
        const list = try node_shared.state_get(rt, held, "list");
        const count = try node_shared.array_length(rt, list);
        if (index >= count) {
            break;
        }
        const entry = try node_shared.array_at(rt, list, index);
        const name = try node_shared.array_at(rt, entry, 0);
        const value = try node_shared.array_at(rt, entry, 1);
        _ = try function.call(rt, callback, this_arg, &.{ value, name, call.this });
        index += 1;
    }
    assert(index >= 0);
    return undefined_value;
}

//
// entries(): an iterator of name and value pairs.
//
pub fn params_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_iterator(rt, call, .entries);
}

//
// keys(): an iterator of names.
//
pub fn params_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_iterator(rt, call, .keys);
}

//
// values(): an iterator of values.
//
pub fn params_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return make_params_iterator(rt, call, .values);
}

//
// Which part of each pair a params iterator gives.
//
pub const ParamsIteratorKind = enum { entries, keys, values };

//
// Makes a params iterator of one kind: an object on the iterator prototype with a
// next method holding the params state, the kind and the position in its slots.
//
pub fn make_params_iterator(
    rt: *Runtime,
    call: *const NativeCall,
    kind: ParamsIteratorKind,
) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try params_instance_state(rt, state, call.this);
    const iterator_prototype = runtime_state.intrinsic(rt, .iterator_prototype);
    const prototype = object.create_object(rt, iterator_prototype);
    node_shared.define_tag(rt, prototype, "URLSearchParams Iterator");
    const instance = object.create_object(rt, prototype);
    var next: Value = undefined;
    switch (kind) {
        .entries => next = define.create_function(
            rt,
            params_iterator_next_entries,
            define.key_of(rt, "next"),
            0,
        ),
        .keys => next = define.create_function(
            rt,
            params_iterator_next_keys,
            define.key_of(rt, "next"),
            0,
        ),
        .values => next = define.create_function(
            rt,
            params_iterator_next_values,
            define.key_of(rt, "next"),
            0,
        ),
    }
    define.slots_of(next)[0] = held;
    define.slots_of(next)[1] = value_module.from_number(0);
    object.define_property_with_attributes(
        rt,
        instance,
        define.key_of(rt, "next"),
        next,
        attribute.writable | attribute.configurable,
    );
    assert(value_module.is_object(instance));
    return instance;
}

//
// The next method of an entries iterator.
//
pub fn params_iterator_next_entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return params_iterator_next(rt, call, .entries);
}

//
// The next method of a keys iterator.
//
pub fn params_iterator_next_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return params_iterator_next(rt, call, .keys);
}

//
// The next method of a values iterator.
//
pub fn params_iterator_next_values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return params_iterator_next(rt, call, .values);
}

//
// Gives the next pair, name or value of a params iterator, or the done result at
// the end of the list as it stands.
//
pub fn params_iterator_next(
    rt: *Runtime,
    call: *const NativeCall,
    kind: ParamsIteratorKind,
) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    const position_value = define.slots_of(call.callee)[1];
    const position = try conversions.to_number(rt, position_value);
    const index: u64 = @intFromFloat(position);
    const list = try node_shared.state_get(rt, held, "list");
    const count = try node_shared.array_length(rt, list);
    const result = object.create_plain_object(rt);
    if (index >= count) {
        node_modules.define_enumerable(rt, result, "value", undefined_value);
        node_modules.define_enumerable(rt, result, "done", value_module.true_value);
        return result;
    }
    define.slots_of(call.callee)[1] = value_module.from_number(position + 1);
    const entry = try node_shared.array_at(rt, list, index);
    var held_value: Value = undefined;
    switch (kind) {
        .entries => {
            const pair = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, pair, try node_shared.array_at(rt, entry, 0));
            _ = try node_shared.array_push(rt, pair, try node_shared.array_at(rt, entry, 1));
            held_value = pair;
        },
        .keys => held_value = try node_shared.array_at(rt, entry, 0),
        .values => held_value = try node_shared.array_at(rt, entry, 1),
    }
    node_modules.define_enumerable(rt, result, "value", held_value);
    node_modules.define_enumerable(rt, result, "done", value_module.false_value);
    assert(value_module.is_object(result));
    return result;
}

//
// domainToASCII(domain): the ASCII form of a domain, or the empty string when it
// cannot be one.
//
pub fn domain_to_ascii_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const allocator = allocator_of(rt);
    const input = try text_argument(rt, argument(call, 0));
    defer allocator.free(input);
    const host = parser.canonical_hostname(allocator, "ws://x", input) catch out_of_memory(rt) orelse return node_shared.text_value(rt, "");
    defer allocator.free(host);
    return value_of_utf8(rt, host);
}

//
// domainToUnicode(domain): the Unicode form of a domain.
//
pub fn domain_to_unicode_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(call.callee));
    const allocator = allocator_of(rt);
    const input = try text_argument(rt, argument(call, 0));
    defer allocator.free(input);
    const host = parser.canonical_hostname(allocator, "ws://x", input) catch out_of_memory(rt) orelse return node_shared.text_value(rt, "");
    defer allocator.free(host);
    const unicode = idna.to_unicode(allocator, host) catch out_of_memory(rt);
    defer allocator.free(unicode);
    return value_of_utf8(rt, unicode);
}

//
// Reads a file URL argument for fileURLToPath: a URL instance or a string node
// parses, refusing anything else and a scheme that is not file, with node's errors.
// The parsed URL is owned by the caller.
//
pub fn file_url_argument(
    rt: *Runtime,
    state: Value,
    value: Value,
    name: []const u8,
) Thrown!parser.Url {
    assert(name.len > 0);
    const allocator = allocator_of(rt);
    var url: parser.Url = undefined;
    if (value_module.is_string(value)) {
        const text = utf8_of_string(rt, value);
        defer allocator.free(text);
        url = try parse_or_throw(rt, text, null);
    } else if (value_module.is_object(value)) {
        const href = node_shared.property(rt, value, "href") catch undefined_value;
        if (!value_module.is_string(href)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
            const name_value = node_shared.text_value(rt, name);
            const expected = node_shared.text_value(rt, "string or an instance of URL");
            return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, value });
        }
        const text = utf8_of_string(rt, href);
        defer allocator.free(text);
        url = try parse_or_throw(rt, text, null);
    } else {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name_value = node_shared.text_value(rt, name);
        const expected = node_shared.text_value(rt, "string or an instance of URL");
        return node_shared.throw_node_error(rt, constructor, &.{ name_value, expected, value });
    }
    if (!std.mem.eql(u8, url.scheme, "file")) {
        url.deinit(allocator);
        return throw_coded(rt, "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file", null);
    }
    assert(url.path == .list);
    return url;
}

//
// Returns whether the options argument of fileURLToPath, fileURLToPathBuffer
// and pathToFileURL asks for Windows path rules: the truthiness of its windows
// property where it holds one, and the running system where it does not, as
// node reads the option.
//
pub fn windows_option_of(rt: *Runtime, call: *const NativeCall) Thrown!bool {
    var windows = rt.platform.os == .windows;
    if (value_module.is_object(argument(call, 1))) {
        const option = try node_shared.property(rt, argument(call, 1), "windows");
        if (option != undefined_value) {
            windows = conversions.to_boolean(option);
        }
    }
    return windows;
}

//
// What getPathFromURLPosix and getPathFromURLWin32 give, a string, or what getPathBufferFromURLPosix and
// getPathBufferFromURLWin32 give, the bytes of a Buffer, or node's C++ url::FileURLToPath, which refuses
// an encoded separator as the string does and decodes as the Buffer does.
//
pub const FilePathKind = enum { text, buffer, native };

//
// getPathFromURLPosix, getPathFromURLWin32, getPathBufferFromURLPosix and getPathBufferFromURLWin32 of
// node's lib/internal/url.js: the file path a file URL names, owned by the caller. `input` is the URL
// object an error has as its `input`, where a program can see it.
//
pub fn path_of_file_url(rt: *Runtime, url: *const parser.Url, windows: bool, kind: FilePathKind, input: ?Value) Thrown![]u8 {
    assert(std.mem.eql(u8, url.scheme, "file"));
    const allocator = allocator_of(rt);
    const host = url.host orelse "";
    if (host.len > 0 and !windows) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "File URL host must be \"localhost\" or empty on ");
        errors.append_text(rt, &message, platform_name(rt));
        return throw_coded(rt, "ERR_INVALID_FILE_URL_HOST", message.items, null);
    }
    const pathname = parser.pathname_of(allocator, url) catch out_of_memory(rt);
    defer allocator.free(pathname);
    if (kind != .buffer) {
        if (std.ascii.indexOfIgnoreCase(pathname, "%2f") != null or
            (windows and std.ascii.indexOfIgnoreCase(pathname, "%5c") != null))
        {
            const message = if (windows)
                "File URL path must not include encoded \\ or / characters"
            else
                "File URL path must not include encoded / characters";
            return throw_file_url_path(rt, message, input);
        }
    }
    if (windows) {
        std.mem.replaceScalar(u8, pathname, '/', '\\');
    }
    const decoded = if (kind == .text)
        try decode_pathname(rt, pathname)
    else
        parser.percent_decode(allocator, pathname) catch out_of_memory(rt);
    if (!windows) {
        return decoded;
    }
    defer allocator.free(decoded);
    if (host.len > 0) {
        // If hostname is set, then we have a UNC path
        // Pass the hostname through domainToUnicode just in case
        // it is an IDN using punycode encoding. We do not need to worry
        // about percent encoding because the URL parser will have
        // already taken care of that for us. Note that this only
        // causes IDNs with an appropriate `xn--` prefix to be decoded.
        const unicode = idna.to_unicode(allocator, host) catch out_of_memory(rt);
        defer allocator.free(unicode);
        return std.mem.concat(allocator, u8, &.{ "\\\\", unicode, decoded }) catch out_of_memory(rt);
    }
    // Otherwise, it's a local path that requires a drive letter
    if (decoded.len < 3 or !parser.is_ascii_alpha(decoded[1]) or decoded[2] != ':') {
        return throw_file_url_path(rt, "File URL path must be absolute", input);
    }
    return allocator.dupe(u8, decoded[1..]) catch out_of_memory(rt);
}

//
// decodeURIComponent(pathname), owned by the caller.
//
fn decode_pathname(rt: *Runtime, pathname: []const u8) Thrown![]u8 {
    const allocator = allocator_of(rt);
    var units: ArrayList(u16) = .empty;
    defer units.deinit(allocator);
    // A URL's pathname is ASCII.
    for (pathname) |byte| {
        units.append(allocator, byte) catch out_of_memory(rt);
    }
    var decoded: ArrayList(u16) = .empty;
    defer decoded.deinit(allocator);
    const is_well_formed = global_functions.decode_units(allocator, units.items, "", &decoded) catch out_of_memory(rt);
    if (!is_well_formed) {
        return errors.throw_error(rt, .uri_error, "URI malformed");
    }
    // What decodeURIComponent decodes is well formed, so it has a UTF-8 form.
    return std.unicode.utf16LeToUtf8Alloc(allocator, decoded.items) catch out_of_memory(rt);
}

//
// Throws ERR_INVALID_FILE_URL_PATH, whose `input` is the URL object.
//
fn throw_file_url_path(rt: *Runtime, message: []const u8, input: ?Value) Thrown {
    const made = errors.create_error(rt, .type_error, message);
    node_shared.define_data(rt, made, "code", node_shared.text_value(rt, "ERR_INVALID_FILE_URL_PATH"), attribute.default_data);
    if (input) |value| {
        node_shared.define_data(rt, made, "input", value, attribute.default_data);
    }
    return runtime_state.throw_value(rt, made);
}

//
// The URL object of what fileURLToPath was given: the object itself, or `new URL(value)` for a string.
//
fn url_object_of(rt: *Runtime, state: Value, value: Value, url: *const parser.Url) Thrown!Value {
    if (value_module.is_object(value)) {
        return value;
    }
    const url_class = try node_shared.state_get(rt, state, "URL");
    const prototype = try node_shared.property(rt, url_class, "prototype");
    const globals_state = define.slots_of(url_class)[0];
    return make_url_instance(rt, globals_state, prototype, url);
}

//
// Returns the platform name node writes in its messages.
//
pub fn platform_name(rt: *Runtime) []const u8 {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or rt.platform.os == .windows);
    return switch (rt.platform.os) {
        .linux => "linux",
        .macos => "darwin",
        .windows => "win32",
    };
}

//
// fileURLToPath(url, options): the file path the file URL names, under the
// path rules the options argument asks for.
//
pub fn file_url_to_path_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const allocator = allocator_of(rt);
    var url = try file_url_argument(rt, state, argument(call, 0), "path");
    defer url.deinit(allocator);
    const input = try url_object_of(rt, state, argument(call, 0), &url);
    const path = try path_of_file_url(rt, &url, try windows_option_of(rt, call), .text, input);
    defer allocator.free(path);
    const result = value_of_utf8(rt, path);
    assert(value_module.is_string(result));
    return result;
}

//
// fileURLToPathBuffer(url, options): the file path the file URL names, as a
// Buffer, under the path rules the options argument asks for.
//
pub fn file_url_to_path_buffer_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const allocator = allocator_of(rt);
    var url = try file_url_argument(rt, state, argument(call, 0), "path");
    defer url.deinit(allocator);
    const input = try url_object_of(rt, state, argument(call, 0), &url);
    const path = try path_of_file_url(rt, &url, try windows_option_of(rt, call), .buffer, input);
    defer allocator.free(path);
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const from = try node_shared.property(rt, buffer, "from");
    const result = try function.call(
        rt,
        from,
        buffer,
        &.{ string.string_from_latin1(rt, path), node_shared.text_value(rt, "latin1") },
    );
    assert(value_module.is_object(result));
    return result;
}

//
// pathToFileURL(path, options): the file URL of a path, resolved against the
// working directory when the path is relative, as node resolves it.
//
pub fn path_to_file_url_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const allocator = allocator_of(rt);
    const input = argument(call, 0);
    if (!value_module.is_string(input)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "path");
        const expected = node_shared.text_value(rt, "string");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, input });
    }
    const windows = try windows_option_of(rt, call);
    var url = try url_of_file_path(rt, state, input, windows);
    defer url.deinit(allocator);
    return url_object_of(rt, state, input, &url);
}

//
// Returns the absolute form of a file path: a relative path joined to the working
// directory, with dot segments resolved. Owned by the caller.
//
pub fn resolve_file_path(rt: *Runtime, path: []const u8, windows: bool) []u8 {
    assert(path.len <= std.math.maxInt(u32));
    const allocator = allocator_of(rt);
    var joined: ArrayList(u8) = .empty;
    defer joined.deinit(allocator);
    const absolute = is_absolute_path(path, windows);
    if (!absolute) {
        var buffer: [4096]u8 = undefined;
        const cwd = platform_module.current_directory(&rt.platform, &buffer) orelse "/";
        joined.appendSlice(allocator, cwd) catch out_of_memory(rt);
        if (joined.items.len == 0 or joined.items[joined.items.len - 1] != '/') {
            const separator: u8 = if (windows) '\\' else '/';
            joined.append(allocator, separator) catch out_of_memory(rt);
        }
    }
    joined.appendSlice(allocator, path) catch out_of_memory(rt);
    const result = normalize_file_path(rt, joined.items, windows);
    assert(result.len > 0);
    return result;
}

//
// Returns whether a path is absolute on the platform it is read for.
//
pub fn is_absolute_path(path: []const u8, windows: bool) bool {
    assert(path.len <= std.math.maxInt(u32));
    if (path.len == 0) {
        return false;
    }
    if (path[0] == '/') {
        return true;
    }
    if (windows) {
        if (path[0] == '\\') {
            return true;
        }
        if (path.len >= 3 and parser.is_ascii_alpha(path[0]) and path[1] == ':') {
            return path[2] == '/' or path[2] == '\\';
        }
    }
    assert(path[0] != 0 or path.len == 1);
    return false;
}

//
// Returns a path with dot segments resolved and separators as slashes, keeping a
// trailing slash. Owned by the caller.
//
pub fn normalize_file_path(rt: *Runtime, path: []const u8, windows: bool) []u8 {
    assert(path.len > 0);
    const allocator = allocator_of(rt);
    var prefix: ArrayList(u8) = .empty;
    defer prefix.deinit(allocator);
    var rest = path;
    if (windows and path.len >= 2 and parser.is_ascii_alpha(path[0]) and path[1] == ':') {
        prefix.appendSlice(allocator, path[0..2]) catch out_of_memory(rt);
        rest = path[2..];
    } else if (windows and path.len >= 2 and path[0] == '\\' and path[1] == '\\') {
        // The loop below writes a slash before every segment, so one more
        // slash makes the two that start a UNC path.
        prefix.append(allocator, '/') catch out_of_memory(rt);
        rest = path[2..];
    }
    var segments: ArrayList([]const u8) = .empty;
    defer segments.deinit(allocator);
    var start: usize = 0;
    var index: usize = 0;
    while (index <= rest.len) {
        const at_end = index == rest.len;
        const separator = !at_end and (rest[index] == '/' or (windows and rest[index] == '\\'));
        if (at_end or separator) {
            const segment = rest[start..index];
            if (std.mem.eql(u8, segment, "..")) {
                if (segments.items.len > 0) {
                    _ = segments.pop();
                }
            } else if (segment.len > 0 and !std.mem.eql(u8, segment, ".")) {
                segments.append(allocator, segment) catch out_of_memory(rt);
            }
            start = index + 1;
        }
        index += 1;
    }
    var out: ArrayList(u8) = .empty;
    out.appendSlice(allocator, prefix.items) catch out_of_memory(rt);
    for (segments.items) |segment| {
        out.append(allocator, '/') catch out_of_memory(rt);
        out.appendSlice(allocator, segment) catch out_of_memory(rt);
    }
    if (out.items.len == prefix.items.len) {
        out.append(allocator, '/') catch out_of_memory(rt);
    } else if (path[path.len - 1] == '/' or (windows and path[path.len - 1] == '\\')) {
        out.append(allocator, '/') catch out_of_memory(rt);
    }
    const result = out.toOwnedSlice(allocator) catch out_of_memory(rt);
    assert(result.len > 0);
    return result;
}

//
// pathToFileURL(filepath, { windows }) of lib/internal/url.js: the URL, owned by the caller, or
// ERR_INVALID_ARG_VALUE, a property of `codes`, for a Windows network path with no server name or no
// resource.
//
pub fn url_of_file_path(rt: *Runtime, codes: Value, filepath: Value, windows: bool) Thrown!parser.Url {
    const allocator = allocator_of(rt);
    const text = utf8_of_string(rt, filepath);
    defer allocator.free(text);
    const is_unc = windows and std.mem.startsWith(u8, text, "\\\\");
    var resolved: ArrayList(u8) = .empty;
    defer resolved.deinit(allocator);
    if (is_unc) {
        resolved.appendSlice(allocator, text) catch out_of_memory(rt);
    } else {
        const made = if (windows)
            try node_path.resolve_win32(rt, &.{filepath})
        else
            try node_path.resolve_posix(rt, &.{filepath});
        const made_text = utf8_of_string(rt, made);
        defer allocator.free(made_text);
        resolved.appendSlice(allocator, made_text) catch out_of_memory(rt);
    }
    if (is_unc or (windows and std.mem.startsWith(u8, resolved.items, "\\\\"))) {
        const path = resolved.items;
        // The path prefix \\?\UNC\ of an extended network path is left out.
        const prefix_length: usize = if (std.mem.startsWith(u8, path, "\\\\?\\UNC\\")) 8 else 2;
        const host_end = std.mem.indexOfScalarPos(u8, path, prefix_length, '\\') orelse {
            return throw_file_path(rt, codes, path, "Missing UNC resource path");
        };
        if (host_end == 2) {
            return throw_file_path(rt, codes, path, "Empty UNC servername");
        }
        return file_url_of_path(rt, path[host_end..], path[prefix_length..host_end], true);
    }
    // path.resolve strips trailing slashes so we must add them back
    const last = if (text.len > 0) text[text.len - 1] else 0;
    const separator: u8 = if (node_path.is_windows_platform(rt)) '\\' else '/';
    if ((last == '/' or (windows and last == '\\')) and resolved.items[resolved.items.len - 1] != separator) {
        resolved.append(allocator, '/') catch out_of_memory(rt);
    }
    return file_url_of_path(rt, resolved.items, null, windows);
}

//
// Throws ERR_INVALID_ARG_VALUE for the argument 'path' of pathToFileURL.
//
pub fn throw_file_path(rt: *Runtime, codes: Value, path: []const u8, reason: []const u8) Thrown {
    const constructor = try node_shared.property(rt, codes, "ERR_INVALID_ARG_VALUE");
    return node_shared.throw_node_error(rt, constructor, &.{
        node_shared.text_value(rt, "path"),
        value_of_utf8(rt, path),
        node_shared.text_value(rt, reason),
    });
}

//
// PathToFileURL of node's src/node_url.cc: the file URL of an absolute path, with the characters a
// URL's parser would read as something else than a part of the path escaped (EncodePathChars), and
// with the host of a Windows network path, or ERR_INVALID_URL for a host the URL's parser refuses. The
// URL is owned by the caller.
//
pub fn file_url_of_path(rt: *Runtime, path: []const u8, host: ?[]const u8, windows: bool) Thrown!parser.Url {
    assert(path.len > 0);
    const allocator = allocator_of(rt);
    var url = (parser.parse(allocator, "file://", null) catch out_of_memory(rt)) orelse unreachable;
    var escaped: ArrayList(u8) = .empty;
    defer escaped.deinit(allocator);
    for (path) |byte| {
        if (byte == '\\' and windows) {
            escaped.append(allocator, '/') catch out_of_memory(rt);
            continue;
        }
        switch (byte) {
            0, '\t', '\n', '\r', ' ', '"', '#', '%', '?', '[', ']', '^', '|', '~', '\\' => {
                parser.append_percent_byte(allocator, &escaped, byte) catch out_of_memory(rt);
            },
            else => escaped.append(allocator, byte) catch out_of_memory(rt),
        }
    }
    parser.set_pathname(allocator, &url, escaped.items) catch out_of_memory(rt);
    if (host) |name| {
        const is_set = parser.set_hostname(allocator, &url, name) catch out_of_memory(rt);
        if (!is_set) {
            url.deinit(allocator);
            _ = throw_coded(rt, "ERR_INVALID_URL", "Invalid URL", path) catch {};
            const thrown = rt.pending_exception;
            node_shared.define_data(rt, thrown, "base", node_shared.text_value(rt, name), attribute.default_data);
            return error.Thrown;
        }
    }
    return url;
}

//
// format(url, options): the URL written as a string, with the auth, fragment,
// search and unicode options node gives. A plain object is read for the parts a
// legacy URL object holds.
//
pub fn format_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const input = argument(call, 0);
    if (value_module.is_string(input)) {
        return input;
    }
    if (!value_module.is_object(input)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "urlObject");
        const expected = node_shared.text_value(rt, "object or string");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, input });
    }
    const allocator = allocator_of(rt);
    var url = try url_of_object(rt, input);
    defer url.deinit(allocator);
    var auth = true;
    var fragment = true;
    var search = true;
    var unicode = false;
    const options = argument(call, 1);
    if (value_module.is_object(options)) {
        auth = try option_flag(rt, options, "auth", true);
        fragment = try option_flag(rt, options, "fragment", true);
        search = try option_flag(rt, options, "search", true);
        unicode = try option_flag(rt, options, "unicode", false);
    }
    if (!auth) {
        allocator.free(url.username);
        url.username = allocator.dupe(u8, "") catch out_of_memory(rt);
        allocator.free(url.password);
        url.password = allocator.dupe(u8, "") catch out_of_memory(rt);
    }
    if (!search) {
        if (url.query) |query| {
            allocator.free(query);
            url.query = null;
        }
    }
    const text = parser.serialize(allocator, &url, !fragment) catch out_of_memory(rt);
    defer allocator.free(text);
    if (unicode and url.host != null) {
        const host = url.host.?;
        const decoded = idna.to_unicode(allocator, host) catch out_of_memory(rt);
        defer allocator.free(decoded);
        if (!std.mem.eql(u8, decoded, host)) {
            const replaced = replace_host_text(rt, text, host, decoded);
            defer allocator.free(replaced);
            return value_of_utf8(rt, replaced);
        }
    }
    const result = value_of_utf8(rt, text);
    assert(value_module.is_string(result));
    return result;
}

//
// Returns a boolean option of an options object, or the fallback when it is absent.
//
pub fn option_flag(rt: *Runtime, options: Value, name: []const u8, fallback: bool) Thrown!bool {
    assert(name.len > 0);
    const held = try node_shared.property(rt, options, name);
    if (held == undefined_value) {
        return fallback;
    }
    assert(held != value_module.empty_value);
    return conversions.to_boolean(held);
}

//
// Returns `text` with the first host occurrence replaced, owned by the caller.
//
pub fn replace_host_text(
    rt: *Runtime,
    text: []const u8,
    host: []const u8,
    replacement: []const u8,
) []u8 {
    assert(host.len > 0);
    const allocator = allocator_of(rt);
    const at = std.mem.indexOf(u8, text, host) orelse {
        return allocator.dupe(u8, text) catch out_of_memory(rt);
    };
    const result = std.mem.concat(
        allocator,
        u8,
        &.{ text[0..at], replacement, text[at + host.len ..] },
    ) catch out_of_memory(rt);
    assert(result.len == text.len - host.len + replacement.len);
    return result;
}

//
// Reads a URL from an object: a URL instance through its href, or a plain object
// through the legacy parts it holds, built into a URL the parser reads. Owned by
// the caller.
//
pub fn url_of_object(rt: *Runtime, input: Value) Thrown!parser.Url {
    assert(value_module.is_object(input));
    const allocator = allocator_of(rt);
    const href = node_shared.property(rt, input, "href") catch undefined_value;
    if (value_module.is_string(href)) {
        const text = utf8_of_string(rt, href);
        defer allocator.free(text);
        const parsed = parser.parse(allocator, text, null) catch out_of_memory(rt);
        if (parsed) |url| {
            return url;
        }
    }
    var text: ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    const protocol = try object_text_part(rt, input, "protocol");
    defer if (protocol) |held| allocator.free(held);
    if (protocol) |held| {
        text.appendSlice(allocator, held) catch out_of_memory(rt);
        if (!std.mem.endsWith(u8, held, ":")) {
            text.append(allocator, ':') catch out_of_memory(rt);
        }
    }
    const host = try object_text_part(rt, input, "host");
    defer if (host) |held| allocator.free(held);
    const hostname = try object_text_part(rt, input, "hostname");
    defer if (hostname) |held| allocator.free(held);
    if (host != null or hostname != null) {
        text.appendSlice(allocator, "//") catch out_of_memory(rt);
        const auth = try object_text_part(rt, input, "auth");
        defer if (auth) |held| allocator.free(held);
        if (auth) |held| {
            text.appendSlice(allocator, held) catch out_of_memory(rt);
            text.append(allocator, '@') catch out_of_memory(rt);
        }
        if (host) |held| {
            text.appendSlice(allocator, held) catch out_of_memory(rt);
        } else if (hostname) |held| {
            text.appendSlice(allocator, held) catch out_of_memory(rt);
            const port = try object_text_part(rt, input, "port");
            defer if (port) |held_port| allocator.free(held_port);
            if (port) |held_port| {
                if (held_port.len > 0) {
                    text.append(allocator, ':') catch out_of_memory(rt);
                    text.appendSlice(allocator, held_port) catch out_of_memory(rt);
                }
            }
        }
    }
    const pathname = try object_text_part(rt, input, "pathname");
    defer if (pathname) |held| allocator.free(held);
    if (pathname) |held| {
        text.appendSlice(allocator, held) catch out_of_memory(rt);
    }
    const search = try object_text_part(rt, input, "search");
    defer if (search) |held| allocator.free(held);
    if (search) |held| {
        if (held.len > 0 and held[0] != '?') {
            text.append(allocator, '?') catch out_of_memory(rt);
        }
        text.appendSlice(allocator, held) catch out_of_memory(rt);
    }
    const hash = try object_text_part(rt, input, "hash");
    defer if (hash) |held| allocator.free(held);
    if (hash) |held| {
        if (held.len > 0 and held[0] != '#') {
            text.append(allocator, '#') catch out_of_memory(rt);
        }
        text.appendSlice(allocator, held) catch out_of_memory(rt);
    }
    const parsed = parser.parse(allocator, text.items, null) catch out_of_memory(rt);
    if (parsed) |url| {
        assert(url.scheme.len > 0);
        return url;
    }
    return throw_invalid_url(rt, text.items);
}

//
// Returns one string part of a plain object, or null when it holds none. Owned by
// the caller.
//
pub fn object_text_part(rt: *Runtime, input: Value, name: []const u8) Thrown!?[]u8 {
    assert(name.len > 0);
    const held = try node_shared.property(rt, input, name);
    if (held == undefined_value or held == null_value) {
        return null;
    }
    const text = try text_argument(rt, held);
    assert(text.len <= std.math.maxInt(u32));
    return text;
}

//
// urlToHttpOptions(url): the options object node:http reads from a URL, on a null
// prototype, in node's order.
//
pub fn url_to_http_options_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const input = argument(call, 0);
    if (!value_module.is_object(input)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
        const name = node_shared.text_value(rt, "url");
        const expected = node_shared.text_value(rt, "object");
        return node_shared.throw_node_error(rt, constructor, &.{ name, expected, input });
    }
    const allocator = allocator_of(rt);
    var url = try url_of_object(rt, input);
    defer url.deinit(allocator);
    const made = object.create_object(rt, null_value);
    const protocol = std.mem.concat(allocator, u8, &.{ url.scheme, ":" }) catch out_of_memory(rt);
    defer allocator.free(protocol);
    node_modules.define_enumerable(rt, made, "protocol", value_of_utf8(rt, protocol));
    node_modules.define_enumerable(
        rt,
        made,
        "hostname",
        value_of_utf8(rt, url.host orelse ""),
    );
    const hash = try url_part_text(rt, &url, "hash");
    defer allocator.free(hash);
    node_modules.define_enumerable(rt, made, "hash", value_of_utf8(rt, hash));
    const search = try url_part_text(rt, &url, "search");
    defer allocator.free(search);
    node_modules.define_enumerable(rt, made, "search", value_of_utf8(rt, search));
    const pathname = parser.pathname_of(allocator, &url) catch out_of_memory(rt);
    defer allocator.free(pathname);
    node_modules.define_enumerable(rt, made, "pathname", value_of_utf8(rt, pathname));
    const path = std.mem.concat(allocator, u8, &.{ pathname, search }) catch out_of_memory(rt);
    defer allocator.free(path);
    node_modules.define_enumerable(rt, made, "path", value_of_utf8(rt, path));
    const href = parser.serialize(allocator, &url, false) catch out_of_memory(rt);
    defer allocator.free(href);
    node_modules.define_enumerable(rt, made, "href", value_of_utf8(rt, href));
    if (url.port) |port| {
        const number = value_module.from_number(@floatFromInt(port));
        node_modules.define_enumerable(rt, made, "port", number);
    }
    if (url.includes_credentials()) {
        const username = parser.percent_decode(allocator, url.username) catch out_of_memory(rt);
        defer allocator.free(username);
        const password = parser.percent_decode(allocator, url.password) catch out_of_memory(rt);
        defer allocator.free(password);
        const auth = std.mem.concat(
            allocator,
            u8,
            &.{ username, ":", password },
        ) catch out_of_memory(rt);
        defer allocator.free(auth);
        node_modules.define_enumerable(rt, made, "auth", value_of_utf8(rt, auth));
    }
    assert(value_module.is_object(made));
    return made;
}

//
// The component names of a URLPattern, in node's order.
//
pub const pattern_components = [_][]const u8{
    "protocol", "username", "password", "hostname", "port", "pathname", "search", "hash",
};

//
// Makes the URLPattern class: its prototype with the component getters in node's
// order, hasRegExpGroups, exec and test, and its Symbol.toStringTag.
//
pub fn create_pattern_class(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = object.create_object(rt, object_prototype);
    const constructor = node_shared.create_class(
        rt,
        pattern_constructor,
        "URLPattern",
        0,
        prototype,
        0,
        state,
    );
    const getters = [_]define.NativeBody{
        pattern_get_protocol, pattern_get_username, pattern_get_password, pattern_get_hostname,
        pattern_get_port,     pattern_get_pathname, pattern_get_search,   pattern_get_hash,
    };
    inline for (pattern_components, getters) |name, getter| {
        node_shared.define_accessor_on(rt, prototype, name, getter, null, state, true);
    }
    node_shared.define_accessor_on(
        rt,
        prototype,
        "hasRegExpGroups",
        pattern_get_has_regexp_groups,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, prototype, "exec", pattern_exec, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "test", pattern_test, 1, state, true, @src());
    node_shared.define_tag(rt, prototype, "URLPattern");
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Throws the TypeError node gives a URLPattern it cannot build.
//
pub fn throw_invalid_pattern(rt: *Runtime) Thrown {
    assert(@intFromPtr(rt.system_memory.platform) == @intFromPtr(&rt.platform));
    return throw_coded(rt, "ERR_INVALID_URL_PATTERN", "Failed to construct URLPattern", null);
}

//
// The URLPattern constructor: a pattern string with an optional base, or an object
// of component patterns with an optional baseURL, as node reads each.
//
pub fn pattern_constructor(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "URLPattern");
    const allocator = allocator_of(rt);
    var components: [8]?[]u8 = .{ null, null, null, null, null, null, null, null };
    defer for (components) |held| {
        if (held) |text| allocator.free(text);
    };
    var base_text: ?[]u8 = null;
    defer if (base_text) |text| allocator.free(text);
    const input = argument(call, 0);
    if (value_module.is_string(input)) {
        const text = utf8_of_string(rt, input);
        defer allocator.free(text);
        if (argument(call, 1) != undefined_value) {
            base_text = try text_argument(rt, argument(call, 1));
        }
        split_pattern_string(rt, text, &components);
    } else if (value_module.is_object(input)) {
        if (argument(call, 1) != undefined_value) {
            return throw_invalid_pattern(rt);
        }
        for (pattern_components, 0..) |name, index| {
            const held = try node_shared.property(rt, input, name);
            if (held != undefined_value) {
                components[index] = try text_argument(rt, held);
            }
        }
        const base = try node_shared.property(rt, input, "baseURL");
        if (base != undefined_value) {
            base_text = try text_argument(rt, base);
        }
    } else if (input == undefined_value) {
        if (argument(call, 1) != undefined_value) {
            return throw_invalid_pattern(rt);
        }
    } else {
        return throw_invalid_pattern(rt);
    }
    try fill_pattern_components(rt, &components, base_text);
    const held = try compile_pattern_components(rt, &components);
    const fallback = try node_shared.state_get(rt, state, "URLPattern");
    const fallback_prototype = try node_shared.property(rt, fallback, "prototype");
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback_prototype);
    const instance = object.create_object(rt, prototype);
    const map = try node_shared.state_get(rt, state, "patterns");
    _ = try node_shared.call_weak_map(rt, map, "set", &.{ instance, held });
    assert(value_module.is_object(instance));
    return instance;
}

//
// Splits a pattern string into its components: the protocol before its colon, the
// authority between slashes, then the pathname, search and hash. A part the string
// does not hold stays null for the base or the default to fill.
//
pub fn split_pattern_string(rt: *Runtime, text: []const u8, components: *[8]?[]u8) void {
    assert(text.len <= std.math.maxInt(u32));
    const allocator = allocator_of(rt);
    var rest = text;
    if (find_pattern_text(rest, "://")) |at| {
        components[0] = allocator.dupe(u8, rest[0..at]) catch out_of_memory(rt);
        rest = rest[at + 3 ..];
        const end = authority_end(rest);
        split_pattern_authority(rt, rest[0..end], components);
        rest = rest[end..];
    } else if (pattern_scheme_end(rest)) |at| {
        components[0] = allocator.dupe(u8, rest[0..at]) catch out_of_memory(rt);
        rest = rest[at + 1 ..];
        if (std.mem.startsWith(u8, rest, "//")) {
            rest = rest[2..];
            const end = authority_end(rest);
            split_pattern_authority(rt, rest[0..end], components);
            rest = rest[end..];
        }
    }
    var pathname = rest;
    if (find_pattern_byte(rest, '#')) |at| {
        components[7] = allocator.dupe(u8, rest[at + 1 ..]) catch out_of_memory(rt);
        pathname = rest[0..at];
    }
    if (find_pattern_byte(pathname, '?')) |at| {
        components[6] = allocator.dupe(u8, pathname[at + 1 ..]) catch out_of_memory(rt);
        pathname = pathname[0..at];
    }
    if (pathname.len > 0 or components[0] == null) {
        components[5] = allocator.dupe(u8, pathname) catch out_of_memory(rt);
    }
    assert(components[5] != null or components[0] != null);
}

//
// Returns where `needle` stands in a pattern string outside braces and escapes, or
// null.
//
pub fn find_pattern_text(text: []const u8, needle: []const u8) ?usize {
    assert(needle.len > 0);
    var index: usize = 0;
    var depth: u32 = 0;
    while (index + needle.len <= text.len) {
        const byte = text[index];
        if (byte == '\\') {
            index += 2;
            continue;
        }
        if (byte == '{') {
            depth += 1;
        }
        if (byte == '}' and depth > 0) {
            depth -= 1;
        }
        if (depth == 0 and std.mem.startsWith(u8, text[index..], needle)) {
            return index;
        }
        index += 1;
    }
    assert(depth <= text.len);
    return null;
}

//
// Returns where `byte` stands in a pattern string outside braces and escapes, or
// null.
//
pub fn find_pattern_byte(text: []const u8, byte: u8) ?usize {
    assert(byte != 0);
    var index: usize = 0;
    var depth: u32 = 0;
    while (index < text.len) {
        const held = text[index];
        if (held == '\\') {
            index += 2;
            continue;
        }
        if (held == '{') {
            depth += 1;
        }
        if (held == '}' and depth > 0) {
            depth -= 1;
        }
        if (depth == 0 and held == byte) {
            return index;
        }
        index += 1;
    }
    assert(depth <= text.len);
    return null;
}

//
// Returns where the scheme of a pattern string ends, at its colon, when the string
// starts with a scheme and the colon comes before any slash, question mark or
// number sign outside braces.
//
pub fn pattern_scheme_end(text: []const u8) ?usize {
    assert(text.len <= std.math.maxInt(u32));
    if (text.len == 0 or !parser.is_ascii_alpha(text[0])) {
        return null;
    }
    var index: usize = 1;
    while (index < text.len) {
        const byte = text[index];
        if (byte == ':') {
            return index;
        }
        if (!parser.is_ascii_alphanumeric(byte) and byte != '+' and byte != '-' and byte != '.') {
            return null;
        }
        index += 1;
    }
    assert(index == text.len);
    return null;
}

//
// Returns where an authority in a pattern string ends: at the first slash, question
// mark or number sign outside braces, or the end.
//
pub fn authority_end(text: []const u8) usize {
    assert(text.len <= std.math.maxInt(u32));
    var index: usize = 0;
    var depth: u32 = 0;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '\\') {
            index += 2;
            continue;
        }
        if (byte == '{') {
            depth += 1;
        }
        if (byte == '}' and depth > 0) {
            depth -= 1;
        }
        if (depth == 0 and (byte == '/' or byte == '?' or byte == '#')) {
            return index;
        }
        index += 1;
    }
    assert(index >= text.len or index + 1 == text.len);
    return text.len;
}

//
// Splits a pattern authority into username, hostname and port. The password stays
// null: a colon in the username part starts a named group, as node reads it, so a
// password pattern comes from the object form.
//
pub fn split_pattern_authority(rt: *Runtime, text: []const u8, components: *[8]?[]u8) void {
    assert(text.len <= std.math.maxInt(u32));
    const allocator = allocator_of(rt);
    var host_port = text;
    if (last_pattern_byte(text, '@')) |at| {
        components[1] = allocator.dupe(u8, text[0..at]) catch out_of_memory(rt);
        host_port = text[at + 1 ..];
    }
    if (host_port.len > 0 and host_port[0] == '[') {
        if (std.mem.indexOfScalar(u8, host_port, ']')) |at| {
            components[3] = allocator.dupe(u8, host_port[0 .. at + 1]) catch out_of_memory(rt);
            if (at + 2 <= host_port.len and host_port[at + 1] == ':') {
                components[4] = allocator.dupe(u8, host_port[at + 2 ..]) catch out_of_memory(rt);
            }
            return;
        }
    }
    if (last_pattern_byte(host_port, ':')) |at| {
        components[3] = allocator.dupe(u8, host_port[0..at]) catch out_of_memory(rt);
        components[4] = allocator.dupe(u8, host_port[at + 1 ..]) catch out_of_memory(rt);
    } else {
        components[3] = allocator.dupe(u8, host_port) catch out_of_memory(rt);
    }
    assert(components[3] != null);
}

//
// Returns where `byte` last stands in a pattern string outside braces and escapes,
// or null.
//
pub fn last_pattern_byte(text: []const u8, byte: u8) ?usize {
    assert(byte != 0);
    var found: ?usize = null;
    var index: usize = 0;
    var depth: u32 = 0;
    while (index < text.len) {
        const held = text[index];
        if (held == '\\') {
            index += 2;
            continue;
        }
        if (held == '{') {
            depth += 1;
        }
        if (held == '}' and depth > 0) {
            depth -= 1;
        }
        if (depth == 0 and held == byte) {
            found = index;
        }
        index += 1;
    }
    assert(found == null or found.? < text.len);
    return found;
}

//
// Fills the components a pattern does not hold from the base URL, resolves a
// relative pathname pattern against the base, and gives the rest the wildcard
// default, as node does. A base that does not parse fails the construction.
//
pub fn fill_pattern_components(
    rt: *Runtime,
    components: *[8]?[]u8,
    base_text: ?[]const u8,
) Thrown!void {
    assert(components.len == 8);
    const allocator = allocator_of(rt);
    if (base_text) |text| {
        var base = try parse_or_throw(rt, text, null);
        defer base.deinit(allocator);
        const pathname = parser.pathname_of(allocator, &base) catch out_of_memory(rt);
        defer allocator.free(pathname);
        if (components[5]) |held| {
            if (held.len > 0 and held[0] != '/' and !base.cannot_be_a_base()) {
                const slash = std.mem.lastIndexOfScalar(u8, pathname, '/') orelse 0;
                const directory = pathname[0 .. slash + 1];
                const joined = std.mem.concat(
                    allocator,
                    u8,
                    &.{ directory, held },
                ) catch out_of_memory(rt);
                allocator.free(held);
                components[5] = joined;
            }
        }
        const base_parts = [_]?[]const u8{
            base.scheme,
            base.username,
            base.password,
            base.host,
            null,
            pathname,
            base.query,
            base.fragment,
        };
        for (base_parts, 0..) |part, index| {
            if (components[index] == null) {
                if (index == 4) {
                    if (base.port) |port| {
                        components[index] = std.fmt.allocPrint(
                            allocator,
                            "{d}",
                            .{port},
                        ) catch out_of_memory(rt);
                    } else {
                        components[index] = allocator.dupe(u8, "") catch out_of_memory(rt);
                    }
                } else if (part) |held| {
                    components[index] = allocator.dupe(u8, held) catch out_of_memory(rt);
                }
            }
        }
    }
    for (components) |*held| {
        if (held.* == null) {
            held.* = allocator.dupe(u8, "*") catch out_of_memory(rt);
        }
    }
    // A search or hash pattern drops its leading mark, as node reads it.
    if (components[6].?.len > 0 and components[6].?[0] == '?') {
        const rest = allocator.dupe(u8, components[6].?[1..]) catch out_of_memory(rt);
        allocator.free(components[6].?);
        components[6] = rest;
    }
    if (components[7].?.len > 0 and components[7].?[0] == '#') {
        const rest = allocator.dupe(u8, components[7].?[1..]) catch out_of_memory(rt);
        allocator.free(components[7].?);
        components[7] = rest;
    }
    // A fixed hostname goes through domain to ASCII, as node canonicalises it.
    const hostname = components[3].?;
    if (is_fixed_pattern_text(hostname)) {
        const ascii = parser.canonical_hostname(allocator, "https://dummy.test", hostname) catch out_of_memory(rt);
        if (ascii) |text| {
            allocator.free(hostname);
            components[3] = text;
        }
    }
    assert(components[0] != null);
}

//
// Returns whether a pattern holds fixed text only, with no group, wildcard or
// escape in it.
//
pub fn is_fixed_pattern_text(text: []const u8) bool {
    assert(text.len <= std.math.maxInt(u32));
    for (text) |byte| {
        if (byte == '*' or byte == ':' or byte == '{' or byte == '}' or byte == '(' or
            byte == ')' or byte == '\\' or byte == '?' or byte == '+')
        {
            return false;
        }
    }
    assert(text.len >= 0);
    return true;
}

//
// Compiles each component pattern and stores the pattern strings, the compiled
// regular expressions and their group names in a state object, refusing a pattern
// that does not compile with node's error.
//
pub fn compile_pattern_components(rt: *Runtime, components: *[8]?[]u8) Thrown!Value {
    assert(components.len == 8);
    const allocator = allocator_of(rt);
    const held = node_shared.make_state(rt);
    var has_regexp = false;
    const kinds = [_]pattern.Component{
        .protocol, .username, .password, .hostname, .port, .pathname, .search, .hash,
    };
    for (pattern_components, kinds, 0..) |name, kind, index| {
        const text = components[index].?;
        var compile_text = text;
        // A port pattern naming the protocol's default port matches the empty port.
        if (kind == .port and is_fixed_pattern_text(components[0].?)) {
            if (parser.default_port(components[0].?)) |port| {
                var buffer: [8]u8 = undefined;
                const port_text = std.fmt.bufPrint(&buffer, "{d}", .{port}) catch unreachable;
                if (std.mem.eql(u8, text, port_text)) {
                    compile_text = "";
                }
            }
        }
        var compiled = (pattern.compile_component(allocator, kind, compile_text) catch {
            out_of_memory(rt);
        }) orelse return throw_invalid_pattern(rt);
        defer compiled.deinit(allocator);
        if (compiled.has_regexp_groups) {
            has_regexp = true;
        }
        node_shared.state_set(rt, held, name, value_of_utf8(rt, text));
        const regex = try make_regexp(rt, compiled.regex_source);
        const regex_name = std.mem.concat(
            allocator,
            u8,
            &.{ name, "Regex" },
        ) catch out_of_memory(rt);
        defer allocator.free(regex_name);
        node_shared.state_set(rt, held, regex_name, regex);
        const groups = node_shared.make_array(rt);
        for (compiled.group_names) |group| {
            _ = try node_shared.array_push(rt, groups, value_of_utf8(rt, group));
        }
        const groups_name = std.mem.concat(
            allocator,
            u8,
            &.{ name, "Groups" },
        ) catch out_of_memory(rt);
        defer allocator.free(groups_name);
        node_shared.state_set(rt, held, groups_name, groups);
    }
    node_shared.state_set(
        rt,
        held,
        "hasRegExpGroups",
        if (has_regexp) value_module.true_value else value_module.false_value,
    );
    assert(value_module.is_object(held));
    return held;
}

//
// Makes a RegExp from a source text, through the global constructor.
//
pub fn make_regexp(rt: *Runtime, source: []const u8) Thrown!Value {
    assert(source.len > 0);
    const global = runtime_state.intrinsic(rt, .global_object);
    const constructor = try node_shared.property(rt, global, "RegExp");
    const made = try function.construct(
        rt,
        constructor,
        &.{value_of_utf8(rt, source)},
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the state object of the URLPattern instance `this`, or throws the
// receiver error node gives.
//
pub fn pattern_instance_state(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(this)) {
        return throw_invalid_receiver(rt, "URLPattern");
    }
    const map = try node_shared.state_get(rt, state, "patterns");
    const held = try node_shared.call_weak_map(rt, map, "get", &.{this});
    if (held == undefined_value) {
        return throw_invalid_receiver(rt, "URLPattern");
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns one component pattern string of the instance a getter reads.
//
pub fn pattern_part(rt: *Runtime, call: *const NativeCall, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const state = node_shared.state_of(call);
    const held = try pattern_instance_state(rt, state, call.this);
    const text = try node_shared.state_get(rt, held, name);
    assert(value_module.is_string(text));
    return text;
}

//
// The protocol getter.
//
pub fn pattern_get_protocol(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "protocol");
}

//
// The username getter.
//
pub fn pattern_get_username(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "username");
}

//
// The password getter.
//
pub fn pattern_get_password(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "password");
}

//
// The hostname getter.
//
pub fn pattern_get_hostname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "hostname");
}

//
// The port getter.
//
pub fn pattern_get_port(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "port");
}

//
// The pathname getter.
//
pub fn pattern_get_pathname(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "pathname");
}

//
// The search getter.
//
pub fn pattern_get_search(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "search");
}

//
// The hash getter.
//
pub fn pattern_get_hash(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return pattern_part(rt, call, "hash");
}

//
// The hasRegExpGroups getter.
//
pub fn pattern_get_has_regexp_groups(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try pattern_instance_state(rt, state, call.this);
    const flag = try node_shared.state_get(rt, held, "hasRegExpGroups");
    assert(flag == value_module.true_value or flag == value_module.false_value);
    return flag;
}

//
// Reads the input a test or exec call matches: a URL string with an optional base,
// or an object of component values. Returns the component texts and the inputs
// array node puts in the result, or null when the input does not parse.
//
pub fn pattern_input(
    rt: *Runtime,
    call: *const NativeCall,
) Thrown!?struct { parts: [8][]u8, inputs: Value } {
    assert(call.arguments.len <= 2 or call.arguments.len > 2);
    const allocator = allocator_of(rt);
    const input = argument(call, 0);
    const inputs = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, inputs, input);
    if (value_module.is_object(input) and !value_module.is_string(input)) {
        const href = node_shared.property(rt, input, "href") catch undefined_value;
        if (!value_module.is_string(href)) {
            var parts: [8][]u8 = undefined;
            for (pattern_components, 0..) |name, index| {
                const held = try node_shared.property(rt, input, name);
                if (held == undefined_value) {
                    parts[index] = allocator.dupe(u8, "") catch out_of_memory(rt);
                } else {
                    parts[index] = try text_argument(rt, held);
                }
            }
            if (parts[6].len > 0 and parts[6][0] == '?') {
                const rest = allocator.dupe(u8, parts[6][1..]) catch out_of_memory(rt);
                allocator.free(parts[6]);
                parts[6] = rest;
            }
            if (parts[7].len > 0 and parts[7][0] == '#') {
                const rest = allocator.dupe(u8, parts[7][1..]) catch out_of_memory(rt);
                allocator.free(parts[7]);
                parts[7] = rest;
            }
            return .{ .parts = parts, .inputs = inputs };
        }
    }
    const text = try text_argument(rt, input);
    defer allocator.free(text);
    var base_text: ?[]u8 = null;
    defer if (base_text) |held| allocator.free(held);
    if (argument(call, 1) != undefined_value) {
        base_text = try text_argument(rt, argument(call, 1));
        _ = try node_shared.array_push(rt, inputs, argument(call, 1));
    }
    var base: ?parser.Url = null;
    if (base_text) |held| {
        base = parser.parse(allocator, held, null) catch out_of_memory(rt);
        if (base == null) {
            return null;
        }
    }
    defer if (base) |*held| held.deinit(allocator);
    const base_pointer: ?*const parser.Url = if (base) |*held| held else null;
    const parsed = parser.parse(allocator, text, base_pointer) catch out_of_memory(rt);
    if (parsed == null) {
        return null;
    }
    var url = parsed.?;
    defer url.deinit(allocator);
    const pathname = parser.pathname_of(allocator, &url) catch out_of_memory(rt);
    defer allocator.free(pathname);
    const port_text = if (url.port) |port|
        std.fmt.allocPrint(allocator, "{d}", .{port}) catch out_of_memory(rt)
    else
        allocator.dupe(u8, "") catch out_of_memory(rt);
    defer allocator.free(port_text);
    const texts = [_][]const u8{
        url.scheme,
        url.username,
        url.password,
        url.host orelse "",
        port_text,
        pathname,
        url.query orelse "",
        url.fragment orelse "",
    };
    var parts: [8][]u8 = undefined;
    for (texts, 0..) |held, index| {
        parts[index] = allocator.dupe(u8, held) catch out_of_memory(rt);
    }
    assert(parts[0].len > 0);
    return .{ .parts = parts, .inputs = inputs };
}

//
// test(input, base): whether the input matches every component pattern.
//
pub fn pattern_test(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try pattern_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const input = (try pattern_input(rt, call)) orelse return value_module.false_value;
    defer for (input.parts) |part| allocator.free(part);
    for (pattern_components, 0..) |name, index| {
        const regex_name = std.mem.concat(
            allocator,
            u8,
            &.{ name, "Regex" },
        ) catch out_of_memory(rt);
        defer allocator.free(regex_name);
        const regex = try node_shared.state_get(rt, held, regex_name);
        const exec = try node_shared.property(rt, regex, "exec");
        const matched = try function.call(
            rt,
            exec,
            regex,
            &.{value_of_utf8(rt, input.parts[index])},
        );
        if (matched == null_value) {
            return value_module.false_value;
        }
    }
    assert(input.parts.len == 8);
    return value_module.true_value;
}

//
// exec(input, base): the match result node gives, with each component's groups and
// input, or null when the input does not match.
//
pub fn pattern_exec(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try pattern_instance_state(rt, state, call.this);
    const allocator = allocator_of(rt);
    const input = (try pattern_input(rt, call)) orelse return null_value;
    defer for (input.parts) |part| allocator.free(part);
    const result = object.create_plain_object(rt);
    for (pattern_components, 0..) |name, index| {
        const regex_name = std.mem.concat(
            allocator,
            u8,
            &.{ name, "Regex" },
        ) catch out_of_memory(rt);
        defer allocator.free(regex_name);
        const regex = try node_shared.state_get(rt, held, regex_name);
        const exec = try node_shared.property(rt, regex, "exec");
        const matched = try function.call(
            rt,
            exec,
            regex,
            &.{value_of_utf8(rt, input.parts[index])},
        );
        if (matched == null_value) {
            return null_value;
        }
        const groups_name = std.mem.concat(
            allocator,
            u8,
            &.{ name, "Groups" },
        ) catch out_of_memory(rt);
        defer allocator.free(groups_name);
        const group_names = try node_shared.state_get(rt, held, groups_name);
        const groups = object.create_object(rt, null_value);
        const count = try node_shared.array_length(rt, group_names);
        var at: u64 = 0;
        while (at < count) : (at += 1) {
            const group_name = try node_shared.array_at(rt, group_names, at);
            const group_value = try node_shared.array_at(rt, matched, at + 1);
            if (group_value != undefined_value) {
                const group_text = utf8_of_string(rt, group_name);
                defer allocator.free(group_text);
                const key = define.key_of(rt, group_text);
                try object.set_property(rt, groups, key, group_value);
            }
        }
        const component_result = object.create_plain_object(rt);
        node_modules.define_enumerable(rt, component_result, "groups", groups);
        node_modules.define_enumerable(
            rt,
            component_result,
            "input",
            value_of_utf8(rt, input.parts[index]),
        );
        node_modules.define_enumerable(rt, result, name, component_result);
    }
    node_modules.define_enumerable(rt, result, "inputs", input.inputs);
    assert(value_module.is_object(result));
    return result;
}

test {
    _ = @import("node-url.test.zig");
}

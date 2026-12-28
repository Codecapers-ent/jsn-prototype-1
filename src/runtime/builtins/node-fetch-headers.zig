//
// undici's lib/web/fetch/headers.js, as node v26.15.0 bundles it: the HeadersList each
// Headers, Request and Response holds, and the Headers class over it. A HeadersList is a
// plain object here with undici's fields, headersMap (a Map from the lowercase name to
// { name, value }), cookies (null or the Set-Cookie values) and sortedMap (null or the
// sorted and combined pairs), so the other fetch files read and change it as undici's do.
// A Headers instance keeps its guard and list in a WeakMap only this file reaches, as
// undici keeps them in private fields. The iterator mixin of lib/web/fetch/util.js, which
// Headers and FormData share, is here too. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const generator = @import("../generator.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol_builtins = @import("symbol.zig");
const value_module = @import("../value.zig");
const webidl = @import("node-webidl.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const MessageText = errors.MessageText;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// isHTTPWhiteSpaceCharCode: LF, CR, tab or space.
//
pub fn is_http_whitespace(unit: u16) bool {
    return unit == 0x0a or unit == 0x0d or unit == 0x09 or unit == 0x20;
}

//
// headerValueNormalize: the value without leading and trailing HTTP whitespace.
//
pub fn header_value_normalize(rt: *Runtime, value: Value) Value {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    var start: usize = 0;
    var end: usize = length;
    while (end > start and is_http_whitespace(string.unit_at(units, end - 1))) end -= 1;
    while (end > start and is_http_whitespace(string.unit_at(units, start))) start += 1;
    if (start == 0 and end == length) {
        return value;
    }
    return string.substring(rt, value, @intCast(start), @intCast(end));
}

//
// The token characters of core/util.js's validTokenChars: RFC 9110's tchar.
//
pub fn is_token_unit(unit: u16) bool {
    if (unit >= 0x80) return false;
    const c: u8 = @intCast(unit);
    if (std.ascii.isAlphanumeric(c)) return true;
    return switch (c) {
        '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => true,
        else => false,
    };
}

//
// isValidHTTPToken, which fetch's isValidHeaderName is: a non-empty run of token
// characters.
//
pub fn is_valid_header_name(rt: *Runtime, name: Value) bool {
    const units = string.units_of(rt, name);
    const length = string.units_length(units);
    if (length == 0) return false;
    var index: usize = 0;
    while (index < length) : (index += 1) {
        if (!is_token_unit(string.unit_at(units, index))) return false;
    }
    return true;
}

//
// fetch's isValidHeaderValue: no leading or trailing tab or space, and no LF, CR or NUL.
//
pub fn is_valid_header_value(rt: *Runtime, value: Value) bool {
    const units = string.units_of(rt, value);
    const length = string.units_length(units);
    if (length > 0) {
        const first = string.unit_at(units, 0);
        const last = string.unit_at(units, length - 1);
        if (first == '\t' or first == ' ' or last == '\t' or last == ' ') return false;
    }
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        if (unit == '\n' or unit == '\r' or unit == 0) return false;
    }
    return true;
}

//
// String.prototype.toLowerCase on a value.
//
pub fn lower(rt: *Runtime, text: Value) Thrown!Value {
    return node_shared.call_method(rt, text, "toLowerCase", &.{});
}

//
// new HeadersList(): an empty list.
//
pub fn make_list(rt: *Runtime) Thrown!Value {
    const list = object.create_plain_object(rt);
    try node_shared.set_property(rt, list, "cookies", null_value);
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    try node_shared.set_property(rt, list, "headersMap", try node_shared.make_map(rt));
    return list;
}

//
// new HeadersList(init) for another HeadersList: a copy of its map, its sorted map and its
// cookies.
//
pub fn copy_list(rt: *Runtime, init: Value) Thrown!Value {
    const list = object.create_plain_object(rt);
    const cookies = try node_shared.property(rt, init, "cookies");
    try node_shared.set_property(rt, list, "cookies", if (cookies == null_value) null_value else try node_shared.array_copy(rt, cookies));
    try node_shared.set_property(rt, list, "sortedMap", try node_shared.property(rt, init, "sortedMap"));
    const map_constructor = try node_shared.read_global(rt, "Map");
    const copied = try function.construct(rt, map_constructor, &.{try node_shared.property(rt, init, "headersMap")}, map_constructor);
    try node_shared.set_property(rt, list, "headersMap", copied);
    return list;
}

//
// new HeadersList(init): a copy of another HeadersList, or a list whose map is new
// Map(init) for anything else, such as an array of [name, entry] pairs. jsn's header lists
// are plain objects, so a HeadersList is told by its headersMap.
//
pub fn construct_list(rt: *Runtime, init: Value) Thrown!Value {
    if (value_module.is_object(init) and try object.has_property(rt, init, define.key_of(rt, "headersMap"))) {
        return copy_list(rt, init);
    }
    const list = object.create_plain_object(rt);
    try node_shared.set_property(rt, list, "cookies", null_value);
    const map_constructor = try node_shared.read_global(rt, "Map");
    try node_shared.set_property(rt, list, "headersMap", try function.construct(rt, map_constructor, &.{init}, map_constructor));
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    return list;
}

//
// The list's headersMap.
//
pub fn map_of(rt: *Runtime, list: Value) Thrown!Value {
    return node_shared.property(rt, list, "headersMap");
}

//
// HeadersList.prototype.contains.
//
pub fn list_contains(rt: *Runtime, list: Value, name: Value, is_lower_case: bool) Thrown!bool {
    const key = if (is_lower_case) name else try lower(rt, name);
    return conversions.to_boolean(try node_shared.call_map(rt, try map_of(rt, list), "has", &.{key}));
}

//
// HeadersList.prototype.clear.
//
pub fn list_clear(rt: *Runtime, list: Value) Thrown!void {
    _ = try node_shared.call_map(rt, try map_of(rt, list), "clear", &.{});
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    try node_shared.set_property(rt, list, "cookies", null_value);
}

//
// A { name, value } entry of the map.
//
pub fn make_entry(rt: *Runtime, name: Value, value: Value) Thrown!Value {
    const entry = object.create_plain_object(rt);
    try node_shared.set_property(rt, entry, "name", name);
    try node_shared.set_property(rt, entry, "value", value);
    return entry;
}

//
// HeadersList.prototype.append: a second value joins the first with ", ", or "; " for
// cookie, and a Set-Cookie value is kept in cookies too.
//
pub fn list_append(rt: *Runtime, list: Value, name: Value, value: Value, is_lower_case: bool) Thrown!void {
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    const lowercase = if (is_lower_case) name else try lower(rt, name);
    const map = try map_of(rt, list);
    const exists = try node_shared.call_map(rt, map, "get", &.{lowercase});
    if (value_module.is_object(exists)) {
        const delimiter = if (string.equals_latin1(rt, lowercase, "cookie")) "; " else ", ";
        const old = try node_shared.property(rt, exists, "value");
        const joined = try string.concat(rt, try string.concat(rt, old, node_shared.text_value(rt, delimiter)), value);
        _ = try node_shared.call_map(rt, map, "set", &.{ lowercase, try make_entry(rt, try node_shared.property(rt, exists, "name"), joined) });
    } else {
        _ = try node_shared.call_map(rt, map, "set", &.{ lowercase, try make_entry(rt, name, value) });
    }
    if (string.equals_latin1(rt, lowercase, "set-cookie")) {
        var cookies = try node_shared.property(rt, list, "cookies");
        if (cookies == null_value or cookies == undefined_value) {
            cookies = node_shared.make_array(rt);
            try node_shared.set_property(rt, list, "cookies", cookies);
        }
        _ = try node_shared.array_push(rt, cookies, value);
    }
}

//
// HeadersList.prototype.set.
//
pub fn list_set(rt: *Runtime, list: Value, name: Value, value: Value, is_lower_case: bool) Thrown!void {
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    const lowercase = if (is_lower_case) name else try lower(rt, name);
    if (string.equals_latin1(rt, lowercase, "set-cookie")) {
        const cookies = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, cookies, value);
        try node_shared.set_property(rt, list, "cookies", cookies);
    }
    _ = try node_shared.call_map(rt, try map_of(rt, list), "set", &.{ lowercase, try make_entry(rt, name, value) });
}

//
// HeadersList.prototype.delete.
//
pub fn list_delete(rt: *Runtime, list: Value, name: Value, is_lower_case: bool) Thrown!void {
    try node_shared.set_property(rt, list, "sortedMap", null_value);
    const lowercase = if (is_lower_case) name else try lower(rt, name);
    if (string.equals_latin1(rt, lowercase, "set-cookie")) {
        try node_shared.set_property(rt, list, "cookies", null_value);
    }
    _ = try node_shared.call_map(rt, try map_of(rt, list), "delete", &.{lowercase});
}

//
// HeadersList.prototype.get: the combined value or null.
//
pub fn list_get(rt: *Runtime, list: Value, name: Value, is_lower_case: bool) Thrown!Value {
    const lowercase = if (is_lower_case) name else try lower(rt, name);
    const entry = try node_shared.call_map(rt, try map_of(rt, list), "get", &.{lowercase});
    if (!value_module.is_object(entry)) {
        return null_value;
    }
    const value = try node_shared.property(rt, entry, "value");
    if (value == undefined_value or value == null_value) {
        return null_value;
    }
    return value;
}

//
// list_get with a Latin-1 lowercase name.
//
pub fn list_get_text(rt: *Runtime, list: Value, name: []const u8) Thrown!Value {
    return list_get(rt, list, node_shared.text_value(rt, name), true);
}

//
// The pairs of a Map's entries, as an array of [key, value] arrays.
//
pub fn map_entries(rt: *Runtime, map: Value) Thrown!Value {
    const array_constructor = try node_shared.read_global(rt, "Array");
    const entries = try node_shared.call_map(rt, map, "entries", &.{});
    return node_shared.call_method(rt, array_constructor, "from", &.{entries});
}

//
// HeadersList.prototype.entries: a plain object of the original names to their values.
//
pub fn list_entries_object(rt: *Runtime, list: Value) Thrown!Value {
    const headers = object.create_plain_object(rt);
    const pairs = try map_entries(rt, try map_of(rt, list));
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const entry = try node_shared.array_at(rt, try node_shared.array_at(rt, pairs, index), 1);
        const name = try node_shared.property(rt, entry, "name");
        const value = try node_shared.property(rt, entry, "value");
        // core/util.js's setHeader defines __proto__ as a data property.
        if (string.equals_latin1(rt, name, "__proto__")) {
            const descriptor = object.data_descriptor(value, attribute.writable | attribute.enumerable | attribute.configurable);
            try object.define_property_or_throw(rt, headers, try conversions.to_property_key(rt, name), &descriptor);
        } else {
            try object.set_property(rt, headers, try conversions.to_property_key(rt, name), value);
        }
    }
    return headers;
}

//
// HeadersList.prototype.entriesList: [name, value] pairs with the original names, and one
// pair for each Set-Cookie value.
//
pub fn list_entries_list(rt: *Runtime, list: Value) Thrown!Value {
    const headers = node_shared.make_array(rt);
    const pairs = try map_entries(rt, try map_of(rt, list));
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, pairs, index);
        const lower_name = try node_shared.array_at(rt, pair, 0);
        const entry = try node_shared.array_at(rt, pair, 1);
        const name = try node_shared.property(rt, entry, "name");
        if (string.equals_latin1(rt, lower_name, "set-cookie")) {
            const cookies = try node_shared.property(rt, list, "cookies");
            const cookie_count = try node_shared.array_length(rt, cookies);
            var cookie: u64 = 0;
            while (cookie < cookie_count) : (cookie += 1) {
                _ = try node_shared.array_push(rt, headers, try pair_of(rt, name, try node_shared.array_at(rt, cookies, cookie)));
            }
        } else {
            _ = try node_shared.array_push(rt, headers, try pair_of(rt, name, try node_shared.property(rt, entry, "value")));
        }
    }
    return headers;
}

//
// A two-element array.
//
pub fn pair_of(rt: *Runtime, first: Value, second: Value) Thrown!Value {
    const pair = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, pair, first);
    _ = try node_shared.array_push(rt, pair, second);
    return pair;
}

//
// HeadersList.prototype[Symbol.iterator]'s pairs: the lowercase names and their values.
//
pub fn list_lower_pairs(rt: *Runtime, list: Value) Thrown!Value {
    const result = node_shared.make_array(rt);
    const pairs = try map_entries(rt, try map_of(rt, list));
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, pairs, index);
        const entry = try node_shared.array_at(rt, pair, 1);
        _ = try node_shared.array_push(rt, result, try pair_of(rt, try node_shared.array_at(rt, pair, 0), try node_shared.property(rt, entry, "value")));
    }
    return result;
}

//
// HeadersList.prototype.toSortedArray: the lowercase names and their values, sorted by
// name. undici's binary insertion sort and its Array.prototype.sort fallback give the same
// order, a stable sort by code unit order, which this is.
//
pub fn list_to_sorted_array(rt: *Runtime, list: Value) Thrown!Value {
    const pairs = try list_lower_pairs(rt, list);
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 1;
    while (index < count) : (index += 1) {
        const current = try node_shared.array_at(rt, pairs, index);
        const current_name = try node_shared.array_at(rt, current, 0);
        var position = index;
        while (position > 0) {
            const before = try node_shared.array_at(rt, pairs, position - 1);
            if (string.compare(rt, try node_shared.array_at(rt, before, 0), current_name) != .gt) {
                break;
            }
            try node_shared.array_set(rt, pairs, position, before);
            position -= 1;
        }
        try node_shared.array_set(rt, pairs, position, current);
    }
    return pairs;
}

//
// headersListSortAndCombine: the sorted pairs, with one pair for each Set-Cookie value,
// cached in the list's sortedMap.
//
pub fn sort_and_combine(rt: *Runtime, list: Value) Thrown!Value {
    const cached = try node_shared.property(rt, list, "sortedMap");
    if (cached != null_value and cached != undefined_value) {
        return cached;
    }
    const names = try list_to_sorted_array(rt, list);
    const cookies = try node_shared.property(rt, list, "cookies");
    if (cookies == null_value or cookies == undefined_value or try node_shared.array_length(rt, cookies) == 1) {
        try node_shared.set_property(rt, list, "sortedMap", names);
        return names;
    }
    const headers = node_shared.make_array(rt);
    const count = try node_shared.array_length(rt, names);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, names, index);
        const name = try node_shared.array_at(rt, pair, 0);
        if (string.equals_latin1(rt, name, "set-cookie")) {
            const cookie_count = try node_shared.array_length(rt, cookies);
            var cookie: u64 = 0;
            while (cookie < cookie_count) : (cookie += 1) {
                _ = try node_shared.array_push(rt, headers, try pair_of(rt, name, try node_shared.array_at(rt, cookies, cookie)));
            }
        } else {
            _ = try node_shared.array_push(rt, headers, try pair_of(rt, name, try node_shared.array_at(rt, pair, 1)));
        }
    }
    try node_shared.set_property(rt, list, "sortedMap", headers);
    return headers;
}

//
// The state a Headers instance holds: { guard, list }, or undefined for a value that is
// not a Headers.
//
pub fn record_of(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    if (!value_module.is_object(target)) {
        return undefined_value;
    }
    const map = try node_shared.state_get(rt, state, "headers");
    return node_shared.call_weak_map(rt, map, "get", &.{target});
}

//
// webidl.is.Headers.
//
pub fn is_headers(rt: *Runtime, state: Value, target: Value) Thrown!bool {
    return value_module.is_object(try record_of(rt, state, target));
}

//
// webidl.brandCheck(this, webidl.is.Headers), returning the instance's record.
//
pub fn brand_check(rt: *Runtime, state: Value, target: Value) Thrown!Value {
    const held = try record_of(rt, state, target);
    if (!value_module.is_object(held)) {
        return webidl.throw_illegal_invocation(rt);
    }
    return held;
}

//
// getHeadersGuard.
//
pub fn get_guard(rt: *Runtime, state: Value, headers: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, headers), "guard");
}

//
// setHeadersGuard.
//
pub fn set_guard(rt: *Runtime, state: Value, headers: Value, guard: []const u8) Thrown!void {
    try node_shared.set_property(rt, try brand_check(rt, state, headers), "guard", node_shared.text_value(rt, guard));
}

//
// getHeadersList.
//
pub fn get_list(rt: *Runtime, state: Value, headers: Value) Thrown!Value {
    return node_shared.property(rt, try brand_check(rt, state, headers), "list");
}

//
// setHeadersList.
//
pub fn set_list(rt: *Runtime, state: Value, headers: Value, list: Value) Thrown!void {
    try node_shared.set_property(rt, try brand_check(rt, state, headers), "list", list);
}

//
// new Headers(kConstruct): an instance with no guard or list yet, as Request and Response
// make one before they set its list and guard.
//
pub fn construct_empty(rt: *Runtime, state: Value) Thrown!Value {
    const class = try node_shared.state_get(rt, state, "Headers");
    const prototype = try node_shared.property(rt, class, "prototype");
    const instance = object.create_object(rt, prototype);
    try mark_uncloneable(rt, instance);
    const held = object.create_plain_object(rt);
    try node_shared.set_property(rt, held, "guard", undefined_value);
    try node_shared.set_property(rt, held, "list", undefined_value);
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "headers"), "set", &.{ instance, held });
    return instance;
}

//
// webidl.util.markAsUncloneable, worker_threads' markAsUncloneable.
//
pub fn mark_uncloneable(rt: *Runtime, target: Value) Thrown!void {
    _ = try node_shared.call_marked(rt, .uncloneable, "add", target);
}

//
// appendHeader: normalizes the value, checks the name and value, refuses an immutable
// guard and appends.
//
pub fn append_header(rt: *Runtime, state: Value, headers: Value, name: Value, given: Value) Thrown!void {
    const value = header_value_normalize(rt, given);
    if (!is_valid_header_name(rt, name)) {
        return webidl.invalid_argument(rt, "Headers.append", name, "header name");
    } else if (!is_valid_header_value(rt, value)) {
        return webidl.invalid_argument(rt, "Headers.append", value, "header value");
    }
    const held = try brand_check(rt, state, headers);
    if (string.equals_latin1(rt, try node_shared.property(rt, held, "guard"), "immutable")) {
        return errors.throw_type_error(rt, "immutable");
    }
    try list_append(rt, try node_shared.property(rt, held, "list"), name, value, false);
}

//
// fill: appends each pair of a sequence, or each key and value of a record.
//
pub fn fill(rt: *Runtime, state: Value, headers: Value, init: Value) Thrown!void {
    const array_constructor = try node_shared.read_global(rt, "Array");
    if (conversions.to_boolean(try node_shared.call_method(rt, array_constructor, "isArray", &.{init}))) {
        const count = try node_shared.array_length(rt, init);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const header = try node_shared.array_at(rt, init, index);
            const length = try node_shared.property(rt, header, "length");
            if (!(value_module.is_number(length) and value_module.to_number_unchecked(length) == 2)) {
                var message: MessageText = .empty;
                defer message.deinit(runtime_state.system_allocator(rt));
                webidl.add(rt, &message, "expected name/value pair to be length 2, found ");
                webidl.add_string(rt, &message, try conversions.to_string(rt, length));
                webidl.add(rt, &message, ".");
                return webidl.exception(rt, "Headers constructor", &message);
            }
            try append_header(rt, state, headers, try node_shared.array_at(rt, header, 0), try node_shared.array_at(rt, header, 1));
        }
        return;
    }
    if (value_module.is_object(init)) {
        const object_constructor = try node_shared.read_global(rt, "Object");
        const keys = try node_shared.call_method(rt, object_constructor, "keys", &.{init});
        const count = try node_shared.array_length(rt, keys);
        var index: u64 = 0;
        while (index < count) : (index += 1) {
            const key = try node_shared.array_at(rt, keys, index);
            try append_header(rt, state, headers, key, try object.get_property(rt, init, try conversions.to_property_key(rt, key)));
        }
        return;
    }
    return webidl.conversion_failed(rt, "Headers constructor", "Argument 1", &.{ "sequence<sequence<ByteString>>", "record<ByteString, ByteString>" });
}

//
// webidl.converters.HeadersInit: a Headers object gives its entriesList, an iterable a
// sequence of sequences of ByteStrings, and any other object a record of ByteStrings.
//
pub fn convert_headers_init(rt: *Runtime, state: Value, value: Value) Thrown!Value {
    if (value_module.is_object(value)) {
        const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
        const iterator = try object.get_property(rt, value, iterator_key);
        const types = try webidl.node_utilities_types(rt, state);
        const is_proxy = conversions.to_boolean(try node_shared.call_method(rt, types, "isProxy", &.{value}));
        const entries = try node_shared.state_get(rt, state, "Headers.prototype.entries");
        if (!is_proxy and iterator == entries) {
            const held = try record_of(rt, state, value);
            if (value_module.is_object(held)) {
                const list = try node_shared.property(rt, held, "list");
                if (value_module.is_object(list)) {
                    return list_entries_list(rt, list);
                }
            }
        }
        if (node_shared.is_function_value(rt, iterator)) {
            return webidl.sequence(rt, value, "Headers constructor", "init", iterator, webidl.byte_string_sequence);
        }
        return webidl.record(rt, state, value, "Headers constructor", "init", webidl.byte_string_converter, webidl.byte_string_converter);
    }
    return webidl.conversion_failed(rt, "Headers constructor", "Argument 1", &.{ "sequence<sequence<ByteString>>", "record<ByteString, ByteString>" });
}

//
// Defines the Headers class and its iterator, and stores both in the state.
//
pub fn create_headers_class(rt: *Runtime, state: Value) Thrown!Value {
    node_shared.state_set(rt, state, "headers", try node_shared.make_weak_map(rt));
    const prototype = object.create_plain_object(rt);
    const class = node_shared.create_class(rt, construct_headers, "Headers", 0, prototype, 0, state);
    node_shared.state_set(rt, state, "Headers", class);
    node_shared.define_kept_method(rt, prototype, "append", headers_append, 2, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "delete", headers_delete, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "get", headers_get, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "has", headers_has, 1, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "set", headers_set, 2, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "getSetCookie", headers_get_set_cookie, 0, state, true, @src());
    const custom_key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    const custom = define.create_function(rt, headers_inspect, define.symbol_function_name(rt, custom_key, ""), 2);
    define.slots_of(custom)[0] = state;
    object.define_property_with_attributes(rt, prototype, custom_key, custom, attribute.writable | attribute.configurable);
    try iterator_mixin(rt, state, "Headers", prototype, .headers);
    define.define_string_tag(rt, prototype, "Headers");
    node_shared.state_set(rt, state, "Headers.prototype.entries", try node_shared.property(rt, prototype, "entries"));
    return class;
}

//
// new Headers(init).
//
pub fn construct_headers(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    try node_shared.require_new(rt, call, "Headers");
    const class = try node_shared.state_get(rt, state, "Headers");
    const prototype = try node_shared.prototype_from_new_target(rt, call, try node_shared.property(rt, class, "prototype"));
    const instance = object.create_object(rt, prototype);
    try mark_uncloneable(rt, instance);
    const held = object.create_plain_object(rt);
    try node_shared.set_property(rt, held, "list", try make_list(rt));
    try node_shared.set_property(rt, held, "guard", node_shared.text_value(rt, "none"));
    _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "headers"), "set", &.{ instance, held });
    const init = argument(call, 0);
    if (init != undefined_value) {
        const converted = try convert_headers_init(rt, state, init);
        try fill(rt, state, instance, converted);
    }
    return instance;
}

//
// Headers.prototype.append.
//
pub fn headers_append(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    _ = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 2, "Headers.append");
    const name = try webidl.byte_string(rt, argument(call, 0), "Headers.append", "name");
    const value = try webidl.byte_string(rt, argument(call, 1), "Headers.append", "value");
    try append_header(rt, state, call.this, name, value);
    return undefined_value;
}

//
// Headers.prototype.delete.
//
pub fn headers_delete(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "Headers.delete");
    const name = try webidl.byte_string(rt, argument(call, 0), "Headers.delete", "name");
    if (!is_valid_header_name(rt, name)) {
        return webidl.invalid_argument(rt, "Headers.delete", name, "header name");
    }
    if (string.equals_latin1(rt, try node_shared.property(rt, held, "guard"), "immutable")) {
        return errors.throw_type_error(rt, "immutable");
    }
    const list = try node_shared.property(rt, held, "list");
    if (!try list_contains(rt, list, name, false)) {
        return undefined_value;
    }
    try list_delete(rt, list, name, false);
    return undefined_value;
}

//
// Headers.prototype.get.
//
pub fn headers_get(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "Headers.get");
    const name = try webidl.byte_string(rt, argument(call, 0), "Headers.get", "name");
    if (!is_valid_header_name(rt, name)) {
        return webidl.invalid_argument(rt, "Headers.get", name, "header name");
    }
    return list_get(rt, try node_shared.property(rt, held, "list"), name, false);
}

//
// Headers.prototype.has.
//
pub fn headers_has(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 1, "Headers.has");
    const name = try webidl.byte_string(rt, argument(call, 0), "Headers.has", "name");
    if (!is_valid_header_name(rt, name)) {
        return webidl.invalid_argument(rt, "Headers.has", name, "header name");
    }
    const found = try list_contains(rt, try node_shared.property(rt, held, "list"), name, false);
    return if (found) true_value else false_value;
}

//
// Headers.prototype.set.
//
pub fn headers_set(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    try webidl.argument_length_check(rt, call.arguments.len, 2, "Headers.set");
    const name = try webidl.byte_string(rt, argument(call, 0), "Headers.set", "name");
    const given = try webidl.byte_string(rt, argument(call, 1), "Headers.set", "value");
    const value = header_value_normalize(rt, given);
    if (!is_valid_header_name(rt, name)) {
        return webidl.invalid_argument(rt, "Headers.set", name, "header name");
    } else if (!is_valid_header_value(rt, value)) {
        return webidl.invalid_argument(rt, "Headers.set", value, "header value");
    }
    if (string.equals_latin1(rt, try node_shared.property(rt, held, "guard"), "immutable")) {
        return errors.throw_type_error(rt, "immutable");
    }
    try list_set(rt, try node_shared.property(rt, held, "list"), name, value, false);
    return undefined_value;
}

//
// Headers.prototype.getSetCookie: a copy of the Set-Cookie values.
//
pub fn headers_get_set_cookie(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const held = try brand_check(rt, state, call.this);
    const cookies = try node_shared.property(rt, try node_shared.property(rt, held, "list"), "cookies");
    if (value_module.is_object(cookies)) {
        return node_shared.array_copy(rt, cookies);
    }
    return node_shared.make_array(rt);
}

//
// Headers.prototype[util.inspect.custom]: `Headers ${util.formatWithOptions(options,
// entries)}`, with options.depth defaulting to the depth given.
//
pub fn headers_inspect(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const depth = argument(call, 0);
    const options = argument(call, 1);
    const current = try node_shared.property(rt, options, "depth");
    if (current == undefined_value or current == null_value) {
        try node_shared.set_property(rt, options, "depth", depth);
    }
    const held = try brand_check(rt, state, call.this);
    const entries = try list_entries_object(rt, try node_shared.property(rt, held, "list"));
    const format = try node_shared.state_get(rt, state, "formatWithOptions");
    const formatted = try function.call(rt, format, undefined_value, &.{ options, entries });
    return string.concat(rt, node_shared.text_value(rt, "Headers "), formatted);
}

//
// The classes the iterator mixin serves, each with its own internal iterator.
//
pub const IteratorSource = enum(u8) { headers, form_data };

//
// The internal iterator of a source: Headers' sorted and combined pairs, or FormData's
// entry list mapped to [name, value].
//
pub fn source_values(rt: *Runtime, state: Value, source: IteratorSource, target: Value) Thrown!Value {
    switch (source) {
        .headers => return sort_and_combine(rt, try get_list(rt, state, target)),
        .form_data => {
            const read = try node_shared.state_get(rt, state, "formDataEntries");
            return function.call(rt, read, undefined_value, &.{target});
        },
    }
}

//
// Whether a value passes the source's brand check.
//
pub fn source_brand_check(rt: *Runtime, state: Value, source: IteratorSource, target: Value) Thrown!void {
    switch (source) {
        .headers => _ = try brand_check(rt, state, target),
        .form_data => {
            const check = try node_shared.state_get(rt, state, "formDataBrandCheck");
            _ = try function.call(rt, check, undefined_value, &.{target});
        },
    }
}

//
// iteratorMixin: keys, values, entries and forEach, enumerable, and Symbol.iterator as
// entries, over an iterator class named `${name} Iterator` whose prototype inherits from
// %IteratorPrototype%.
//
pub fn iterator_mixin(rt: *Runtime, state: Value, comptime name: []const u8, prototype: Value, comptime source: IteratorSource) Thrown!void {
    const iterator_prototype = object.create_object(rt, runtime_state.intrinsic(rt, .iterator_prototype));
    const next = node_shared.define_method_on(rt, iterator_prototype, "next", IteratorBodies(name, source).next, 0, state, true);
    _ = next;
    const tag_key = runtime_state.well_known_symbol(rt, .to_string_tag);
    object.define_property_with_attributes(rt, iterator_prototype, tag_key, node_shared.text_value(rt, name ++ " Iterator"), attribute.configurable);
    node_shared.state_set(rt, state, name ++ " Iterator", iterator_prototype);
    if (!value_module.is_object(try node_shared.state_get(rt, state, "iterators"))) {
        node_shared.state_set(rt, state, "iterators", try node_shared.make_weak_map(rt));
    }
    node_shared.define_kept_method(rt, prototype, "keys", IteratorBodies(name, source).keys, 0, state, true, @src());
    node_shared.define_kept_method(rt, prototype, "values", IteratorBodies(name, source).values, 0, state, true, @src());
    const entries = node_shared.define_method_on(rt, prototype, "entries", IteratorBodies(name, source).entries, 0, state, true);
    node_shared.define_kept_method(rt, prototype, "forEach", IteratorBodies(name, source).for_each, 1, state, true, @src());
    const iterator_key = runtime_state.well_known_symbol(rt, .iterator);
    object.define_property_with_attributes(rt, prototype, iterator_key, entries, attribute.writable | attribute.configurable);
}

//
// The native bodies of one class's iterator mixin.
//
pub fn IteratorBodies(comptime name: []const u8, comptime source: IteratorSource) type {
    return struct {
        pub fn make(rt: *Runtime, state: Value, target: Value, kind: []const u8) Thrown!Value {
            const iterator_prototype = try node_shared.state_get(rt, state, name ++ " Iterator");
            const iterator = object.create_object(rt, iterator_prototype);
            const held = object.create_plain_object(rt);
            try node_shared.set_property(rt, held, "interface", node_shared.text_value(rt, name));
            try node_shared.set_property(rt, held, "target", target);
            try node_shared.set_property(rt, held, "kind", node_shared.text_value(rt, kind));
            try node_shared.set_property(rt, held, "index", value_module.from_number(0));
            _ = try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "iterators"), "set", &.{ iterator, held });
            return iterator;
        }
        pub fn keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            try source_brand_check(rt, state, source, call.this);
            return make(rt, state, call.this, "key");
        }
        pub fn values(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            try source_brand_check(rt, state, source, call.this);
            return make(rt, state, call.this, "value");
        }
        pub fn entries(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            try source_brand_check(rt, state, source, call.this);
            return make(rt, state, call.this, "key+value");
        }
        pub fn for_each(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            try source_brand_check(rt, state, source, call.this);
            try webidl.argument_length_check(rt, call.arguments.len, 1, name ++ ".forEach");
            const callback = argument(call, 0);
            if (!node_shared.is_function_value(rt, callback)) {
                return errors.throw_type_error(rt, "Failed to execute 'forEach' on '" ++ name ++ "': parameter 1 is not of type 'Function'.");
            }
            var this_argument = argument(call, 1);
            if (call.arguments.len < 2 or this_argument == undefined_value) {
                this_argument = runtime_state.intrinsic(rt, .global_object);
            }
            const iterator = try make(rt, state, call.this, "key+value");
            while (true) {
                const result = try step(rt, state, iterator);
                if (conversions.to_boolean(try node_shared.property(rt, result, "done"))) {
                    break;
                }
                const pair = try node_shared.property(rt, result, "value");
                _ = try function.call(rt, callback, this_argument, &.{ try node_shared.array_at(rt, pair, 1), try node_shared.array_at(rt, pair, 0), call.this });
            }
            return undefined_value;
        }
        pub fn step(rt: *Runtime, state: Value, iterator: Value) Thrown!Value {
            const held = if (value_module.is_object(iterator))
                try node_shared.call_weak_map(rt, try node_shared.state_get(rt, state, "iterators"), "get", &.{iterator})
            else
                undefined_value;
            const matches = value_module.is_object(held) and
                string.equals_latin1(rt, try node_shared.property(rt, held, "interface"), name);
            if (!matches) {
                return errors.throw_type_error(rt, "'next' called on an object that does not implement interface " ++ name ++ " Iterator.");
            }
            const index_value = try node_shared.property(rt, held, "index");
            const index: u64 = @intFromFloat(value_module.to_number_unchecked(index_value));
            const values_list = try source_values(rt, state, source, try node_shared.property(rt, held, "target"));
            const length = try node_shared.array_length(rt, values_list);
            if (index >= length) {
                const done = object.create_plain_object(rt);
                try node_shared.set_property(rt, done, "value", undefined_value);
                try node_shared.set_property(rt, done, "done", true_value);
                return done;
            }
            const pair = try node_shared.array_at(rt, values_list, index);
            const key = try node_shared.array_at(rt, pair, 0);
            const value = try node_shared.array_at(rt, pair, 1);
            try node_shared.set_property(rt, held, "index", value_module.from_number(@floatFromInt(index + 1)));
            const kind = try node_shared.property(rt, held, "kind");
            var result = value;
            if (string.equals_latin1(rt, kind, "key")) {
                result = key;
            } else if (string.equals_latin1(rt, kind, "key+value")) {
                result = try pair_of(rt, key, value);
            }
            const made = object.create_plain_object(rt);
            try node_shared.set_property(rt, made, "value", result);
            try node_shared.set_property(rt, made, "done", false_value);
            return made;
        }
        pub fn next(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            const state = node_shared.state_of(call);
            return step(rt, state, call.this);
        }
    };
}

test {
    _ = @import("node-fetch-headers.test.zig");
}

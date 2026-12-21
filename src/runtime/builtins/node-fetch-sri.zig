//
// undici's lib/web/subresource-integrity/subresource-integrity.js, as node v26.15.0
// bundles it (undici 8.14.1): bytesMatch, which checks a body against a request's
// integrity metadata, with the hash algorithms node:crypto offers of sha256, sha384 and
// sha512. The set of valid algorithms is worked out when the fetch module loads, as undici
// works it out when the file loads. docs/fetch.md explains the design.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_fetch_body = @import("node-fetch-body.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const held = node_fetch_body.held;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

//
// validSRIHashAlgorithmTokenSet's algorithms, in their strength order.
//
const algorithms = [_][]const u8{ "sha256", "sha384", "sha512" };

//
// Works out the valid algorithms: those of the three that crypto.getHashes() lists, none
// when it lists none. Kept as a bit for each, in the state.
//
pub fn setup(rt: *Runtime, state: Value, crypto: Value) Thrown!void {
    const hashes = try node_shared.call_method(rt, crypto, "getHashes", &.{});
    var valid: f64 = 0;
    if (try node_shared.array_length(rt, hashes) != 0) {
        for (algorithms, 0..) |name, index| {
            if (conversions.to_boolean(try node_shared.call_method(rt, hashes, "includes", &.{node_shared.text_value(rt, name)}))) {
                valid += std.math.pow(f64, 2, @floatFromInt(index));
            }
        }
    }
    node_shared.state_set(rt, state, "sriAlgorithms", value_module.from_number(valid));
    node_shared.state_set(rt, state, "crypto", crypto);
}

fn valid_set(rt: *Runtime, state: Value) Thrown!u32 {
    return @intFromFloat(value_module.to_number_unchecked(try held(rt, state, "sriAlgorithms")));
}

//
// getSRIHashAlgorithmIndex: the algorithm's place in the set, or null.
//
fn algorithm_index(rt: *Runtime, state: Value, algorithm: Value) Thrown!?usize {
    const set = try valid_set(rt, state);
    for (algorithms, 0..) |name, index| {
        if ((set >> @intCast(index)) & 1 == 1 and string.equals_latin1(rt, algorithm, name)) return index;
    }
    return null;
}

//
// isValidSRIHashAlgorithm(algorithm): asciiLowercase(algorithm) is in the set.
//
fn is_valid_algorithm(rt: *Runtime, state: Value, algorithm: Value) Thrown!bool {
    return try algorithm_index(rt, state, try ascii_lowercase(rt, algorithm)) != null;
}

fn ascii_lowercase(rt: *Runtime, text: Value) Thrown!Value {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    const copy = gpa.alloc(u16, length) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    defer gpa.free(copy);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        const unit = string.unit_at(units, index);
        copy[index] = if (unit >= 'A' and unit <= 'Z') unit + 32 else unit;
    }
    return @import("node-fetch-data-url.zig").string_of(rt, copy);
}

//
// bytesMatch(bytes, metadataList): true when crypto is missing or no algorithm is valid,
// when the metadata holds no valid item, or when the bytes' digest under the strongest
// algorithm matches one of its values.
//
pub fn bytes_match(rt: *Runtime, state: Value, bytes: Value, metadata_list: Value) Thrown!bool {
    if (try valid_set(rt, state) == 0) return true;
    const parsed = try parse_metadata(rt, state, metadata_list);
    if (try node_shared.array_length(rt, parsed) == 0) return true;
    const metadata = try get_strongest_metadata(rt, state, parsed);
    const count = try node_shared.array_length(rt, metadata);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, metadata, index);
        const algorithm = try node_shared.property(rt, item, "alg");
        const expected_value = try node_shared.property(rt, item, "val");
        const actual_value = try node_shared.call_method(rt, try held(rt, state, "crypto"), "hash", &.{ algorithm, bytes, node_shared.text_value(rt, "base64") });
        if (case_sensitive_match(rt, actual_value, expected_value)) return true;
    }
    return false;
}

//
// getStrongestMetadata(metadataList): the items of the strongest algorithm present.
//
fn get_strongest_metadata(rt: *Runtime, state: Value, metadata_list: Value) Thrown!Value {
    const result = node_shared.make_array(rt);
    var strongest = undefined_value;
    const assert_function = try held(rt, state, "assert");
    const count = try node_shared.array_length(rt, metadata_list);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const item = try node_shared.array_at(rt, metadata_list, index);
        const valid = try is_valid_algorithm(rt, state, try node_shared.property(rt, item, "alg"));
        _ = try function.call(rt, assert_function, undefined_value, &.{ if (valid) true_value else false_value, node_shared.text_value(rt, "Invalid SRI hash algorithm token") });
        if (try node_shared.array_length(rt, result) == 0) {
            _ = try node_shared.array_push(rt, result, item);
            strongest = item;
            continue;
        }
        const current_index = (try algorithm_index(rt, state, try node_shared.property(rt, strongest, "alg"))).?;
        const new_index = (try algorithm_index(rt, state, try node_shared.property(rt, item, "alg"))).?;
        if (new_index < current_index) {
            continue;
        } else if (new_index > current_index) {
            strongest = item;
            try node_shared.array_set(rt, result, 0, item);
            try node_shared.set_property(rt, result, "length", value_module.from_number(1));
        } else {
            _ = try node_shared.array_push(rt, result, item);
        }
    }
    return result;
}

fn is_metadata_separator(unit: u16) bool {
    return unit == '\t' or unit == '\n' or unit == 0x0c or unit == '\r' or unit == ' ';
}

//
// parseMetadata(metadata): the { alg, val } items of the valid algorithms, from the
// metadata split on runs of ASCII whitespace, each item cut at its first `?`.
//
fn parse_metadata(rt: *Runtime, state: Value, metadata: Value) Thrown!Value {
    const result = node_shared.make_array(rt);
    const data_url = @import("node-fetch-data-url.zig");
    const copy = data_url.units_copy(rt, try conversions.to_string(rt, metadata));
    defer runtime_state.system_allocator(rt).free(copy);
    // String.prototype.split with /[\t\n\f\r ]+/ gives the pieces between runs, empty ones
    // at either end included.
    var start: usize = 0;
    var index: usize = 0;
    while (true) {
        const at_end = index == copy.len;
        if (at_end or is_metadata_separator(copy[index])) {
            const item = copy[start..index];
            try parse_item(rt, state, result, item);
            if (at_end) break;
            while (index < copy.len and is_metadata_separator(copy[index])) index += 1;
            start = index;
            continue;
        }
        index += 1;
    }
    return result;
}

fn parse_item(rt: *Runtime, state: Value, result: Value, item: []const u16) Thrown!void {
    const data_url = @import("node-fetch-data-url.zig");
    const question = std.mem.indexOfScalar(u16, item, '?') orelse item.len;
    const expression = item[0..question];
    const algorithm = data_url.string_of(rt, expression[0..@min(6, expression.len)]);
    if (!try is_valid_algorithm(rt, state, algorithm)) return;
    var base64_value = node_shared.text_value(rt, "");
    if (expression.len > 7) {
        base64_value = data_url.string_of(rt, expression[7..]);
    }
    const made = object.create_plain_object(rt);
    try node_shared.set_property(rt, made, "alg", try ascii_lowercase(rt, algorithm));
    try node_shared.set_property(rt, made, "val", base64_value);
    _ = try node_shared.array_push(rt, result, made);
}

//
// caseSensitiveMatch(actualValue, expectedValue): equal once up to two trailing `=` are cut
// from each, with `-` and `_` in the expected value matching `+` and `/`.
//
fn case_sensitive_match(rt: *Runtime, actual_value: Value, expected_value: Value) bool {
    const actual = string.units_of(rt, actual_value);
    const expected = string.units_of(rt, expected_value);
    var actual_length = string.units_length(actual);
    var expected_length = string.units_length(expected);
    var cut: usize = 0;
    while (cut < 2) : (cut += 1) {
        if (actual_length != 0 and string.unit_at(actual, actual_length - 1) == '=') actual_length -= 1;
    }
    cut = 0;
    while (cut < 2) : (cut += 1) {
        if (expected_length != 0 and string.unit_at(expected, expected_length - 1) == '=') expected_length -= 1;
    }
    if (actual_length != expected_length) return false;
    var index: usize = 0;
    while (index < actual_length) : (index += 1) {
        const a = string.unit_at(actual, index);
        const e = string.unit_at(expected, index);
        if (a == e or (a == '+' and e == '-') or (a == '/' and e == '_')) continue;
        return false;
    }
    return true;
}

test {
    _ = define;
}

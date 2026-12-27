//
// Tests node-buffer-base64.zig: _btoa and _atob with node's error codes, and the atob and
// btoa wrappers through the native module harness, as node:buffer exports them.
//

const std = @import("std");
const base64 = @import("node-buffer-base64.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const text = test_runtime.text;

test "_btoa and _atob give the result or node's negative codes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(string.equals_latin1(rt, base64.binding_btoa(rt, text(rt, "hello")).text, "aGVsbG8="));
    try testing.expect(string.equals_latin1(rt, base64.binding_btoa(rt, text(rt, "ab")).text, "YWI="));
    try testing.expectEqual(@as(i32, -1), base64.binding_btoa(rt, string.string_from_utf16(rt, &.{0x100})).code);
    try testing.expect(string.equals_latin1(rt, base64.binding_atob(rt, text(rt, " YW\tJj ")).text, "abc"));
    try testing.expect(string.equals_latin1(rt, base64.binding_atob(rt, text(rt, "YQ==")).text, "a"));
    try testing.expect(string.equals_latin1(rt, base64.binding_atob(rt, text(rt, "YR")).text, "a"));
    try testing.expectEqual(@as(i32, -1), base64.binding_atob(rt, text(rt, "a")).code);
    try testing.expectEqual(@as(i32, -1), base64.binding_atob(rt, text(rt, "abcde")).code);
    try testing.expectEqual(@as(i32, -2), base64.binding_atob(rt, text(rt, "ab*c")).code);
    try testing.expectEqual(@as(i32, -2), base64.binding_atob(rt, text(rt, "ab=")).code);
    try testing.expectEqual(@as(i32, -2), base64.binding_atob(rt, text(rt, "a===")).code);
    try testing.expectEqual(@as(i32, -2), base64.binding_atob(rt, text(rt, "ab==c")).code);
    try testing.expect(string.equals_latin1(rt, base64.binding_btoa(rt, string.string_from_utf16(rt, &.{ 'a', 0xe9 })).text, "Yek="));
    try testing.expectEqual(@as(i32, -2), base64.binding_atob(rt, string.string_from_utf16(rt, &.{ 'Y', 'Q', 0x100 })).code);
}

test "atob and btoa check for an argument and throw DOMExceptions, as node:buffer gives them" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const atob = modules.export_of("node:buffer", "atob");
    const btoa = modules.export_of("node:buffer", "btoa");
    try testing.expect(string.equals_latin1(rt, try function.call(rt, btoa, value_module.undefined_value, &.{value_module.from_number(12)}), "MTI="));
    try testing.expect(string.equals_latin1(rt, try function.call(rt, atob, value_module.undefined_value, &.{text(rt, "MTI=")}), "12"));
    const missing = test_runtime.outcome_of(rt, function.call(rt, atob, value_module.undefined_value, &.{}));
    try testing.expect(missing == .thrown);
    try testing.expect(string.equals_latin1(rt, try node_shared.property(rt, missing.thrown, "code"), "ERR_MISSING_ARGS"));
    const missing_btoa = test_runtime.outcome_of(rt, function.call(rt, btoa, value_module.undefined_value, &.{}));
    try testing.expect(missing_btoa == .thrown);
    const invalid = test_runtime.outcome_of(rt, function.call(rt, atob, value_module.undefined_value, &.{text(rt, "*")}));
    try testing.expect(invalid == .thrown);
    try testing.expect(string.equals_latin1(rt, try node_shared.property(rt, invalid.thrown, "name"), "InvalidCharacterError"));
    try testing.expect(string.equals_latin1(rt, try node_shared.property(rt, invalid.thrown, "message"), "Invalid character"));
    const remainder = test_runtime.outcome_of(rt, function.call(rt, atob, value_module.undefined_value, &.{text(rt, "a")}));
    try testing.expect(string.equals_latin1(rt, try node_shared.property(rt, remainder.thrown, "message"), "The string to be decoded is not correctly encoded."));
    const wide = test_runtime.outcome_of(rt, function.call(rt, btoa, value_module.undefined_value, &.{string.string_from_utf16(rt, &.{0x100})}));
    try testing.expect(string.equals_latin1(rt, try node_shared.property(rt, wide.thrown, "message"), "Invalid character"));
}

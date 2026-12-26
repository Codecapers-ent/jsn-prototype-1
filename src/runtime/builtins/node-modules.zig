//
// Implements the native built-in Node.js modules in Zig: the modules the table in
// src/lib/node-modules.zig describes by their exports and dependencies instead of giving
// JavaScript source for. A native module's body function calls jsn_native_module_evaluate,
// which reaches evaluate_native_module here; it tells the module by its path and fills its
// export cells with the values node gives, reading the exports of its dependencies, which the
// runtime has already evaluated because they are static requests. Embedded JavaScript is
// banned by CLAUDE.md, so every built-in module gets its implementation here or in a file
// beside this one. docs/node-modules.md explains the mechanism.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const module_records = @import("../module-records.zig");
const node_diff = @import("node-diff.zig");
const console_builtins = @import("console.zig");
const node_commonjs = @import("node-commonjs.zig");
const node_comparisons = @import("node-comparisons.zig");
const node_compile_cache = @import("node-compile-cache.zig");
const node_debounce = @import("node-debounce.zig");
const node_errors = @import("node-errors.zig");
const node_mime = @import("node-mime.zig");
const node_module_hooks = @import("node-module-hooks.zig");
const node_package_json = @import("node-package-json.zig");
const node_navigator = @import("node-navigator.zig");
const node_sea = @import("node-sea.zig");
const node_trace_events = @import("node-trace-events.zig");
const node_v8 = @import("node-v8.zig");
const node_worker_threads = @import("node-worker-threads.zig");
const node_typescript_decorators = @import("node-typescript-decorators.zig");
const node_dom_exception = @import("node-dom-exception.zig");
const node_events = @import("node-events.zig");
const node_fs = @import("node-fs.zig");
const node_http = @import("node-http.zig");
const node_abort = @import("node-abort.zig");
const node_fetch = @import("node-fetch.zig");
const node_assert = @import("node-assert.zig");
const node_async_hooks = @import("node-async-hooks.zig");
const node_child_process = @import("node-child-process.zig");
const node_cluster = @import("node-cluster.zig");
const node_buffer_binding = @import("node-buffer-binding.zig");
const node_buffer_module = @import("node-buffer-module.zig");
const node_internal_buffer = @import("node-internal-buffer.zig");
const node_path = @import("node-path.zig");
const node_clone = @import("node-clone.zig");
const node_crypto = @import("node-crypto.zig");
const node_diagnostics_channel = @import("node-diagnostics-channel.zig");
const node_encoding = @import("node-encoding.zig");
const node_encoding_single_byte = @import("node-encoding-single-byte.zig");
const node_encoding_util = @import("node-encoding-util.zig");
const node_event_target = @import("node-event-target.zig");
const node_globals_process = @import("node-globals-process.zig");
const node_net = @import("node-net.zig");
const node_dgram = @import("node-dgram.zig");
const node_http2 = @import("node-http2.zig");
const node_os = @import("node-os.zig");
const node_histogram = @import("node-histogram.zig");
const node_perf_hooks = @import("node-perf-hooks.zig");
const node_parse_args = @import("node-parse-args.zig");
const node_parse_args_utils = @import("node-parse-args-utils.zig");
const node_primordials = @import("node-primordials.zig");
const node_querystring = @import("node-querystring.zig");
const node_readline = @import("node-readline.zig");
const node_sqlite = @import("node-sqlite.zig");
const node_source_map = @import("node-source-map.zig");
const node_process_module = @import("node-process-module.zig");
const node_stream = @import("node-stream.zig");
const node_string_decoder = @import("node-string-decoder.zig");
const node_test = @import("node-test.zig");
const node_throttle = @import("node-throttle.zig");
const node_tty = @import("node-tty.zig");
const node_timers_promises = @import("node-timers-promises.zig");
const node_url = @import("node-url.zig");
const node_web_streams = @import("node-web-streams.zig");
const node_webstorage = @import("node-webstorage.zig");
const node_messaging = @import("node-messaging.zig");
const node_util = @import("node-util.zig");
const node_util_types = @import("node-util-types.zig");
const node_warnings = @import("node-warnings.zig");
const node_process_finalization = @import("node-process-finalization.zig");
const node_zlib = @import("node-zlib.zig");
const node_dns = @import("node-dns.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = property_table.attribute;
const undefined_value = value_module.undefined_value;

//
// Evaluates the native built-in module at `index`: fills its export cells with the values its
// implementation makes and returns undefined, or throws what making them threw. The module's
// dependencies have evaluated already, as its static requests. A path with no implementation
// here is a disagreement between the module table and this file, so it throws rather than
// leaving the module's exports unfilled.
//
pub fn evaluate_native_module(rt: *Runtime, index: u64) Thrown!Value {
    const path = program_info.path_of(module_records.info_of(rt, index));
    assert(path.len > 0);
    assert(std.mem.startsWith(u8, path, "node:"));
    if (std.mem.eql(u8, path, "node:internal/globals/buffer")) {
        try evaluate_globals_buffer(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/colors")) {
        try evaluate_colors(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/assert/myers_diff")) {
        try node_diff.evaluate_myers_diff(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/diff")) {
        try node_diff.evaluate_util_diff(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/dom-exception")) {
        try node_dom_exception.evaluate_dom_exception(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/event-target")) {
        try node_event_target.evaluate_event_target(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/encoding")) {
        try node_encoding.evaluate_globals_encoding(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/encoding")) {
        try node_encoding.evaluate_encoding(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/encoding/single-byte")) {
        try node_encoding_single_byte.evaluate_single_byte(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/encoding/util")) {
        try node_encoding_util.evaluate_encoding_util(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/clone")) {
        try node_clone.evaluate_clone(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/fetch")) {
        try node_fetch.evaluate_fetch(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/abort")) {
        try node_abort.evaluate_abort(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/process")) {
        try node_globals_process.evaluate_process(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/primordials")) {
        try node_primordials.evaluate_primordials(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/process/finalization")) {
        try node_process_finalization.evaluate_finalization(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/process/warning")) {
        try node_warnings.evaluate_warning(rt, index);
    } else if (std.mem.eql(u8, path, "node:module")) {
        try evaluate_module(rt, index);
    } else if (std.mem.eql(u8, path, "node:buffer")) {
        try node_buffer_module.evaluate_buffer_module(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/buffer")) {
        try node_internal_buffer.evaluate_internal_buffer(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/buffer-binding")) {
        try node_buffer_binding.evaluate_buffer_binding(rt, index);
    } else if (std.mem.eql(u8, path, "node:path")) {
        try node_path.evaluate_path(rt, index);
    } else if (std.mem.eql(u8, path, "node:path/posix")) {
        try evaluate_path_half(rt, index, "posix");
    } else if (std.mem.eql(u8, path, "node:path/win32")) {
        try evaluate_path_half(rt, index, "win32");
    } else if (std.mem.eql(u8, path, "node:timers")) {
        try evaluate_timers(rt, index);
    } else if (std.mem.eql(u8, path, "node:async_hooks")) {
        try node_async_hooks.evaluate_async_hooks(rt, index);
    } else if (std.mem.eql(u8, path, "node:assert")) {
        try node_assert.evaluate_assert(rt, index);
    } else if (std.mem.eql(u8, path, "node:assert/strict")) {
        try node_assert.evaluate_assert_strict(rt, index);
    } else if (std.mem.eql(u8, path, "node:process")) {
        try node_process_module.evaluate_process_module(rt, index);
    } else if (std.mem.eql(u8, path, "node:stream")) {
        try node_stream.evaluate_stream(rt, index);
    } else if (std.mem.eql(u8, path, "node:stream/promises")) {
        try node_stream.evaluate_stream_promises(rt, index);
    } else if (std.mem.eql(u8, path, "node:stream/consumers")) {
        try node_stream.evaluate_stream_consumers(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/web-streams")) {
        try node_web_streams.evaluate_web_stream_globals(rt, index);
    } else if (std.mem.eql(u8, path, "node:stream/web")) {
        try node_web_streams.evaluate_stream_web(rt, index);
    } else if (std.mem.eql(u8, path, "node:string_decoder")) {
        try node_string_decoder.evaluate_string_decoder(rt, index);
    } else if (std.mem.eql(u8, path, "node:timers/promises")) {
        try node_timers_promises.evaluate_timers_promises(rt, index);
    } else if (std.mem.eql(u8, path, "node:events")) {
        try node_events.evaluate_events(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/url")) {
        try node_url.evaluate_url_globals(rt, index);
    } else if (std.mem.eql(u8, path, "node:url")) {
        try node_url.evaluate_url_module(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/crypto")) {
        try node_crypto.evaluate_crypto_globals(rt, index);
    } else if (std.mem.eql(u8, path, "node:crypto")) {
        try node_crypto.evaluate_crypto(rt, index);
    } else if (std.mem.eql(u8, path, "node:diagnostics_channel")) {
        try node_diagnostics_channel.evaluate_diagnostics_channel(rt, index);
    } else if (std.mem.eql(u8, path, "node:console")) {
        try evaluate_console(rt, index);
    } else if (std.mem.eql(u8, path, "node:net")) {
        try node_net.evaluate_net(rt, index);
    } else if (std.mem.eql(u8, path, "node:dgram")) {
        try node_dgram.evaluate_dgram(rt, index);
    } else if (std.mem.eql(u8, path, "node:http2")) {
        try node_http2.evaluate_http2(rt, index);
    } else if (std.mem.eql(u8, path, "node:os")) {
        try node_os.evaluate_os(rt, index);
    } else if (std.mem.eql(u8, path, "node:fs")) {
        try node_fs.evaluate_fs(rt, index);
    } else if (std.mem.eql(u8, path, "node:fs/promises")) {
        try node_fs.evaluate_fs_promises(rt, index);
    } else if (std.mem.eql(u8, path, "node:querystring")) {
        try node_querystring.evaluate_querystring(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/types")) {
        try node_util_types.evaluate_internal_util_types(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/fixed_queue")) {
        try @import("node-internal-fixed-queue.zig").evaluate_fixed_queue(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/debounce")) {
        try node_debounce.evaluate_debounce(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/throttle")) {
        try node_throttle.evaluate_throttle(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/errors")) {
        try node_errors.evaluate_errors(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/mime")) {
        try node_mime.evaluate_mime(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/typescript-decorators")) {
        try node_typescript_decorators.evaluate_typescript_decorators(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/comparisons")) {
        try node_comparisons.evaluate_comparisons(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/commonjs")) {
        try node_commonjs.evaluate_commonjs(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/parse_args/utils")) {
        try node_parse_args_utils.evaluate_parse_args_utils(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/util/parse_args/parse_args")) {
        try node_parse_args.evaluate_parse_args(rt, index);
    } else if (std.mem.eql(u8, path, "node:util")) {
        try node_util.evaluate_util(rt, index);
    } else if (std.mem.eql(u8, path, "node:dns")) {
        try node_dns.evaluate_dns(rt, index);
    } else if (std.mem.eql(u8, path, "node:dns/promises")) {
        try node_dns.evaluate_dns_promises(rt, index);
    } else if (std.mem.eql(u8, path, "node:child_process")) {
        try node_child_process.evaluate_child_process(rt, index);
    } else if (std.mem.eql(u8, path, "node:cluster")) {
        try node_cluster.evaluate_cluster(rt, index);
    } else if (std.mem.eql(u8, path, "node:test")) {
        try node_test.evaluate_test(rt, index);
    } else if (std.mem.eql(u8, path, "node:sqlite")) {
        try node_sqlite.evaluate_sqlite(rt, index);
    } else if (std.mem.eql(u8, path, "node:zlib")) {
        try node_zlib.evaluate_zlib(rt, index);
    } else if (std.mem.eql(u8, path, "node:http")) {
        try node_http.evaluate_http(rt, index);
    } else if (std.mem.eql(u8, path, "node:https")) {
        try node_http.evaluate_https(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/histogram")) {
        try node_histogram.evaluate_histogram(rt, index);
    } else if (std.mem.eql(u8, path, "node:sea")) {
        try node_sea.evaluate_sea(rt, index);
    } else if (std.mem.eql(u8, path, "node:trace_events")) {
        try node_trace_events.evaluate_trace_events(rt, index);
    } else if (std.mem.eql(u8, path, "node:worker_threads")) {
        try node_worker_threads.evaluate_worker_threads(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/messaging")) {
        try node_messaging.evaluate_messaging(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/webstorage")) {
        try node_webstorage.evaluate_webstorage(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/navigator")) {
        try node_navigator.evaluate_navigator(rt, index);
    } else if (std.mem.eql(u8, path, "node:internal/globals/performance")) {
        try node_perf_hooks.evaluate_performance_globals(rt, index);
    } else if (std.mem.eql(u8, path, "node:perf_hooks")) {
        try node_perf_hooks.evaluate_perf_hooks(rt, index);
    } else if (std.mem.eql(u8, path, "node:tty")) {
        try node_tty.evaluate_tty(rt, index);
    } else if (std.mem.eql(u8, path, "node:readline")) {
        try node_readline.evaluate_readline(rt, index);
    } else if (std.mem.eql(u8, path, "node:readline/promises")) {
        try node_readline.evaluate_readline_promises(rt, index);
    } else if (std.mem.eql(u8, path, "node:util/types")) {
        try evaluate_util_types(rt, index);
    } else if (std.mem.eql(u8, path, "node:v8")) {
        try node_v8.evaluate_v8(rt, index);
    } else {
        return errors.throw_type_error(
            rt,
            "The native built-in module has no implementation in the runtime.",
        );
    }
    return undefined_value;
}

//
// Returns the program cell that holds export `name` of the module at `index`, which the
// module's description in the table must list. A name it does not list is a disagreement
// between the table and this file, so it throws.
//
pub fn export_cell(rt: *Runtime, index: u64, name: []const u8) Thrown!*u64 {
    assert(name.len > 0);
    const exports = program_info.exports_of(module_records.info_of(rt, index));
    for (exports) |*record| {
        if (std.mem.eql(u8, program_info.export_name_of(record), name)) {
            assert(record.kind == program_info.export_kind_global);
            const cells = program_info.globals_of(rt.program.?);
            assert(record.slot < cells.len);
            return &cells[record.slot];
        }
    }
    return errors.throw_type_error(
        rt,
        "The native built-in module does not export the name its implementation fills.",
    );
}

//
// Stores `value` in export `name` of the module at `index`. The cell still holds EMPTY, as
// the module's instantiate function left it, because the body runs once.
//
//
// Evaluates node:console: the global console as the default export and each of its
// methods, the Console class and the inspector methods as a named export, the same
// values the global console holds.
//
pub fn evaluate_console(rt: *Runtime, index: u64) Thrown!void {
    const global_console = runtime_state.intrinsic(rt, .console_object);
    assert(value_module.is_object(global_console));
    try set_export(rt, index, "default", global_console);
    for (console_builtins.module_export_names) |name| {
        const value = try object.get_property(rt, global_console, define.key_of(rt, name));
        assert(value != undefined_value);
        try set_export(rt, index, name, value);
    }
}

pub fn set_export(rt: *Runtime, index: u64, name: []const u8, value: Value) Thrown!void {
    const cell = try export_cell(rt, index, name);
    assert(cell.* == value_module.empty_value);
    cell.* = value;
    assert(cell.* == value);
}

//
// Returns export `name` of the dependency at `position` in the module at `index`'s
// dependencies, in the order its description lists them. The dependency has evaluated, so the
// binding holds its value rather than EMPTY. A name the dependency does not export is a
// disagreement between the table and this file, so it throws.
//
pub fn dependency_export(rt: *Runtime, index: u64, position: u64, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    const requested = program_info.requested_modules_of(module_records.info_of(rt, index));
    assert(position < requested.len);
    const dependency = requested[position];
    const exports = program_info.exports_of(module_records.info_of(rt, dependency));
    for (exports) |*record| {
        if (std.mem.eql(u8, program_info.export_name_of(record), name)) {
            if (record.kind == program_info.export_kind_namespace) {
                return module_records.namespace_of(rt, record.module_index);
            }
            assert(record.kind == program_info.export_kind_global);
            const cells = program_info.globals_of(rt.program.?);
            assert(record.slot < cells.len);
            const value = cells[record.slot];
            assert(value != value_module.empty_value);
            return value;
        }
    }
    return errors.throw_type_error(
        rt,
        "The dependency of a native built-in module does not export the name it reads.",
    );
}

//
// Replaces export `name` of the dependency at `position` in the module at `index`'s
// dependencies with `value`, for an export whose value only a later module can make, as
// node:internal/globals/fetch gives node:http its WebSocket, which node's http.js reads from
// undici through a getter.
//
pub fn set_dependency_export(rt: *Runtime, index: u64, position: u64, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    const requested = program_info.requested_modules_of(module_records.info_of(rt, index));
    assert(position < requested.len);
    const cell = try export_cell(rt, requested[position], name);
    assert(cell.* != value_module.empty_value);
    cell.* = value;
}

//
// Returns property `name` of `target`, as reading it in JavaScript does, for the values a
// native module takes from an object another module made.
//
pub fn property_of(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    return object.get_property(rt, target, define.key_of(rt, name));
}

//
// Assigns `value` to property `name` of `target`, as an assignment in JavaScript does, so the
// property is writable, enumerable and configurable when it is new.
//
pub fn set_property_of(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Defines property `name` of `target` with `value` as an object literal or a destructuring
// would: writable, enumerable and configurable. The target must not hold the property yet.
//
pub fn define_enumerable(rt: *Runtime, target: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    define.define_value(rt, target, name, value, attribute.default_data);
}

//
// Defines the Buffer global from node:buffer's Buffer export, writable, not enumerable and
// configurable, and the atob and btoa globals from its exports of those names, enumerable
// as well, as node's bootstrap defines them from node:buffer. The module exports nothing
// itself.
//
pub fn evaluate_globals_buffer(rt: *Runtime, index: u64) Thrown!void {
    const buffer = try dependency_export(rt, index, 0, "Buffer");
    assert(value_module.is_object(buffer));
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    define.define_value(
        rt,
        global,
        "Buffer",
        buffer,
        attribute.writable | attribute.configurable,
    );
    const atob = try dependency_export(rt, index, 0, "atob");
    define.define_value(rt, global, "atob", atob, attribute.writable | attribute.enumerable | attribute.configurable);
    const btoa = try dependency_export(rt, index, 0, "btoa");
    define.define_value(rt, global, "btoa", btoa, attribute.writable | attribute.enumerable | attribute.configurable);
}

//
// Fills node:internal/util/colors' default export: the color names node's built-in modules
// put in their messages, empty because jsn cannot tell whether standard error is a terminal
// that shows colors, so its messages have no colors.
//
pub fn evaluate_colors(rt: *Runtime, index: u64) Thrown!void {
    const colors = object.create_plain_object(rt);
    try set_export(rt, index, "default", colors);
    const empty = string.string_from_latin1(rt, "");
    const names = [_][]const u8{
        "blue", "green", "white", "yellow", "red", "gray", "clear", "reset",
    };
    for (names) |name| {
        define_enumerable(rt, colors, name, empty);
    }
    define_enumerable(rt, colors, "hasColors", value_module.false_value);
    const should_colorize = define.create_function(
        rt,
        colors_should_colorize,
        define.key_of(rt, "shouldColorize"),
        1,
    );
    define_enumerable(rt, colors, "shouldColorize", should_colorize);
    const refresh = define.create_function(rt, colors_refresh, define.key_of(rt, "refresh"), 0);
    define_enumerable(rt, colors, "refresh", refresh);
    assert(value_module.is_object(colors));
}

//
// Returns false for whether a stream should be colorized, as jsn's messages have no colors.
//
pub fn colors_should_colorize(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// Refreshes the colors, which stay empty, and returns undefined.
//
pub fn colors_refresh(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

//
// Fills node:module's exports from the CommonJS loader's: the Module class as the default
// export and a named one, with builtinModules, createRequire and isBuiltin, and the Module,
// createRequire and isBuiltin properties node puts on the class itself. The source map
// settings functions come from the process global, which keeps the settings that
// process.sourceMapsEnabled reads, and are on the class and exported by name too, as
// SourceMap, findSourceMap, syncBuiltinESMExports, the compile cache functions and their
// constants (node-compile-cache.zig), registerHooks (node-module-hooks.zig) and
// findPackageJSON (node-package-json.zig) are. The
// compile cache reads process.env from the process global, node:os' tmpdir and node:path's
// join, as node's helpers did.
//
pub fn evaluate_module(rt: *Runtime, index: u64) Thrown!void {
    const module_class = try dependency_export(rt, index, 0, "Module");
    const builtin_modules = try dependency_export(rt, index, 0, "builtinModules");
    const create_require = try dependency_export(rt, index, 0, "createRequire");
    const is_builtin = try dependency_export(rt, index, 0, "isBuiltin");
    assert(value_module.is_object(module_class));
    assert(value_module.is_object(create_require));
    try set_property_of(rt, module_class, "Module", module_class);
    try set_property_of(rt, module_class, "createRequire", create_require);
    try set_property_of(rt, module_class, "isBuiltin", is_builtin);
    try set_export(rt, index, "default", module_class);
    try set_export(rt, index, "Module", module_class);
    try set_export(rt, index, "builtinModules", builtin_modules);
    try set_export(rt, index, "createRequire", create_require);
    try set_export(rt, index, "isBuiltin", is_builtin);
    const get_support = try dependency_export(rt, index, 1, "getSourceMapsSupport");
    const set_support = try dependency_export(rt, index, 1, "setSourceMapsSupport");
    try set_property_of(rt, module_class, "getSourceMapsSupport", get_support);
    try set_property_of(rt, module_class, "setSourceMapsSupport", set_support);
    try set_export(rt, index, "getSourceMapsSupport", get_support);
    try set_export(rt, index, "setSourceMapsSupport", set_support);
    const validate_object = try dependency_export(rt, index, 2, "validateObject");
    const source_map = try node_source_map.make_source_map_class(rt, validate_object);
    try set_property_of(rt, module_class, "SourceMap", source_map);
    try set_export(rt, index, "SourceMap", source_map);
    const find_source_map = define.create_function(
        rt,
        node_source_map.find_source_map,
        define.key_of(rt, "findSourceMap"),
        1,
    );
    try set_property_of(rt, module_class, "findSourceMap", find_source_map);
    try set_export(rt, index, "findSourceMap", find_source_map);
    const sync = define.create_function(
        rt,
        sync_builtin_esm_exports,
        define.key_of(rt, "syncBuiltinESMExports"),
        0,
    );
    try set_property_of(rt, module_class, "syncBuiltinESMExports", sync);
    try set_export(rt, index, "syncBuiltinESMExports", sync);
    const process = try dependency_export(rt, index, 1, "default");
    const tmpdir = try dependency_export(rt, index, 3, "tmpdir");
    const join = try dependency_export(rt, index, 4, "join");
    const cache = try node_compile_cache.make_compile_cache(rt, process, tmpdir, join);
    try set_property_of(rt, module_class, "constants", cache.constants);
    try set_property_of(rt, module_class, "enableCompileCache", cache.enable);
    try set_property_of(rt, module_class, "flushCompileCache", cache.flush);
    try set_property_of(rt, module_class, "getCompileCacheDir", cache.get_directory);
    try set_export(rt, index, "constants", cache.constants);
    try set_export(rt, index, "enableCompileCache", cache.enable);
    try set_export(rt, index, "flushCompileCache", cache.flush);
    try set_export(rt, index, "getCompileCacheDir", cache.get_directory);
    const validate_function = try dependency_export(rt, index, 2, "validateFunction");
    const register_hooks = try node_module_hooks.make_register_hooks(rt, validate_function);
    try set_property_of(rt, module_class, "registerHooks", register_hooks);
    try set_export(rt, index, "registerHooks", register_hooks);
    const find_package_json = try node_package_json.make_find_package_json(rt, .{
        .validate_string = try dependency_export(rt, index, 2, "validateString"),
        .missing_args = try dependency_export(rt, index, 2, "ERR_MISSING_ARGS"),
        .invalid_arg_type = try dependency_export(rt, index, 2, "ERR_INVALID_ARG_TYPE"),
        .invalid_module_specifier = try dependency_export(rt, index, 2, "ERR_INVALID_MODULE_SPECIFIER"),
        .module_not_found = try dependency_export(rt, index, 2, "ERR_MODULE_NOT_FOUND"),
        .unsupported_dir_import = try dependency_export(rt, index, 2, "ERR_UNSUPPORTED_DIR_IMPORT"),
        .unsupported_resolve_request = try dependency_export(rt, index, 2, "ERR_UNSUPPORTED_RESOLVE_REQUEST"),
        .dirname = try dependency_export(rt, index, 4, "dirname"),
    });
    try set_property_of(rt, module_class, "findPackageJSON", find_package_json);
    try set_export(rt, index, "findPackageJSON", find_package_json);
}

//
// module.syncBuiltinESMExports(): sets each named export of every built-in module a program
// can import, other than its default, to the default export's own property of that name, or
// undefined where it holds none, as node's BuiltinModule.syncExports does, so a change a
// program made to a module's default object reaches its named imports. The default export
// itself is left as it is, and a module that has not evaluated has nothing to bring up to
// date.
//
pub fn sync_builtin_esm_exports(rt: *Runtime, call: *const define.NativeCall) Thrown!Value {
    _ = call;
    const program = rt.program orelse return undefined_value;
    const cells = program_info.globals_of(program);
    var index: u64 = 0;
    while (index < program.module_count) : (index += 1) {
        const info = module_records.info_of(rt, index);
        const path = program_info.path_of(info);
        if (!std.mem.startsWith(u8, path, "node:") or std.mem.startsWith(u8, path, "node:internal/")) {
            continue;
        }
        const exports = program_info.exports_of(info);
        var default_value: Value = value_module.empty_value;
        for (exports) |*record| {
            if (std.mem.eql(u8, program_info.export_name_of(record), "default")) {
                if (record.kind == program_info.export_kind_global) {
                    default_value = cells[record.slot];
                }
            }
        }
        if (!value_module.is_object(default_value)) {
            continue;
        }
        for (exports) |*record| {
            const name = program_info.export_name_of(record);
            if (std.mem.eql(u8, name, "default")) {
                continue;
            }
            if (record.kind != program_info.export_kind_global) {
                continue;
            }
            assert(record.slot < cells.len);
            if (cells[record.slot] == value_module.empty_value) {
                continue;
            }
            const key = define.key_of(rt, name);
            var descriptor: object.PropertyDescriptor = .{};
            var value: Value = undefined_value;
            if (try object.get_own_property(rt, default_value, key, &descriptor)) {
                value = try object.get_property(rt, default_value, key);
            }
            cells[record.slot] = value;
        }
    }
    return undefined_value;
}

//
// Fills node:path/posix's or node:path/win32's exports from node:path: the half named
// `half_name` as the default export, and each other export name from the half's property of
// that name, as destructuring the half does, so the module's functions are the half's own.
//
pub fn evaluate_path_half(rt: *Runtime, index: u64, half_name: []const u8) Thrown!void {
    assert(half_name.len > 0);
    const half = try dependency_export(rt, index, 0, half_name);
    assert(value_module.is_object(half));
    const exports = program_info.exports_of(module_records.info_of(rt, index));
    assert(exports.len > 1);
    for (exports) |*record| {
        const name = program_info.export_name_of(record);
        if (std.mem.eql(u8, name, "default")) {
            try set_export(rt, index, name, half);
        } else {
            try set_export(rt, index, name, try property_of(rt, half, name));
        }
    }
}

//
// Fills node:timers' exports: the global timer functions, so a timer from either runs in the
// same order, and promises from node:timers/promises, with the default export an object
// holding them in node's order. Node's deprecated active, enroll, unenroll and _unrefActive
// (DEP0095, DEP0096, DEP0126, DEP0127) are left out.
//
pub fn evaluate_timers(rt: *Runtime, index: u64) Thrown!void {
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    const promises = try dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(promises));
    const names = [_][]const u8{
        "setTimeout", "clearTimeout", "setInterval",
        "clearInterval", "setImmediate", "clearImmediate",
    };
    var functions: [names.len]Value = undefined;
    for (names, 0..) |name, position| {
        functions[position] = try property_of(rt, global, name);
        assert(value_module.is_object(functions[position]));
        try set_export(rt, index, name, functions[position]);
    }
    try set_export(rt, index, "promises", promises);
    const timers = object.create_plain_object(rt);
    try set_export(rt, index, "default", timers);
    const order = [_]usize{ 0, 1, 4, 5, 2, 3 };
    for (order) |position| {
        define_enumerable(rt, timers, names[position], functions[position]);
    }
    define_enumerable(rt, timers, "promises", promises);
}

//
// Fills node:util/types' exports from node:internal/util/types, as lib/util/types.js gives
// that module's exports: each check as a named export, from the checks object that module's
// default export is, and a default export object holding the same checks in the same order
// and with the same attributes, without isNativeError, which node deprecates (DEP0197). In
// node the two are one object; jsn makes a second one for the departure.
//
pub fn evaluate_util_types(rt: *Runtime, index: u64) Thrown!void {
    const types = try dependency_export(rt, index, 0, "default");
    assert(value_module.is_object(types));
    const made = object.create_plain_object(rt);
    try set_export(rt, index, "default", made);
    const exports = program_info.exports_of(module_records.info_of(rt, index));
    assert(exports.len > 1);
    for (exports) |*record| {
        const name = program_info.export_name_of(record);
        if (std.mem.eql(u8, name, "default")) {
            continue;
        }
        const check = try property_of(rt, types, name);
        assert(value_module.is_object(check));
        try set_export(rt, index, name, check);
    }
    for (node_util_types.checks) |check| {
        if (std.mem.eql(u8, check.name, "isNativeError")) {
            continue;
        }
        const made_check = try property_of(rt, types, check.name);
        assert(value_module.is_object(made_check));
        define.define_value(rt, made, check.name, made_check, node_util_types.attributes_of(check.name));
    }
}

test {
    _ = @import("node-modules.test.zig");
    _ = @import("node-argument-checks.test.zig");
}

//
// Tests node-modules.zig: evaluating native built-in modules against module records made by
// hand, as the linker lays them out, and checking the export cells and globals they fill.
//

const std = @import("std");
const node_dns = @import("node-dns.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_util_types = @import("node-util-types.zig");
const object = @import("../object.zig");
const program_info = @import("../program-info.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const ProgramInfo = program_info.ProgramInfo;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A ProgramInfo followed by its module records, as the linker lays them out, for a program of
// `count` modules.
//
fn Program(comptime count: usize) type {
    return extern struct {
        program: ProgramInfo,
        modules: [count]ModuleInfo,
    };
}

//
// Returns an export record for `name` bound to program cell `slot`.
//
fn export_record(name: []const u8, slot: u64) ExportInfo {
    return .{
        .name_address = @intFromPtr(name.ptr),
        .name_length = name.len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = slot,
    };
}

//
// Returns a module record for the module at `path`, with the export records and requested
// module indexes given, which must outlive the test.
//
fn module_info(path: []const u8, exports: []const ExportInfo, requested: []const u64) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = @intFromPtr(requested.ptr),
        .requested_module_count = requested.len,
        .environment_cell_address = 0,
        .exports_address = @intFromPtr(exports.ptr),
        .export_count = exports.len,
    };
}

//
// Points the runtime at `program` and its global cells and makes its module records. The
// caller deinits the module records before the runtime.
//
fn install_program(rt: *Runtime, program: *ProgramInfo, globals: []u64) void {
    program.globals_address = @intFromPtr(globals.ptr);
    program.globals_count = globals.len;
    rt.program = program;
    module_records.init_module_records(rt);
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

test "evaluate_native_module fills the colors default export" {
    //
    // node:internal/util/colors exports one object: every color name empty, hasColors false,
    // shouldColorize returning false and refresh returning undefined, each property writable,
    // enumerable and configurable as an object literal makes them.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const exports = [_]ExportInfo{export_record("default", 0)};
    var program: Program(1) = .{
        .program = .{
            .module_count = 1,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{module_info("node:internal/util/colors", &exports, &.{})},
    };
    var globals = [_]u64{value_module.empty_value};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const result = try node_modules.evaluate_native_module(rt, 0);
    try testing.expectEqual(value_module.undefined_value, result);
    const colors = globals[0];
    try testing.expect(value_module.is_object(colors));
    const names = [_][]const u8{
        "blue", "green", "white", "yellow", "red", "gray", "clear", "reset",
    };
    for (names) |name| {
        const value = try property(rt, colors, name);
        try testing.expect(string.equals_latin1(rt, value, ""));
    }
    try testing.expectEqual(value_module.false_value, try property(rt, colors, "hasColors"));
    const should_colorize = try property(rt, colors, "shouldColorize");
    const answer = try function.call(rt, should_colorize, colors, &.{value_module.undefined_value});
    try testing.expectEqual(value_module.false_value, answer);
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(
        try property(rt, should_colorize, "length"),
    ));
    const refresh = try property(rt, colors, "refresh");
    const refreshed = try function.call(rt, refresh, colors, &.{});
    try testing.expectEqual(value_module.undefined_value, refreshed);
    var descriptor: object.PropertyDescriptor = .{};
    const blue_key = define.key_of(rt, "blue");
    const found = object.ordinary_get_own_property(rt, colors, blue_key, &descriptor);
    try testing.expect(found);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
}

test "evaluate_native_module fills path/posix exports from node:path" {
    //
    // node:path/posix takes the posix object from its node:path dependency as its default
    // export and each named export from the object's property of that name, so the values are
    // the half's own.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const half = object.create_plain_object(rt);
    const resolve = object.create_plain_object(rt);
    define.define_value(rt, half, "resolve", resolve, 7);
    define.define_value(rt, half, "sep", test_runtime.text(rt, "/"), 7);
    define.define_value(rt, half, "posix", half, 7);
    const path_exports = [_]ExportInfo{export_record("posix", 0)};
    const posix_exports = [_]ExportInfo{
        export_record("default", 1),
        export_record("resolve", 2),
        export_record("sep", 3),
        export_record("posix", 4),
    };
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:path", &path_exports, &.{}),
            module_info("node:path/posix", &posix_exports, &requested),
        },
    };
    var globals = [_]u64{half} ++ [_]u64{value_module.empty_value} ** 4;
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    try testing.expectEqual(half, globals[1]);
    try testing.expectEqual(resolve, globals[2]);
    try testing.expect(string.equals_latin1(rt, globals[3], "/"));
    try testing.expectEqual(half, globals[4]);
}

test "evaluate_native_module defines the Buffer global" {
    //
    // node:internal/globals/buffer defines Buffer on the global object from node:buffer's
    // export, writable, not enumerable and configurable, and atob and btoa, enumerable as
    // well, and exports nothing itself.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const buffer = object.create_plain_object(rt);
    const atob = object.create_plain_object(rt);
    const btoa = object.create_plain_object(rt);
    const buffer_exports = [_]ExportInfo{ export_record("Buffer", 0), export_record("atob", 1), export_record("btoa", 2) };
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:buffer", &buffer_exports, &.{}),
            module_info("node:internal/globals/buffer", &.{}, &requested),
        },
    };
    var globals = [_]u64{ buffer, atob, btoa };
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(buffer, try property(rt, global, "Buffer"));
    try testing.expectEqual(atob, try property(rt, global, "atob"));
    try testing.expectEqual(btoa, try property(rt, global, "btoa"));
    var atob_descriptor: object.PropertyDescriptor = .{};
    try testing.expect(object.ordinary_get_own_property(rt, global, define.key_of(rt, "atob"), &atob_descriptor));
    try testing.expect(atob_descriptor.fields & object.descriptor_field.enumerable != 0);
    var descriptor: object.PropertyDescriptor = .{};
    const buffer_key = define.key_of(rt, "Buffer");
    const found = object.ordinary_get_own_property(rt, global, buffer_key, &descriptor);
    try testing.expect(found);
    try testing.expect(descriptor.fields & object.descriptor_field.writable != 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable != 0);
}

test "evaluate_native_module fills timers exports from the globals" {
    //
    // node:timers gives the global timer functions as named exports and in its default object,
    // with promises from node:timers/promises, in node's order in the default object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const promises = object.create_plain_object(rt);
    const promises_exports = [_]ExportInfo{export_record("default", 0)};
    const timers_exports = [_]ExportInfo{
        export_record("default", 1),
        export_record("setTimeout", 2),
        export_record("clearTimeout", 3),
        export_record("setInterval", 4),
        export_record("clearInterval", 5),
        export_record("setImmediate", 6),
        export_record("clearImmediate", 7),
        export_record("promises", 8),
    };
    const requested = [_]u64{0};
    var program: Program(2) = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:timers/promises", &promises_exports, &.{}),
            module_info("node:timers", &timers_exports, &requested),
        },
    };
    var globals = [_]u64{promises} ++ [_]u64{value_module.empty_value} ** 8;
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(try property(rt, global, "setTimeout"), globals[2]);
    try testing.expectEqual(try property(rt, global, "clearImmediate"), globals[7]);
    try testing.expectEqual(promises, globals[8]);
    const timers = globals[1];
    try testing.expectEqual(globals[2], try property(rt, timers, "setTimeout"));
    try testing.expectEqual(promises, try property(rt, timers, "promises"));
}

test "evaluate_native_module fills module and util/types exports" {
    //
    // node:module takes its values from the CommonJS loader and puts Module, createRequire and
    // isBuiltin on the Module class, with the source map settings functions the process
    // global gives; node:util/types takes each check from the checks object
    // and makes a default object holding the same checks.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const module_class = object.create_plain_object(rt);
    const builtin_modules = object.create_plain_object(rt);
    const create_require = object.create_plain_object(rt);
    const is_builtin = object.create_plain_object(rt);
    const types = object.create_plain_object(rt);
    const is_map = object.create_plain_object(rt);
    for (node_util_types.checks) |check| {
        const made = if (std.mem.eql(u8, check.name, "isMap")) is_map else object.create_plain_object(rt);
        define.define_value(rt, types, check.name, made, 7);
    }
    const get_support = object.create_plain_object(rt);
    const set_support = object.create_plain_object(rt);
    const commonjs_exports = [_]ExportInfo{
        export_record("Module", 0),
        export_record("builtinModules", 1),
        export_record("createRequire", 2),
        export_record("isBuiltin", 3),
    };
    const module_exports = [_]ExportInfo{
        export_record("default", 4),
        export_record("Module", 5),
        export_record("builtinModules", 6),
        export_record("createRequire", 7),
        export_record("isBuiltin", 8),
        export_record("getSourceMapsSupport", 12),
        export_record("setSourceMapsSupport", 13),
        export_record("syncBuiltinESMExports", 16),
        export_record("SourceMap", 17),
        export_record("findSourceMap", 18),
        export_record("constants", 24),
        export_record("enableCompileCache", 25),
        export_record("flushCompileCache", 26),
        export_record("getCompileCacheDir", 27),
        export_record("registerHooks", 28),
        export_record("findPackageJSON", 29),
    };
    const types_exports = [_]ExportInfo{export_record("default", 9)};
    const util_types_exports = [_]ExportInfo{
        export_record("default", 10),
        export_record("isMap", 11),
    };
    const process_exports = [_]ExportInfo{
        export_record("getSourceMapsSupport", 14),
        export_record("setSourceMapsSupport", 15),
        export_record("default", 20),
    };
    const errors_exports = [_]ExportInfo{
        export_record("validateObject", 19),
        export_record("validateFunction", 21),
        export_record("validateString", 30),
        export_record("codes", 31),
    };
    const os_exports = [_]ExportInfo{export_record("tmpdir", 22)};
    const path_exports = [_]ExportInfo{export_record("join", 23)};
    const requested_commonjs = [_]u64{ 0, 4, 5, 6, 7 };
    const requested_types = [_]u64{2};
    var program: Program(8) = .{
        .program = .{
            .module_count = 8,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:internal/commonjs", &commonjs_exports, &.{}),
            module_info("node:module", &module_exports, &requested_commonjs),
            module_info("node:internal/util/types", &types_exports, &.{}),
            module_info("node:util/types", &util_types_exports, &requested_types),
            module_info("node:internal/globals/process", &process_exports, &.{}),
            module_info("node:internal/errors", &errors_exports, &.{}),
            module_info("node:os", &os_exports, &.{}),
            module_info("node:path", &path_exports, &.{}),
        },
    };
    var globals = [_]u64{
        module_class, builtin_modules, create_require, is_builtin,
        value_module.empty_value, value_module.empty_value, value_module.empty_value,
        value_module.empty_value, value_module.empty_value, types,
        value_module.empty_value, value_module.empty_value,
        value_module.empty_value, value_module.empty_value, get_support, set_support,
        value_module.empty_value, value_module.empty_value, value_module.empty_value,
        object.create_plain_object(rt), object.create_plain_object(rt),
        object.create_plain_object(rt), object.create_plain_object(rt),
        object.create_plain_object(rt), value_module.empty_value, value_module.empty_value,
        value_module.empty_value, value_module.empty_value, value_module.empty_value,
        value_module.empty_value, object.create_plain_object(rt), object.create_plain_object(rt),
        object.create_plain_object(rt), object.create_plain_object(rt),
        object.create_plain_object(rt), object.create_plain_object(rt),
        object.create_plain_object(rt), object.create_plain_object(rt),
    };
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    _ = try node_modules.evaluate_native_module(rt, 1);
    try testing.expectEqual(module_class, globals[4]);
    try testing.expectEqual(module_class, globals[5]);
    try testing.expectEqual(builtin_modules, globals[6]);
    try testing.expectEqual(create_require, globals[7]);
    try testing.expectEqual(is_builtin, globals[8]);
    try testing.expectEqual(module_class, try property(rt, module_class, "Module"));
    try testing.expectEqual(create_require, try property(rt, module_class, "createRequire"));
    try testing.expectEqual(is_builtin, try property(rt, module_class, "isBuiltin"));
    try testing.expectEqual(get_support, globals[12]);
    try testing.expectEqual(set_support, globals[13]);
    try testing.expectEqual(get_support, try property(rt, module_class, "getSourceMapsSupport"));
    try testing.expectEqual(globals[29], try property(rt, module_class, "findPackageJSON"));

    _ = try node_modules.evaluate_native_module(rt, 3);
    try testing.expectEqual(is_map, globals[11]);
    try testing.expectEqual(is_map, try property(rt, globals[10], "isMap"));
    try testing.expect(globals[10] != types);
    // The default object holds the checks in node's order, without isNativeError.
    const default_keys = try node_shared.call_method(rt, try node_shared.read_global(rt, "Object"), "keys", &.{globals[10]});
    try testing.expectEqual(@as(u64, node_util_types.checks.len - 1), try node_shared.array_length(rt, default_keys));
    try testing.expectEqual(value_module.undefined_value, try property(rt, globals[10], "isNativeError"));

    // syncBuiltinESMExports sets each named export from the default object's own property:
    // the class holds Module but no builtinModules, util/types keeps isMap, and the
    // internal module is left alone.
    const sync = try property(rt, module_class, "syncBuiltinESMExports");
    _ = try function.call(rt, sync, value_module.undefined_value, &.{});
    try testing.expectEqual(module_class, globals[5]);
    try testing.expectEqual(value_module.undefined_value, globals[6]);
    try testing.expectEqual(is_map, globals[11]);
    try testing.expectEqual(builtin_modules, globals[1]);
}

//
// Every native built-in module, evaluated in one test runtime from the module table the
// compiler uses (src/lib/node-modules.zig), so a test can drive a module's exports the way a
// compiled program does. The records are laid out as the linker lays them out: one module per
// table entry, one global cell per export, requested modules in dependency order. Modules
// evaluate in dependency order, each once, as a program importing all of them would run them.
//
pub const NativeModules = struct {
    program: Program(82),
    exports: [][]ExportInfo,
    requested: [][]u64,
    globals: []u64,
    evaluated: []bool,

    //
    // Builds the records from the table, points `rt` at them and evaluates every module.
    // The struct must not move between init and deinit, because the runtime holds addresses
    // into it.
    //
    pub fn init(self: *NativeModules, rt: *Runtime) !void {
        const allocator = testing.allocator;
        // node:dns keeps its state for the runtime it was made for, by address, and a
        // test runtime can reuse the address of an earlier test's, so the state is
        // dropped first.
        node_dns.shared_runtime = null;
        comptime std.debug.assert(table_modules.len == 82);
        self.exports = try allocator.alloc([]ExportInfo, table_modules.len);
        errdefer allocator.free(self.exports);
        self.requested = try allocator.alloc([]u64, table_modules.len);
        errdefer allocator.free(self.requested);
        self.evaluated = try allocator.alloc(bool, table_modules.len);
        errdefer allocator.free(self.evaluated);
        var slot: u64 = 0;
        for (table_modules) |entry| {
            slot += entry.exports.len;
        }
        self.globals = try allocator.alloc(u64, slot);
        errdefer allocator.free(self.globals);
        @memset(self.globals, value_module.empty_value);
        @memset(self.evaluated, false);
        slot = 0;
        for (table_modules, 0..) |entry, index| {
            const records = try allocator.alloc(ExportInfo, entry.exports.len);
            self.exports[index] = records;
            for (entry.exports, 0..) |name, position| {
                records[position] = export_record(name, slot);
                slot += 1;
            }
            const dependencies = try allocator.alloc(u64, entry.dependencies.len);
            self.requested[index] = dependencies;
            for (entry.dependencies, 0..) |specifier, position| {
                dependencies[position] = index_of_path(specifier).?;
            }
            self.program.modules[index] = module_info(entry.path, records, dependencies);
        }
        self.program.program = .{
            .module_count = table_modules.len,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        };
        self.program.program.globals_address = @intFromPtr(self.globals.ptr);
        self.program.program.globals_count = self.globals.len;
        rt.program = &self.program.program;
        module_records.init_module_records(rt);
        for (0..table_modules.len) |index| {
            try self.evaluate(rt, index);
        }
    }

    //
    // Evaluates the module at `index` after its dependencies, once.
    //
    fn evaluate(self: *NativeModules, rt: *Runtime, index: usize) !void {
        if (self.evaluated[index]) {
            return;
        }
        self.evaluated[index] = true;
        for (self.requested[index]) |dependency| {
            try self.evaluate(rt, @intCast(dependency));
        }
        _ = try node_modules.evaluate_native_module(rt, index);
        const record = module_records.record_of(rt, index);
        record.status = .evaluated;
        record.cycle_root = index;
    }

    //
    // Frees the records and the module records of `rt`. Call before the runtime deinits.
    //
    pub fn deinit(self: *NativeModules, rt: *Runtime) void {
        module_records.deinit_module_records(rt);
        const allocator = testing.allocator;
        for (self.exports) |records| {
            allocator.free(records);
        }
        for (self.requested) |dependencies| {
            allocator.free(dependencies);
        }
        allocator.free(self.exports);
        allocator.free(self.requested);
        allocator.free(self.globals);
        allocator.free(self.evaluated);
    }

    //
    // Returns export `name` of the module at `path`, such as "default" of "node:fs".
    //
    pub fn export_of(self: *NativeModules, path: []const u8, name: []const u8) Value {
        const index = index_of_path(path).?;
        for (table_modules[index].exports, 0..) |export_name, position| {
            if (std.mem.eql(u8, export_name, name)) {
                const slot = self.exports[index][position].slot;
                return self.globals[slot];
            }
        }
        std.debug.panic("module {s} exports no {s}", .{ path, name });
    }
};


//
// Returns the index in table_modules of the module at `path`, or null.
//
fn index_of_path(path: []const u8) ?usize {
    for (table_modules, 0..) |entry, index| {
        if (std.mem.eql(u8, entry.path, path)) {
            return index;
        }
    }
    return null;
}

test "every native module evaluates and fills its export cells" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    for (modules.globals) |cell| {
        try testing.expect(cell != value_module.empty_value);
    }
    const fs = modules.export_of("node:fs", "default");
    try testing.expect(value_module.is_object(fs));
    try testing.expectEqual(undefined_value, try property(rt, fs, "default"));
}

//
// The module table of src/lib/node-modules.zig, copied here because a runtime test
// cannot import outside src/runtime/: each module path, its export names in cell
// order and its dependency paths in order. The evaluate-every-module test fails if
// this copy and the runtime disagree.
//
const table_modules = [_]struct {
    path: []const u8,
    exports: []const []const u8,
    dependencies: []const []const u8,
}{
    .{ .path = "node:assert", .exports = &.{ "default", "Assert", "AssertionError", "deepEqual",
        "deepStrictEqual", "doesNotMatch", "doesNotReject", "doesNotThrow", "equal", "fail",
        "ifError", "match", "notDeepEqual", "notDeepStrictEqual", "notEqual", "notStrictEqual",
        "ok", "partialDeepStrictEqual", "rejects", "strict", "strictEqual", "throws" },
        .dependencies = &.{ "node:internal/errors", "node:internal/assert/myers_diff",
        "node:internal/util/comparisons", "node:internal/util/colors", "node:internal/util/types",
        "node:internal/globals/process" } },
    .{ .path = "node:assert/strict", .exports = &.{ "default", "Assert", "AssertionError",
        "deepEqual", "deepStrictEqual", "doesNotMatch", "doesNotReject", "doesNotThrow", "equal",
        "fail", "ifError", "match", "notDeepEqual", "notDeepStrictEqual", "notEqual",
        "notStrictEqual", "ok", "partialDeepStrictEqual", "rejects", "strict", "strictEqual",
        "throws" }, .dependencies = &.{ "node:assert" } },
    .{ .path = "node:buffer", .exports = &.{ "default", "Buffer", "transcode", "isUtf8", "isAscii",
        "isLatin1", "kMaxLength", "kStringMaxLength", "btoa", "atob", "constants", "Blob",
        "resolveObjectURL", "File" }, .dependencies = &.{ "node:internal/primordials",
        "node:internal/buffer-binding", "node:util/types", "node:util", "node:internal/errors",
        "node:internal/buffer", "node:internal/globals/web-streams" } },
    .{ .path = "node:child_process", .exports = &.{ "default", "_forkChild", "ChildProcess",
        "exec", "execFile", "execFileSync", "execSync", "fork", "spawn", "spawnSync" },
        .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:events",
        "node:internal/globals/process", "node:url" } },
    .{ .path = "node:cluster", .exports = &.{ "default", "isWorker", "isPrimary", "Worker",
        "workers", "settings", "SCHED_NONE", "SCHED_RR", "schedulingPolicy", "setupPrimary",
        "fork", "disconnect", "worker", "_setupWorker", "_getServer" }, .dependencies = &.{
        "node:internal/errors", "node:events", "node:child_process",
        "node:internal/globals/process", "node:path" } },
    .{ .path = "node:diagnostics_channel", .exports = &.{ "default", "channel",
        "hasSubscribers", "subscribe", "tracingChannel", "unsubscribe", "boundedChannel",
        "Channel", "BoundedChannel" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/globals/process" } },
    .{ .path = "node:console", .exports = &.{ "default", "log", "info", "debug", "warn", "error",
        "dir", "time", "timeEnd", "timeLog", "trace", "assert", "clear", "count", "countReset",
        "group", "groupEnd", "table", "dirxml", "groupCollapsed", "Console", "profile",
        "profileEnd", "timeStamp", "context", "createTask" }, .dependencies = &.{  } },
    .{ .path = "node:crypto", .exports = &.{ "default", "argon2", "argon2Sync", "checkPrime",
        "checkPrimeSync", "createCipheriv", "createDecipheriv", "createDiffieHellman",
        "createDiffieHellmanGroup", "createECDH", "createHash", "createHmac", "createMac",
        "createPrivateKey", "createPublicKey", "createSecretKey", "createSign", "createVerify",
        "diffieHellman", "generatePrime", "generatePrimeSync", "getCiphers", "getCipherInfo",
        "getCurves", "getDiffieHellman", "getHashes", "getMacs", "hkdf", "hkdfSync", "parsePKCS12",
        "pbkdf2", "pbkdf2Sync", "generateKeyPair", "generateKeyPairSync", "generateKey",
        "generateKeySync", "privateDecrypt", "privateEncrypt", "publicDecrypt", "publicEncrypt",
        "randomBytes", "randomFill", "randomFillSync", "randomInt", "randomUUID", "randomUUIDv7",
        "scrypt", "scryptSync", "sign", "setEngine", "timingSafeEqual", "getFips", "setFips",
        "verify", "hash", "encapsulate", "decapsulate", "Certificate", "Cipheriv", "Decipheriv",
        "DiffieHellman", "DiffieHellmanGroup", "ECDH", "Hash", "Hmac", "KeyObject", "Sign",
        "Verify", "X509Certificate", "secureHeapUsed", "constants", "webcrypto", "subtle",
        "getRandomValues" }, .dependencies = &.{ "node:internal/globals/crypto", "node:buffer",
        "node:stream", "node:internal/globals/process" } },
    .{ .path = "node:async_hooks", .exports = &.{ "default", "AsyncLocalStorage", "createHook",
        "executionAsyncId", "triggerAsyncId", "executionAsyncResource", "asyncWrapProviders",
        "AsyncResource" }, .dependencies = &.{"node:internal/errors"} },
    .{ .path = "node:internal/fixed_queue", .exports = &.{"default"}, .dependencies = &.{} },
    .{ .path = "node:events", .exports = &.{ "default", "EventEmitter",
        "EventEmitterAsyncResource", "errorMonitor", "captureRejectionSymbol",
        "getEventListeners", "listenerCount", "getMaxListeners", "setMaxListeners", "once",
        "on", "addAbortListener", "init", "usingDomains", "captureRejections",
        "defaultMaxListeners" }, .dependencies = &.{ "node:internal/errors",
        "node:async_hooks", "node:internal/fixed_queue" } },
    .{ .path = "node:internal/assert/myers_diff", .exports = &.{ "myersDiff", "printMyersDiff",
        "printSimpleMyersDiff" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/util/colors" } },
    .{ .path = "node:internal/buffer", .exports = &.{ "FastBuffer", "addBufferPrototypeMethods",
        "alignmentPadding", "markAsUntransferable", "isMarkedAsUntransferable",
        "createUnsafeBuffer", "createUnsafeAlignedBuffer", "readUInt16BE", "readUInt32BE",
        "hexSlice", "asciiWrite", "latin1Write", "utf8Write" }, .dependencies = &.{
        "node:internal/primordials", "node:internal/buffer-binding", "node:internal/errors",
        "node:util/types" } },
    .{ .path = "node:internal/buffer-binding", .exports = &.{ "encodingsMap", "kMaxLength",
        "kStringMaxLength", "kIsEncodingSymbol", "customInspectSymbol", "atob", "btoa",
        "normalizeEncoding", "lazyDOMException", "utf8Slice", "ucs2Slice", "latin1Slice",
        "asciiSlice", "base64Slice", "base64urlSlice", "hexSlice", "utf8WriteStatic", "ucs2Write",
        "latin1WriteStatic", "asciiWriteStatic", "base64Write", "base64urlWrite", "hexWrite",
        "byteLengthUtf8", "stringLengthUtf8", "isUtf8", "isAscii", "isLatin1", "byteLengthUtf8Fast",
        "compare", "compareOffset", "copy", "fill", "indexOfBuffer", "indexOfNumber",
        "indexOfString", "swap16", "swap32", "swap64", "createUnsafeArrayBuffer",
        "arrayBufferAlignedOffset", "setDetachKey", "ALL_PROPERTIES", "ONLY_ENUMERABLE",
        "getOwnNonIndexProperties" }, .dependencies = &.{"node:internal/errors"} },
    .{ .path = "node:internal/commonjs", .exports = &.{ "registerRequires", "builtinModules",
        "Module", "nodeModulePaths", "default", "isBuiltin", "createRequire", "registerWorkers" },
        .dependencies = &.{
        "node:path" } },
    .{ .path = "node:internal/encoding", .exports = &.{ "getEncodingFromLabel", "getUtf8Decoder",
        "TextDecoder", "TextEncoder" }, .dependencies = &.{ "node:internal/buffer",
        "node:internal/errors", "node:internal/encoding/single-byte", "node:internal/encoding/util",
        "node:internal/util/types" } },
    .{ .path = "node:internal/encoding/single-byte", .exports = &.{ "isSinglebyteEncoding",
        "createSinglebyteDecoder", "getEncoding" }, .dependencies = &.{
        "node:internal/buffer-binding", "node:internal/buffer", "node:internal/errors" } },
    .{ .path = "node:internal/encoding/util", .exports = &.{ "unfinishedBytesUtf8",
        "mergePrefixUtf8" }, .dependencies = &.{} },
    .{ .path = "node:internal/errors", .exports = &.{ "describeReceived", "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE", "ERR_UNHANDLED_ERROR", "ERR_MISSING_ARGS", "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR", "ERR_ENCODING_NOT_SUPPORTED", "ERR_ENCODING_INVALID_ENCODED_DATA", "ERR_FALSY_VALUE_REJECTION", "ERR_INVALID_MIME_SYNTAX", "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", "ERR_PARSE_ARGS_UNKNOWN_OPTION", "ERR_THROTTLED", "ERR_BUFFER_OUT_OF_BOUNDS", "ERR_INVALID_BUFFER_SIZE", "ERR_INVALID_STATE", "genericNodeError", "validateBuffer", "ERR_UNKNOWN_ENCODING", "AbortError", "validateNumber", "validateInteger", "validateString", "validateOneOf", "validateArray", "validateStringArray", "validateBooleanArray", "validateUnion", "validateBoolean", "validateFunction", "kValidateObjectNone", "kValidateObjectAllowNullable", "kValidateObjectAllowArray", "kValidateObjectAllowFunction", "kValidateObjectAllowObjects", "kValidateObjectAllowObjectsAndNull", "validateObject", "validateAbortSignal", "validateThisInternalField", "validateUint32", "isErrorStackTraceLimitWritable", "kEnhanceStackBeforeInspector", "ERR_INVALID_RETURN_VALUE", "ERR_CONSTRUCT_CALL_REQUIRED", "ERR_AMBIGUOUS_ARGUMENT", "ERR_PERFORMANCE_INVALID_TIMESTAMP", "ERR_PERFORMANCE_MEASURE_INVALID_OPTIONS", "inspect", "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION", "ERR_TRACE_EVENTS_CATEGORY_REQUIRED", "ERR_WORKER_MESSAGING_ERRORED", "ERR_WORKER_MESSAGING_FAILED", "ERR_WORKER_MESSAGING_SAME_THREAD", "ERR_WORKER_MESSAGING_TIMEOUT", "ERR_SOCKET_ALREADY_BOUND", "ERR_SOCKET_BAD_BUFFER_SIZE", "ERR_SOCKET_BAD_PORT", "ERR_SOCKET_BAD_TYPE", "ERR_SOCKET_DGRAM_IS_CONNECTED", "ERR_SOCKET_DGRAM_NOT_CONNECTED", "ERR_SOCKET_DGRAM_NOT_RUNNING", "ERR_IP_BLOCKED", "ERR_INVALID_FD_TYPE", "ERR_INVALID_MODULE_SPECIFIER", "ERR_MODULE_NOT_FOUND", "ERR_UNSUPPORTED_DIR_IMPORT", "ERR_UNSUPPORTED_RESOLVE_REQUEST", "ERR_IPC_CHANNEL_CLOSED", "ERR_IPC_DISCONNECTED", "ERR_INVALID_HANDLE_TYPE", "ERR_WORKER_NOT_RUNNING", "ERR_WORKER_PATH", "ERR_WORKER_UNSERIALIZABLE_ERROR", "ERR_WORKER_INIT_FAILED", "ERR_WORKER_INVALID_EXEC_ARGV", "ERR_NOT_BUILDING_SNAPSHOT", "ERR_BUFFER_TOO_LARGE", "ERR_TRAILING_JUNK_AFTER_STREAM_END", "ERR_BROTLI_INVALID_PARAM", "ERR_ZSTD_INVALID_PARAM", "codes", "aggregateTwoErrors", "NodeAggregateError", "ConnResetException", "DNSException", "determineSpecificType", "ErrnoException", "ExceptionWithHostPort", "fatalExceptionStackEnhancers", "formatList", "hideStackFrames", "isStackOverflowError", "kIsNodeError", "SystemError", "uvErrmapGet", "UVException", "UVExceptionWithHostPort" }, .dependencies = &.{  } },
    .{ .path = "node:internal/globals/abort", .exports = &.{ "AbortController", "AbortSignal",
        "ClonedAbortSignal", "abortSignal", "aborted", "transferableAbortSignal",
        "transferableAbortController" }, .dependencies = &.{ "node:internal/globals/dom-exception",
        "node:internal/globals/event-target", "node:internal/errors", "node:events" } },
    .{ .path = "node:internal/globals/fetch", .exports = &.{ "Headers", "FormData", "Response", "Request", "fetch", "WebSocket" },
        .dependencies = &.{ "node:internal/errors", "node:util", "node:internal/globals/web-streams", "node:stream", "node:stream/web", "node:internal/encoding", "node:internal/globals/url", "node:buffer", "node:assert", "node:events", "node:internal/globals/abort", "node:zlib", "node:http", "node:perf_hooks", "node:crypto", "node:net", "node:async_hooks", "node:diagnostics_channel", "node:querystring" } },
    .{ .path = "node:internal/globals/buffer", .exports = &.{  }, .dependencies = &.{ "node:buffer"
        } },
    .{ .path = "node:internal/globals/crypto", .exports = &.{ "default", "Crypto", "SubtleCrypto",
        "CryptoKey", "sharedState" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/globals/dom-exception" } },
    .{ .path = "node:internal/globals/bun", .exports = &.{ "default" }, .dependencies = &.{
        "node:internal/globals/process", "node:buffer", "node:url", "node:zlib",
        "node:internal/globals/web-streams", "node:internal/globals/fetch", "node:util",
        "node:crypto" } },
    .{ .path = "node:internal/globals/clone", .exports = &.{ "structuredClone" }, .dependencies =
        &.{ "node:internal/globals/dom-exception", "node:internal/errors" } },
    .{ .path = "node:internal/globals/dom-exception", .exports = &.{ "default", "DOMException",
        "QuotaExceededError" },
        .dependencies = &.{  } },
    .{ .path = "node:internal/globals/encoding", .exports = &.{}, .dependencies = &.{
        "node:internal/encoding" } },
    .{ .path = "node:internal/globals/event-target", .exports = &.{ "Event", "CustomEvent",
        "EventTarget", "NodeEventTarget", "defineEventHandler", "initEventTarget",
        "initNodeEventTarget", "kCreateEvent", "kNewListener", "kTrustEvent", "kRemoveListener",
        "kEvents", "kIsBeingDispatched", "kTarget", "kWeakHandler", "kResistStopPropagation",
        "isEventTarget", "ErrorEvent", "MessageEvent", "CloseEvent", "createFastMessageEvent" }, .dependencies = &.{
        "node:internal/errors", "node:events", "node:internal/globals/process" } },
    .{ .path = "node:internal/globals/messaging", .exports = &.{ "MessageChannel", "MessagePort",
        "BroadcastChannel", "NodeEventTarget", "markAsUncloneable", "moveMessagePortToContext",
        "receiveMessageOnPort" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/globals/event-target", "node:internal/globals/dom-exception",
        "node:internal/globals/clone" } },
    .{ .path = "node:internal/globals/navigator", .exports = &.{ "Navigator", "navigator",
        "Lock", "LockManager", "locks" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/globals/dom-exception", "node:diagnostics_channel" } },
    .{ .path = "node:internal/globals/performance", .exports = &.{ "Performance",
        "PerformanceEntry", "PerformanceMark", "PerformanceMeasure", "PerformanceObserver",
        "PerformanceObserverEntryList", "PerformanceResourceTiming", "monitorEventLoopDelay",
        "eventLoopUtilization", "timerify", "createHistogram", "createSlidingWindowHistogram",
        "importHistogram", "performance", "constants" }, .dependencies = &.{
        "node:internal/errors", "node:internal/globals/event-target",
        "node:internal/globals/dom-exception", "node:internal/globals/clone",
        "node:internal/histogram" } },
    .{ .path = "node:internal/globals/process", .exports = &.{ "default", "getSourceMapsSupport",
        "setSourceMapsSupport", "setGetStdin" }, .dependencies = &.{
        "node:events", "node:internal/errors", "node:internal/process/warning",
        "node:internal/process/finalization" } },
    .{ .path = "node:internal/globals/stdin", .exports = &.{}, .dependencies = &.{
        "node:internal/globals/process", "node:internal/errors", "node:buffer", "node:stream",
        "node:tty", "node:fs" } },
    .{ .path = "node:tty", .exports = &.{ "default", "isatty", "ReadStream", "WriteStream" },
        .dependencies = &.{ "node:internal/errors", "node:stream", "node:buffer" } },
    .{ .path = "node:internal/globals/url", .exports = &.{ "URL", "URLPattern", "URLSearchParams" },
        .dependencies = &.{ "node:internal/errors", "node:internal/globals/web-streams" } },
    .{ .path = "node:internal/globals/web-streams", .exports = &.{ "ReadableStream",
        "ReadableStreamDefaultReader", "ReadableStreamBYOBReader", "ReadableStreamBYOBRequest",
        "ReadableByteStreamController", "ReadableStreamDefaultController", "WritableStream",
        "WritableStreamDefaultWriter", "WritableStreamDefaultController", "TransformStream",
        "TransformStreamDefaultController", "ByteLengthQueuingStrategy", "CountQueuingStrategy",
        "TextEncoderStream", "TextDecoderStream", "Blob", "File", "CompressionStream",
        "DecompressionStream", "createObjectURL", "revokeObjectURL", "resolveObjectURL" },
        .dependencies = &.{ "node:internal/errors", "node:internal/encoding",
        "node:internal/globals/abort" } },
    .{ .path = "node:internal/globals/webstorage", .exports = &.{"Storage"}, .dependencies = &.{
        "node:internal/globals/dom-exception" } },
    .{ .path = "node:internal/histogram", .exports = &.{ "Histogram", "RecordableHistogram",
        "SlidingWindowHistogram", "ClonedHistogram", "ClonedRecordableHistogram", "isHistogram",
        "kDestroy", "kHandle", "kMaxInt64", "kSkipThrow", "createHistogram",
        "createSlidingWindowHistogram", "importHistogram", "validateHistogramOptions" },
        .dependencies = &.{ "node:internal/errors" } },
    .{ .path = "node:internal/mime", .exports = &.{ "MIMEParams", "MIMEType" }, .dependencies = &.{
        "node:internal/errors" } },
    .{ .path = "node:internal/primordials", .exports = &.{ "default" }, .dependencies = &.{  } },
    .{ .path = "node:internal/typescript-decorators", .exports = &.{ "prepare", "superclass", "checkSuperclass", "decorate",
        "initialize", "startInstance", "endInstance", "finishClass", "privateMethod", "privateGet",
        "privateSet" }, .dependencies = &.{  } },
    .{ .path = "node:internal/util/colors", .exports = &.{ "default" }, .dependencies = &.{  } },
    .{ .path = "node:internal/util/comparisons", .exports = &.{ "isDeepEqual", "isDeepStrictEqual",
        "isPartialStrictEqual" }, .dependencies = &.{ "node:internal/primordials",
        "node:internal/util/types" } },
    .{ .path = "node:internal/util/debounce", .exports = &.{ "default" }, .dependencies = &.{
        "node:internal/errors", "node:events", "node:timers" } },
    .{ .path = "node:internal/util/diff", .exports = &.{ "diff" }, .dependencies = &.{
        "node:internal/errors", "node:internal/assert/myers_diff" } },
    .{ .path = "node:internal/util/parse_args/parse_args", .exports = &.{ "parseArgs" },
        .dependencies = &.{ "node:internal/primordials", "node:internal/errors",
        "node:internal/util/parse_args/utils" } },
    .{ .path = "node:internal/util/parse_args/utils", .exports = &.{ "findLongOptionForShort",
        "isLoneLongOption", "isLoneShortOption", "isLongOptionAndValue", "isOptionValue",
        "isOptionLikeValue", "isShortOptionAndValue", "isShortOptionGroup", "useDefaultValueOption",
        "objectGetOwn", "optionsGetOwn" }, .dependencies = &.{ "node:internal/primordials",
        "node:internal/errors" } },
    .{ .path = "node:internal/util/throttle", .exports = &.{ "default" }, .dependencies = &.{
        "node:internal/errors", "node:events", "node:timers" } },
    .{ .path = "node:internal/util/types", .exports = &.{ "default", "isArgumentsObject",
        "isArrayBuffer", "isAsyncFunction", "isBigIntObject", "isBooleanObject", "isDate",
        "isExternal", "isGeneratorFunction", "isGeneratorObject", "isMap", "isMapIterator",
        "isModuleNamespaceObject", "isNativeError", "isNumberObject", "isPromise", "isProxy",
        "isRegExp", "isSet", "isSetIterator", "isSharedArrayBuffer", "isStringObject",
        "isSymbolObject", "isWeakMap", "isWeakSet", "isAnyArrayBuffer", "isBoxedPrimitive",
        "isArrayBufferView", "isDataView", "isTypedArray", "isUint8Array", "isUint8ClampedArray",
        "isUint16Array", "isUint32Array", "isInt8Array", "isInt16Array", "isInt32Array",
        "isFloat16Array", "isFloat32Array", "isFloat64Array", "isBigInt64Array", "isBigUint64Array",
        "isKeyObject", "isCryptoKey" }, .dependencies = &.{  } },
    .{ .path = "node:internal/process/finalization", .exports = &.{"createFinalization"},
        .dependencies = &.{"node:internal/errors"} },
    .{ .path = "node:internal/process/warning", .exports = &.{ "emitWarning", "emitWarningSync",
        "onWarning", "resetForSerialization" }, .dependencies = &.{ "node:internal/errors",
        "node:path" } },
    .{ .path = "node:fs", .exports = &.{ "default", "appendFile", "appendFileSync", "access",
        "accessSync", "chown", "chownSync", "chmod", "chmodSync", "close", "closeSync", "copyFile",
        "copyFileSync", "cp", "cpSync", "createReadStream", "createWriteStream", "existsSync",
        "fchown", "fchownSync", "fchmod", "fchmodSync", "fdatasync", "fdatasyncSync", "fstat",
        "fstatSync", "fsync", "fsyncSync", "ftruncate", "ftruncateSync", "futimes", "futimesSync",
        "glob", "globSync", "lchown", "lchownSync", "lchmod", "lchmodSync", "link", "linkSync",
        "lstat", "lstatSync", "lutimes", "lutimesSync", "mkdir", "mkdirSync", "mkdtemp",
        "mkdtempSync", "mkdtempDisposableSync", "mkstemp", "mkstempSync", "open", "openSync",
        "openAsBlob", "openAsBlobSync", "readdir", "readdirSync", "read", "readSync", "readv",
        "readvSync", "readFile", "readFileSync", "readlink", "readlinkSync", "realpath",
        "realpathSync", "rename", "renameSync", "rm", "rmSync", "rmdir", "rmdirSync", "stat",
        "statfs", "statSync", "statfsSync", "symlink", "symlinkSync", "truncate", "truncateSync",
        "unwatchFile", "unlink", "unlinkSync", "utimes", "utimesSync", "watch", "watchFile",
        "writeFile", "writeFileSync", "write", "writeSync", "writev", "writevSync", "Dirent",
        "Stats", "ReadStream", "WriteStream", "FileReadStream", "FileWriteStream", "Utf8Stream",
        "_toUnixTimestamp", "Dir", "opendir", "opendirSync", "constants", "promises" },
        .dependencies = &.{ "node:internal/errors", "node:buffer", "node:stream", "node:events",
        "node:internal/globals/process", "node:url" } },
    .{ .path = "node:fs/promises", .exports = &.{ "default", "access", "copyFile", "cp", "glob",
        "open", "opendir", "rename", "truncate", "rm", "rmdir", "mkdir", "readdir", "readlink",
        "symlink", "lstat", "stat", "statfs", "link", "unlink", "chmod", "lchmod", "lchown",
        "chown", "utimes", "lutimes", "realpath", "mkdtemp", "mkdtempDisposable", "mkstemp",
        "writeFile", "appendFile", "readFile", "watch", "constants" }, .dependencies = &.{ "node:fs"
        } },
    .{ .path = "node:module", .exports = &.{ "default", "Module", "builtinModules", "createRequire",
        "isBuiltin", "getSourceMapsSupport", "setSourceMapsSupport", "syncBuiltinESMExports",
        "SourceMap", "findSourceMap", "constants", "enableCompileCache", "flushCompileCache",
        "getCompileCacheDir", "registerHooks", "findPackageJSON" }, .dependencies = &.{ "node:internal/commonjs",
        "node:internal/globals/process", "node:internal/errors", "node:os", "node:path" } },
    .{ .path = "node:net", .exports = &.{ "default", "_createServerHandle", "_normalizeArgs",
        "_TransferredBoundSocket", "BlockList", "SocketAddress", "BoundSocket", "connect",
        "createConnection", "createServer", "isIP", "isIPv4", "isIPv6", "Server", "Socket",
        "Stream", "getDefaultAutoSelectFamily", "setDefaultAutoSelectFamily",
        "getDefaultAutoSelectFamilyAttemptTimeout", "setDefaultAutoSelectFamilyAttemptTimeout" },
        .dependencies = &.{ "node:internal/errors", "node:events", "node:buffer", "node:stream",
        "node:internal/globals/process" } },
    .{ .path = "node:dns", .exports = &.{ "default", "lookup", "lookupService", "Resolver",
        "getDefaultResultOrder", "setDefaultResultOrder", "setServers", "ADDRCONFIG", "ALL",
        "V4MAPPED", "NODATA", "FORMERR", "SERVFAIL", "NOTFOUND", "NOTIMP", "REFUSED",
        "BADQUERY", "BADNAME", "BADFAMILY", "BADRESP", "CONNREFUSED", "TIMEOUT", "EOF", "FILE",
        "NOMEM", "DESTRUCTION", "BADSTR", "BADFLAGS", "NONAME", "BADHINTS", "NOTINITIALIZED",
        "LOADIPHLPAPI", "ADDRGETNETWORKPARAMS", "CANCELLED", "getServers", "resolve",
        "resolve4", "resolve6", "resolveAny", "resolveCaa", "resolveCname", "resolveMx",
        "resolveNaptr", "resolveNs", "resolvePtr", "resolveSoa", "resolveSrv", "resolveTlsa",
        "resolveTxt", "reverse", "promises" }, .dependencies = &.{ "node:internal/errors",
        "node:buffer", "node:internal/globals/process" } },
    .{ .path = "node:dgram", .exports = &.{ "default", "createSocket", "Socket" },
        .dependencies = &.{ "node:internal/errors", "node:events", "node:buffer",
        "node:internal/buffer", "node:internal/util/types", "node:internal/globals/process",
        "node:net", "node:dns", "node:util", "node:diagnostics_channel" } },
    .{ .path = "node:http", .exports = &.{ "default", "_connectionListener", "METHODS",
        "STATUS_CODES", "Agent", "ClientRequest", "IncomingMessage", "OutgoingMessage",
        "Server", "ServerResponse", "createServer", "isValidHeaderName", "isValidHeaderValue",
        "validateHeaderName", "validateHeaderValue", "get", "request", "setMaxIdleHTTPParsers",
        "setGlobalProxyFromEnv", "websocketMask", "websocketUnmask", "maxHeaderSize",
        "globalAgent", "WebSocket", "CloseEvent", "MessageEvent" }, .dependencies = &.{
        "node:internal/errors", "node:buffer", "node:stream", "node:events",
        "node:internal/globals/process", "node:net", "node:url" } },
    .{ .path = "node:https", .exports = &.{ "default", "Agent", "globalAgent", "Server",
        "createServer", "get", "request" }, .dependencies = &.{ "node:http" } },
    .{ .path = "node:os", .exports = &.{ "default", "arch", "availableParallelism", "cpus",
        "endianness", "freemem", "getPriority", "homedir", "hostname", "loadavg",
        "networkInterfaces", "platform", "release", "setPriority", "tmpdir", "totalmem", "type",
        "userInfo", "uptime", "version", "machine", "constants", "EOL", "devNull" }, .dependencies =
        &.{ "node:internal/errors", "node:buffer" } },
    .{ .path = "node:path", .exports = &.{ "default", "resolve", "normalize", "isAbsolute", "join",
        "relative", "toNamespacedPath", "dirname", "basename", "extname", "format", "parse",
        "matchesGlob", "sep", "delimiter", "win32", "posix" }, .dependencies = &.{  } },
    .{ .path = "node:path/posix", .exports = &.{ "default", "resolve", "normalize", "isAbsolute",
        "join", "relative", "toNamespacedPath", "dirname", "basename", "extname", "format", "parse",
        "matchesGlob", "sep", "delimiter", "posix", "win32" }, .dependencies = &.{ "node:path" } },
    .{ .path = "node:path/win32", .exports = &.{ "default", "resolve", "normalize", "isAbsolute",
        "join", "relative", "toNamespacedPath", "dirname", "basename", "extname", "format", "parse",
        "matchesGlob", "sep", "delimiter", "posix", "win32" }, .dependencies = &.{ "node:path" } },
    .{ .path = "node:perf_hooks", .exports = &.{ "default", "Performance", "PerformanceEntry",
        "PerformanceMark", "PerformanceMeasure", "PerformanceObserver",
        "PerformanceObserverEntryList", "PerformanceResourceTiming", "monitorEventLoopDelay",
        "eventLoopUtilization", "timerify", "createHistogram", "createSlidingWindowHistogram",
        "importHistogram", "performance", "constants" }, .dependencies = &.{
        "node:internal/globals/performance" } },
    .{ .path = "node:process", .exports = &.{ "default", "abort",
        "addUncaughtExceptionCaptureCallback", "allowedNodeEnvironmentFlags",
        "arch", "argv", "argv0", "availableMemory", "chdir", "config", "constrainedMemory",
        "cpuUsage", "cwd", "debugPort", "emitWarning", "env", "execArgv", "execPath", "execve", "exit",
        "exitCode", "features", "finalization", "getActiveResourcesInfo", "getBuiltinModule",
        "getegid", "geteuid", "getgid", "getgroups", "getuid",
        "hasUncaughtExceptionCaptureCallback", "hrtime", "initgroups", "kill", "loadEnvFile",
        "memoryUsage", "nextTick", "openStdin",
        "pid", "platform", "ppid", "ref", "release", "report", "resourceUsage",
        "setSourceMapsEnabled", "setUncaughtExceptionCaptureCallback", "setegid", "seteuid",
        "setgid", "setgroups", "setuid", "sourceMapsEnabled",
        "stderr", "stdin", "stdout", "threadCpuUsage", "title", "umask", "unref", "uptime",
        "version", "versions" }, .dependencies =
        &.{ "node:internal/globals/process" } },
    .{ .path = "node:querystring", .exports = &.{ "default", "unescapeBuffer", "unescape", "escape",
        "stringify", "encode", "parse", "decode" }, .dependencies = &.{ "node:buffer" } },
    .{ .path = "node:stream", .exports = &.{ "default", "isDestroyed", "isDisturbed", "isErrored",
        "isReadable", "isWritable", "Readable", "Writable", "Duplex", "Transform", "PassThrough",
        "duplexPair", "pipeline", "addAbortSignal", "finished", "destroy", "compose",
        "setDefaultHighWaterMark", "getDefaultHighWaterMark", "promises", "Stream",
        "_isArrayBufferView", "_isUint8Array", "_uint8ArrayToBuffer" }, .dependencies = &.{
        "node:events", "node:internal/errors", "node:buffer", "node:string_decoder",
        "node:internal/globals/process", "node:internal/globals/web-streams" } },
    .{ .path = "node:stream/consumers", .exports = &.{ "default", "arrayBuffer", "blob", "buffer",
        "bytes", "text", "json" }, .dependencies = &.{ "node:stream" } },
    .{ .path = "node:stream/promises", .exports = &.{ "default", "finished", "pipeline" },
        .dependencies = &.{ "node:stream" } },
    .{ .path = "node:stream/web", .exports = &.{ "default", "ReadableStream", "ReadableStreamTee",
        "ReadableStreamDefaultReader", "ReadableStreamBYOBReader", "ReadableStreamBYOBRequest",
        "ReadableByteStreamController", "ReadableStreamDefaultController", "TransformStream",
        "TransformStreamDefaultController", "WritableStream", "WritableStreamDefaultWriter",
        "WritableStreamDefaultController", "ByteLengthQueuingStrategy", "CountQueuingStrategy",
        "TextEncoderStream", "TextDecoderStream", "CompressionStream", "DecompressionStream" },
        .dependencies = &.{ "node:internal/globals/web-streams" } },
    .{ .path = "node:string_decoder", .exports = &.{ "default", "StringDecoder" }, .dependencies =
        &.{ "node:buffer", "node:internal/buffer-binding", "node:internal/errors" } },
    .{ .path = "node:test", .exports = &.{ "default", "expectFailure", "skip",
        "todo", "only", "after", "afterEach", "before", "beforeEach", "describe",
        "getTestContext", "it", "run", "suite", "test", "mock", "snapshot",
        "assert" }, .dependencies = &.{ "node:internal/errors",
        "node:assert/strict", "node:internal/globals/process", "node:util",
        "node:fs", "node:stream", "node:async_hooks", "node:os" } },
    .{ .path = "node:timers", .exports = &.{ "default", "setTimeout", "clearTimeout", "setInterval",
        "clearInterval", "setImmediate", "clearImmediate", "promises" }, .dependencies = &.{
        "node:timers/promises" } },
    .{ .path = "node:timers/promises", .exports = &.{ "default", "setTimeout", "setImmediate",
        "setInterval", "scheduler" }, .dependencies = &.{ "node:internal/errors" } },
    .{ .path = "node:util", .exports = &.{ "inspect", "format", "formatWithOptions",
        "stripVTControlCharacters", "styleText", "inherits", "callbackify", "promisify",
        "deprecate", "debuglog", "debug", "convertProcessSignalToExitCode", "getSystemErrorMap", "getSystemErrorName", "getSystemErrorMessage", "parseEnv", "isDeepStrictEqual", "isPartialDeepStrictEqual",
        "markPromiseAsHandled", "aborted", "transferableAbortSignal", "transferableAbortController",
        "types", "debounce", "throttle", "MIMEType", "MIMEParams", "parseArgs", "diff",
        "TextEncoder", "TextDecoder", "getCallSites", "setTraceSigInt", "_errnoException",
        "_exceptionWithHostPort", "default" }, .dependencies = &.{ "node:internal/errors",
        "node:util/types", "node:internal/util/comparisons",
        "node:internal/util/debounce", "node:internal/util/throttle", "node:internal/mime",
        "node:internal/util/parse_args/parse_args", "node:internal/util/diff", "node:timers", "node:internal/globals/abort",
        "node:internal/encoding" } },
    .{ .path = "node:url", .exports = &.{ "default", "URL", "URLPattern", "URLSearchParams",
        "domainToASCII", "domainToUnicode", "pathToFileURL", "fileURLToPath", "fileURLToPathBuffer",
        "format", "urlToHttpOptions" }, .dependencies = &.{ "node:internal/globals/url",
        "node:internal/errors", "node:buffer" } },
    .{ .path = "node:util/types", .exports = &.{ "default", "isArgumentsObject", "isArrayBuffer",
        "isAsyncFunction", "isBigIntObject", "isBooleanObject", "isDate", "isExternal",
        "isGeneratorFunction", "isGeneratorObject", "isMap", "isMapIterator",
        "isModuleNamespaceObject", "isNumberObject", "isPromise", "isProxy", "isRegExp", "isSet",
        "isSetIterator", "isSharedArrayBuffer", "isStringObject", "isSymbolObject", "isWeakMap",
        "isWeakSet", "isAnyArrayBuffer", "isBoxedPrimitive", "isArrayBufferView", "isDataView",
        "isTypedArray", "isUint8Array", "isUint8ClampedArray", "isUint16Array", "isUint32Array",
        "isInt8Array", "isInt16Array", "isInt32Array", "isFloat16Array", "isFloat32Array",
        "isFloat64Array", "isBigInt64Array", "isBigUint64Array", "isKeyObject", "isCryptoKey" },
        .dependencies = &.{ "node:internal/util/types" } },
    .{ .path = "node:sea", .exports = &.{ "default", "isSea", "getAsset", "getRawAsset",
        "getAssetAsBlob", "getAssetKeys" }, .dependencies = &.{ "node:internal/errors" } },
    .{ .path = "node:trace_events", .exports = &.{ "default", "createTracing",
        "getEnabledCategories" }, .dependencies = &.{ "node:internal/errors",
        "node:internal/globals/process" } },
    .{ .path = "node:v8", .exports = &.{ "default", "cachedDataVersionTag", "getHeapSnapshot", "getHeapStatistics", "getHeapSpaceStatistics", "getHeapCodeStatistics", "getCppHeapStatistics", "setFlagsFromString", "Serializer", "Deserializer", "DefaultSerializer", "DefaultDeserializer", "deserialize", "serialize", "writeHeapSnapshot", "promiseHooks", "queryObjects", "startupSnapshot", "GCProfiler", "isStringOneByteRepresentation" }, .dependencies = &.{ "node:internal/errors", "node:internal/globals/process", "node:buffer", "node:internal/buffer", "node:stream" } },
    .{ .path = "node:worker_threads", .exports = &.{ "default", "isInternalThread",
        "isMainThread", "MessagePort", "MessageChannel", "markAsUncloneable",
        "markAsUntransferable", "isMarkedAsUntransferable", "moveMessagePortToContext",
        "receiveMessageOnPort", "resourceLimits", "postMessageToThread", "threadId",
        "threadName", "SHARE_ENV", "Worker", "parentPort", "workerData", "BroadcastChannel",
        "setEnvironmentData", "getEnvironmentData", "locks" }, .dependencies = &.{
        "node:internal/errors", "node:internal/globals/messaging", "node:internal/buffer",
        "node:internal/globals/navigator", "node:internal/globals/process", "node:events",
        "node:child_process", "node:internal/globals/clone", "node:url", "node:path",
        "node:diagnostics_channel" } },
    .{ .path = "node:zlib", .exports = &.{ "default", "crc32", "crc32c", "Deflate", "Inflate",
        "Gzip", "Gunzip", "DeflateRaw", "InflateRaw", "Unzip", "BrotliCompress", "BrotliDecompress",
        "ZstdCompress", "ZstdDecompress", "deflate", "deflateSync", "gzip", "gzipSync",
        "deflateRaw", "deflateRawSync", "unzip", "unzipSync", "inflate", "inflateSync", "gunzip",
        "gunzipSync", "inflateRaw", "inflateRawSync", "brotliCompress", "brotliCompressSync",
        "brotliDecompress", "brotliDecompressSync", "zstdCompress", "zstdCompressSync",
        "zstdDecompress", "zstdDecompressSync", "createDeflate", "createInflate",
        "createDeflateRaw", "createInflateRaw", "createGzip", "createGunzip", "createUnzip",
        "createBrotliCompress", "createBrotliDecompress", "createZstdCompress",
        "createZstdDecompress", "constants", "codes", "ZipEntry", "ZipFile", "ZipBuffer",
        "createZipArchive", "createZipArchiveSync", "zipFiles", "getMaxZipContentSize",
        "setMaxZipContentSize" }, .dependencies = &.{ "node:internal/errors", "node:buffer",
        "node:stream", "node:fs", "node:internal/globals/process", "node:util/types" } },
};

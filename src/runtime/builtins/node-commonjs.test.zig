//
// Tests node-commonjs.zig: the CommonJS loader's exports, Module constructor,
// builtinModules and isBuiltin, nodeModulePaths, createRequire, require and
// require.resolve, the loader and its finish and named properties, cycles, the cache
// and children, a factory that threw running again, built-in, JSON and ES modules,
// and the errors, against a full runtime with a fake node:path object whose methods
// follow the posix rules for the paths the tests use and record their calls, and
// module records made by hand as the linker lays them out.
//

const std = @import("std");
const node_commonjs = @import("node-commonjs.zig");
const array_module = @import("../array.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const module_records = @import("../module-records.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const program_info = @import("../program-info.zig");
const promise = @import("../promise.zig");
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
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_commonjs.read_property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, failing the test when it throws.
//
fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try node_commonjs.assign_property(rt, target, name, value);
}

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that `value` is the string `expected`.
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
// Checks that `list`, an array of strings, holds exactly `expected` in order.
//
fn expect_text_list(rt: *Runtime, list: Value, expected: []const []const u8) !void {
    try testing.expect(object.is_array(list));
    try testing.expectEqual(@as(u64, @intCast(expected.len)), array_module.length_of(list));
    for (expected, 0..) |entry, index| {
        try expect_text(rt, array_module.dense_elements_of(list)[index], entry);
    }
}

//
// Returns the own enumerable string keys of `target` as an array, as Object.keys
// gives them.
//
fn own_keys(rt: *Runtime, target: Value) !Value {
    const keys = test_runtime.lookup(rt, "Object.keys");
    return function.call(rt, keys, undefined_value, &.{target});
}

//
// Checks that the own enumerable string keys of `target` are `expected` in order.
//
fn expect_own_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    try expect_text_list(rt, try own_keys(rt, target), expected);
}

//
// Checks the descriptor of own property `name` of `target`: whether it is writable,
// enumerable and configurable.
//
fn expect_descriptor(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    writable: bool,
    enumerable: bool,
    configurable: bool,
) !void {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, target, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    const fields = descriptor.fields;
    try testing.expectEqual(writable, fields & object.descriptor_field.writable != 0);
    try testing.expectEqual(enumerable, fields & object.descriptor_field.enumerable != 0);
    try testing.expectEqual(configurable, fields & object.descriptor_field.configurable != 0);
}

//
// Checks that a function has the name and length given and is constructible when
// `constructible` is set.
//
fn expect_function(
    rt: *Runtime,
    function_value: Value,
    name: []const u8,
    length: f64,
    constructible: bool,
) !void {
    try testing.expect(object.is_callable(function_value));
    try testing.expectEqual(constructible, object.is_constructor(function_value));
    try expect_text(rt, try property(rt, function_value, "name"), name);
    try expect_number(try property(rt, function_value, "length"), length);
    try expect_descriptor(rt, function_value, "name", false, false, true);
    try expect_descriptor(rt, function_value, "length", false, false, true);
}

//
// Calls `callee` and returns its value, failing the test when it throws.
//
fn call_value(rt: *Runtime, callee: Value, this: Value, arguments: []const Value) !Value {
    return function.call(rt, callee, this, arguments);
}

//
// Calls `callee` and returns the outcome, a value or the thrown value.
//
fn call_outcome(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, function.call(rt, callee, this, arguments));
}


//
// Turns the outcome of a call returning no value into an Outcome, with undefined as
// the value when it returns.
//
fn outcome_of_void(rt: *Runtime, result: runtime_state.Thrown!void) test_runtime.Outcome {
    if (result) |_| {
        return .{
            .value = undefined_value,
        };
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return .{
            .thrown = thrown,
        };
    }
}

//
// Turns the outcome of starting a for-of loop into an Outcome, with undefined as the
// value when it starts.
//
fn outcome_of_for_of(
    rt: *Runtime,
    result: runtime_state.Thrown!node_commonjs.ForOf,
) test_runtime.Outcome {
    if (result) |_| {
        return .{
            .value = undefined_value,
        };
    } else |_| {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        return .{
            .thrown = thrown,
        };
    }
}

//
// Checks that `outcome` threw an error with the name, code and message given. A null
// code checks the error has no code property value but undefined.
//
fn expect_error(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
    message: []const u8,
) !void {
    switch (outcome) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try expect_text(rt, try property(rt, thrown, "name"), name);
            try expect_text(rt, try property(rt, thrown, "message"), message);
            const actual_code = try property(rt, thrown, "code");
            if (code) |expected_code| {
                try expect_text(rt, actual_code, expected_code);
            } else {
                try testing.expectEqual(undefined_value, actual_code);
            }
        },
    }
}

//
// Returns the bytes of a string value, owned by the caller, who frees them with the
// testing allocator.
//
fn bytes_of(rt: *Runtime, value: Value) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(testing.allocator);
    try string.append_utf8(rt, &bytes, testing.allocator, value, false);
    return bytes.toOwnedSlice(testing.allocator);
}

//
// A ProgramInfo followed by its module records, as the linker lays them out, for a
// program of `count` modules.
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
// Returns a module record for the module at `path`, with the export records and
// requested module indexes given, which must outlive the test.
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
// Points the runtime at `program` and its global cells and makes its module records.
// The caller deinits the module records before the runtime.
//
fn install_program(rt: *Runtime, program: *ProgramInfo, globals: []u64) void {
    program.globals_address = @intFromPtr(globals.ptr);
    program.globals_count = globals.len;
    rt.program = program;
    module_records.init_module_records(rt);
}

//
// Marks module `index` evaluated with `namespace` as its namespace, as a module whose
// body has run stands, so evaluating it again gives the namespace.
//
fn mark_evaluated(rt: *Runtime, index: u64, namespace: Value) void {
    const record = module_records.record_of(rt, index);
    record.status = .evaluated;
    record.cycle_root = index;
    record.namespace = namespace;
    const evaluated = promise.create_intrinsic_promise(rt);
    promise.fulfill_promise(rt, evaluated, undefined_value);
    record.top_level_promise = evaluated;
}

//
// The fake node:path methods' held state: the calls they recorded, as text entries of
// the method name and its arguments joined with spaces, in the calls array of the
// held object each method holds in its first slot.
//
fn record_path_call(rt: *Runtime, held: Value, entry: Value) !void {
    const calls = try node_commonjs.state_value(rt, held, "calls");
    array_module.append(rt, calls, entry);
}

//
// Returns the text of argument `index` of a fake path call, owned by the caller, who
// frees it with the runtime's system allocator, throwing a TypeError for an argument
// that is not a string as node's path methods throw.
//
fn path_argument(rt: *Runtime, call: *const define.NativeCall, index: usize) ![]u8 {
    const value = define.argument(call, index);
    if (!value_module.is_string(value)) {
        return errors.throw_type_error(
            rt,
            "The \"path\" argument must be of type string. Received type number (1)",
        );
    }
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    string.append_utf8(rt, &bytes, gpa, value, false) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    return bytes.toOwnedSlice(gpa) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
}

//
// Records a fake path call of `name` with the argument texts given, joined with
// spaces after the name.
//
fn record_path_arguments(
    rt: *Runtime,
    held: Value,
    name: []const u8,
    arguments: []const []const u8,
) !void {
    var entry = text(rt, name);
    for (arguments) |argument_text| {
        entry = try string.concat(rt, entry, text(rt, " "));
        entry = try string.concat(rt, entry, text(rt, argument_text));
    }
    try record_path_call(rt, held, entry);
}

//
// Returns `path` normalized as posix path normalization gives it for the paths the
// tests use: dot segments removed, dot-dot segments taking the segment before them
// away, repeated slashes made one, and a leading slash kept. The caller owns the
// result and frees it with the runtime's system allocator.
//
fn normalize_path(rt: *Runtime, path: []const u8) ![]u8 {
    const gpa = runtime_state.system_allocator(rt);
    const rooted = path.len > 0 and path[0] == '/';
    var segments: std.ArrayList([]const u8) = .empty;
    defer segments.deinit(gpa);
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) {
            continue;
        }
        if (std.mem.eql(u8, part, "..")) {
            if (segments.items.len > 0) {
                _ = segments.pop();
            } else {
                if (!rooted) {
                    segments.append(gpa, part) catch {
                        return errors.throw_type_error(rt, "Out of memory");
                    };
                }
            }
            continue;
        }
        segments.append(gpa, part) catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(gpa);
    if (rooted) {
        result.append(gpa, '/') catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    for (segments.items, 0..) |segment, index| {
        if (index > 0) {
            result.append(gpa, '/') catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
        }
        result.appendSlice(gpa, segment) catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    if (result.items.len == 0) {
        result.append(gpa, '.') catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    return result.toOwnedSlice(gpa) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
}

//
// The fake path.dirname: the folder of a posix path, "." for a bare name and the
// empty string, "/" for the root and a name in the root.
//
fn fake_dirname(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const path = try path_argument(rt, call, 0);
    defer runtime_state.system_allocator(rt).free(path);
    try record_path_arguments(rt, held, "dirname", &.{path});
    if (path.len == 0) {
        return text(rt, ".");
    }
    var end = path.len;
    while (end > 1 and path[end - 1] == '/') {
        end -= 1;
    }
    const trimmed = path[0..end];
    const slash = std.mem.lastIndexOfScalar(u8, trimmed, '/') orelse {
        return text(rt, ".");
    };
    if (slash == 0) {
        return text(rt, "/");
    }
    var folder_end = slash;
    while (folder_end > 1 and trimmed[folder_end - 1] == '/') {
        folder_end -= 1;
    }
    return string.string_from_wtf8(rt, trimmed[0..folder_end]);
}

//
// The fake path.resolve: its arguments joined from the right until an absolute one,
// relative ones taken from "/work", normalized.
//
fn fake_resolve(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    var recorded: std.ArrayList([]u8) = .empty;
    defer {
        for (recorded.items) |entry| {
            gpa.free(entry);
        }
        recorded.deinit(gpa);
    }
    for (call.arguments, 0..) |_, index| {
        const argument_text = try path_argument(rt, call, index);
        recorded.append(gpa, argument_text) catch {
            gpa.free(argument_text);
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    const recorded_views = gpa.alloc([]const u8, recorded.items.len) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    defer gpa.free(recorded_views);
    for (recorded.items, 0..) |entry, index| {
        recorded_views[index] = entry;
    }
    try record_path_arguments(rt, held, "resolve", recorded_views);
    var index = recorded.items.len;
    while (index > 0) {
        index -= 1;
        const segment = recorded.items[index];
        if (segment.len > 0 and segment[0] == '/') {
            var combined: std.ArrayList(u8) = .empty;
            defer combined.deinit(gpa);
            combined.appendSlice(gpa, segment) catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
            if (joined.items.len > 0) {
                combined.append(gpa, '/') catch {
                    return errors.throw_type_error(rt, "Out of memory");
                };
                combined.appendSlice(gpa, joined.items) catch {
                    return errors.throw_type_error(rt, "Out of memory");
                };
            }
            joined.clearRetainingCapacity();
            joined.appendSlice(gpa, combined.items) catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
            break;
        }
        if (segment.len == 0) {
            continue;
        }
        var combined: std.ArrayList(u8) = .empty;
        defer combined.deinit(gpa);
        combined.appendSlice(gpa, segment) catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
        if (joined.items.len > 0) {
            combined.append(gpa, '/') catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
            combined.appendSlice(gpa, joined.items) catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
        }
        joined.clearRetainingCapacity();
        joined.appendSlice(gpa, combined.items) catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    if (joined.items.len == 0 or joined.items[0] != '/') {
        var combined: std.ArrayList(u8) = .empty;
        defer combined.deinit(gpa);
        combined.appendSlice(gpa, "/work") catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
        if (joined.items.len > 0) {
            combined.append(gpa, '/') catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
            combined.appendSlice(gpa, joined.items) catch {
                return errors.throw_type_error(rt, "Out of memory");
            };
        }
        joined.clearRetainingCapacity();
        joined.appendSlice(gpa, combined.items) catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    const normalized = try normalize_path(rt, joined.items);
    defer gpa.free(normalized);
    return string.string_from_wtf8(rt, normalized);
}

//
// The fake path.join: its arguments joined with slashes and normalized, "." when
// they join to the empty string.
//
fn fake_join(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const first = try path_argument(rt, call, 0);
    defer runtime_state.system_allocator(rt).free(first);
    const second = try path_argument(rt, call, 1);
    defer runtime_state.system_allocator(rt).free(second);
    try record_path_arguments(rt, held, "join", &.{ first, second });
    const gpa = runtime_state.system_allocator(rt);
    var joined: std.ArrayList(u8) = .empty;
    defer joined.deinit(gpa);
    joined.appendSlice(gpa, first) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    if (first.len > 0 and second.len > 0) {
        joined.append(gpa, '/') catch {
            return errors.throw_type_error(rt, "Out of memory");
        };
    }
    joined.appendSlice(gpa, second) catch {
        return errors.throw_type_error(rt, "Out of memory");
    };
    const normalized = try normalize_path(rt, joined.items);
    defer gpa.free(normalized);
    return string.string_from_wtf8(rt, normalized);
}

//
// The fake path.isAbsolute: whether a path starts with a slash or a Windows drive.
//
fn fake_is_absolute(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const path = try path_argument(rt, call, 0);
    defer runtime_state.system_allocator(rt).free(path);
    try record_path_arguments(rt, held, "isAbsolute", &.{path});
    if (path.len > 0 and path[0] == '/') {
        return value_module.true_value;
    }
    if (path.len >= 3 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') {
        if (path[2] == '/' or path[2] == '\\') {
            return value_module.true_value;
        }
    }
    return value_module.false_value;
}

//
// Makes a fake node:path default export with dirname, resolve, join and isAbsolute
// methods and the separator given, recording the calls they get in an array the
// path_calls helper reads.
//
fn make_fake_path(rt: *Runtime, separator: []const u8) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    const path = object.create_plain_object(rt);
    const dirname = node_shared.make_plain_function(rt, fake_dirname, "dirname", 1, held);
    node_shared.define_data(rt, path, "dirname", dirname, 7);
    const resolve = node_shared.make_plain_function(rt, fake_resolve, "resolve", 0, held);
    node_shared.define_data(rt, path, "resolve", resolve, 7);
    const join = node_shared.make_plain_function(rt, fake_join, "join", 0, held);
    node_shared.define_data(rt, path, "join", join, 7);
    const is_absolute = node_shared.make_plain_function(
        rt,
        fake_is_absolute,
        "isAbsolute",
        1,
        held,
    );
    node_shared.define_data(rt, path, "isAbsolute", is_absolute, 7);
    node_shared.define_data(rt, path, "sep", text(rt, separator), 7);
    node_shared.state_set(rt, held, "path", path);
    return path;
}

//
// Returns the calls the fake path methods recorded, as an array of text entries.
//
fn path_calls(rt: *Runtime, path: Value) !Value {
    const dirname = try property(rt, path, "dirname");
    const held = define.slots_of(dirname)[0];
    return node_commonjs.state_value(rt, held, "calls");
}

//
// A loader state made with a fake path, on a full runtime, for one test.
//
const Fixture = struct {
    //
    // The runtime and the platform it runs on.
    //
    host: test_runtime.TestRuntime,

    //
    // The runtime of the host.
    //
    rt: *Runtime,

    //
    // The fake node:path default export the loader state holds.
    //
    path: Value,

    //
    // The loader state make_loader_state made.
    //
    state: Value,

    //
    // Makes the runtime, the fake path with the separator given and the loader state.
    // Inline, so the runtime's stack scan covers the calling test's locals.
    //
    pub inline fn init(self: *Fixture, separator: []const u8) !void {
        self.host.init();
        self.rt = self.host.rt;
        self.path = make_fake_path(self.rt, separator);
        self.state = try node_commonjs.make_loader_state(self.rt, self.path);
    }

    //
    // Frees the runtime and everything it allocated.
    //
    pub fn deinit(self: *Fixture) void {
        self.host.deinit();
    }

    //
    // Returns the value the loader state holds under `name`.
    //
    pub fn value(self: *Fixture, name: []const u8) !Value {
        return node_commonjs.state_value(self.rt, self.state, name);
    }
};

//
// A recording function standing in for a function a test hands the loader: it records
// its `this` and its arguments as an array in its held object, then throws the held
// error when one is set and returns the held result otherwise.
//
fn recorder_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const calls = try node_commonjs.state_value(rt, held, "calls");
    const entry = object.create_plain_object(rt);
    try set_property(rt, entry, "this", call.this);
    const arguments = array_module.create_array_from(rt, call.arguments);
    try set_property(rt, entry, "arguments", arguments);
    array_module.append(rt, calls, entry);
    const thrown = try node_commonjs.state_value(rt, held, "thrown");
    if (thrown != undefined_value) {
        return runtime_state.throw_value(rt, thrown);
    }
    return node_commonjs.state_value(rt, held, "result");
}

//
// Makes a recording function named `name` of the length given, returning `result`.
//
fn make_recorder(rt: *Runtime, name: []const u8, length: u32, result: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    node_shared.state_set(rt, held, "result", result);
    node_shared.state_set(rt, held, "thrown", undefined_value);
    return node_shared.make_plain_function(rt, recorder_body, name, length, held);
}

//
// Returns the calls a recording function recorded, as an array of records holding
// this and arguments.
//
fn recorder_calls(rt: *Runtime, recorder: Value) !Value {
    const held = define.slots_of(recorder)[0];
    return node_commonjs.state_value(rt, held, "calls");
}

//
// Sets the value a recording function throws, or undefined for it to return its
// result again.
//
fn set_recorder_thrown(rt: *Runtime, recorder: Value, thrown: Value) void {
    const held = define.slots_of(recorder)[0];
    node_shared.state_set(rt, held, "thrown", thrown);
}

//
// A require table standing in for the function the compiler writes: it answers the
// index its held entries object holds for the specifier, and -2 for a specifier it
// does not hold, as the compiler's table answers a specifier it cannot see.
//
fn table_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const entries = try node_commonjs.state_value(rt, held, "entries");
    const specifier = define.argument(call, 0);
    const calls = try node_commonjs.state_value(rt, held, "calls");
    array_module.append(rt, calls, specifier);
    const answer = try node_commonjs.read_key(rt, entries, specifier);
    if (answer == undefined_value) {
        return number(-2);
    }
    return answer;
}

//
// Makes a require table answering from `entries`, an object mapping specifiers to
// module indexes, recording the specifiers it is asked for.
//
fn make_table(rt: *Runtime, entries: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "entries", entries);
    node_shared.state_set(rt, held, "calls", node_shared.make_array(rt));
    return node_shared.make_plain_function(rt, table_body, "table", 1, held);
}

//
// Returns the specifiers a require table was asked for, as an array of strings.
//
fn table_calls(rt: *Runtime, table: Value) !Value {
    const held = define.slots_of(table)[0];
    return node_commonjs.state_value(rt, held, "calls");
}

//
// A CommonJS factory standing in for the function holding a module's code: its held
// object names what it does, and it records its `this` and arguments there. The kinds
// are "exports", setting an answer on the exports; "require", requiring the held
// request twice and keeping both answers; "cycle", naming its exports, requiring the
// held request and keeping the name it finds; "throw-once", throwing the held error
// on its first run and setting its run count after; "throw-always", throwing the held
// error; and "main", keeping whether require.main is its module and whether the cache
// holds its module under its filename.
//
fn factory_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "this", call.this);
    const arguments = array_module.create_array_from(rt, call.arguments);
    node_shared.state_set(rt, held, "arguments", arguments);
    const count_value = try node_commonjs.state_value(rt, held, "count");
    const count = value_module.to_number_unchecked(count_value) + 1;
    node_shared.state_set(rt, held, "count", number(count));
    const kind = try node_commonjs.state_value(rt, held, "kind");
    const exports = define.argument(call, 0);
    const require_function = define.argument(call, 1);
    const module = define.argument(call, 2);
    if (string.equals_latin1(rt, kind, "exports")) {
        try set_property(rt, exports, "answer", number(42));
        return undefined_value;
    }
    if (string.equals_latin1(rt, kind, "require")) {
        const request = try node_commonjs.state_value(rt, held, "request");
        const first = try function.call(rt, require_function, undefined_value, &.{request});
        try set_property(rt, exports, "first", first);
        const second = try function.call(rt, require_function, undefined_value, &.{request});
        try set_property(rt, exports, "second", second);
        return undefined_value;
    }
    if (string.equals_latin1(rt, kind, "cycle")) {
        try set_property(rt, exports, "name", text(rt, "cycle"));
        const request = try node_commonjs.state_value(rt, held, "request");
        const other = try function.call(rt, require_function, undefined_value, &.{request});
        const other_name = try property(rt, other, "name");
        try set_property(rt, exports, "otherName", other_name);
        return undefined_value;
    }
    if (string.equals_latin1(rt, kind, "throw-once")) {
        if (count == 1) {
            const thrown = try node_commonjs.state_value(rt, held, "thrown");
            return runtime_state.throw_value(rt, thrown);
        }
        try set_property(rt, exports, "runs", number(count));
        return undefined_value;
    }
    if (string.equals_latin1(rt, kind, "throw-always")) {
        const thrown = try node_commonjs.state_value(rt, held, "thrown");
        return runtime_state.throw_value(rt, thrown);
    }
    if (string.equals_latin1(rt, kind, "main")) {
        const main_module = try property(rt, require_function, "main");
        const is_main = main_module == module;
        try set_property(rt, exports, "isMain", value_module.from_boolean(is_main));
        const cache = try property(rt, require_function, "cache");
        const filename = define.argument(call, 3);
        const cached = try node_commonjs.read_key(rt, cache, filename);
        try set_property(rt, exports, "cached", value_module.from_boolean(cached == module));
        return undefined_value;
    }
    return errors.throw_type_error(rt, "The factory kind is not one the tests use");
}

//
// Makes a factory of the kind given, requiring `request` for the kinds that require
// and throwing `thrown` for the kinds that throw.
//
fn make_factory(rt: *Runtime, kind: []const u8, request: Value, thrown: Value) Value {
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "kind", text(rt, kind));
    node_shared.state_set(rt, held, "request", request);
    node_shared.state_set(rt, held, "thrown", thrown);
    node_shared.state_set(rt, held, "count", number(0));
    node_shared.state_set(rt, held, "this", undefined_value);
    node_shared.state_set(rt, held, "arguments", undefined_value);
    return node_shared.make_plain_function(rt, factory_body, "factory", 5, held);
}

//
// Returns the value a factory's held object holds under `name`.
//
fn factory_value(rt: *Runtime, factory: Value, name: []const u8) !Value {
    const held = define.slots_of(factory)[0];
    return node_commonjs.state_value(rt, held, name);
}

//
// Records a factory and its require table in the loader state's factories table for
// module `index`, as the loader records them when a module's code first runs, so a
// require of the module runs the factory again.
//
fn seed_factory(rt: *Runtime, state: Value, index: f64, table: Value, factory: Value) !void {
    const record = try node_commonjs.make_factory_record(rt, table, factory);
    _ = try node_commonjs.call_collection(
        rt,
        state,
        "factories",
        "set",
        &.{ number(index), record },
    );
}

//
// Makes an object mapping specifiers to module indexes for a require table, from the
// pairs of specifier and index given in two lists of the same length.
//
fn table_entries(rt: *Runtime, specifiers: []const []const u8, indexes: []const f64) !Value {
    const entries = object.create_plain_object(rt);
    for (specifiers, indexes) |specifier, index| {
        try set_property(rt, entries, specifier, number(index));
    }
    return entries;
}

//
// Makes a module object through the loader state's Module constructor with the id and
// parent given, then assigns its filename, path and paths as the loader assigns them
// for a module in the folder given.
//
fn make_module(
    rt: *Runtime,
    state: Value,
    id: []const u8,
    filename: []const u8,
    folder: []const u8,
) !Value {
    const module = try node_commonjs.construct_module(rt, state, text(rt, id), undefined_value);
    try set_property(rt, module, "filename", text(rt, filename));
    try set_property(rt, module, "path", text(rt, folder));
    const paths = try node_commonjs.node_module_paths(rt, state, text(rt, folder));
    try set_property(rt, module, "paths", paths);
    return module;
}

test "evaluate_commonjs fills the exports and node:module reads them" {
    //
    // Evaluating node:internal/commonjs with node:path as its dependency fills
    // registerRequires, builtinModules, Module, nodeModulePaths, the loader as the
    // default export, isBuiltin and createRequire, each the value the loader state
    // holds, and node:module then takes Module, builtinModules, createRequire and
    // isBuiltin from them and assigns Module, createRequire and isBuiltin on the
    // Module constructor after _cache and builtinModules, then the source map settings
    // functions it takes from the process global, and findPackageJSON last.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const path = make_fake_path(rt, "/");
    const path_exports = [_]ExportInfo{
        export_record("default", 0),
        export_record("join", 21),
        export_record("dirname", 38),
    };
    const commonjs_exports = [_]ExportInfo{
        export_record("registerRequires", 1),
        export_record("builtinModules", 2),
        export_record("Module", 3),
        export_record("nodeModulePaths", 4),
        export_record("default", 5),
        export_record("isBuiltin", 6),
        export_record("createRequire", 7),
        export_record("registerWorkers", 39),
    };
    const module_exports = [_]ExportInfo{
        export_record("default", 8),
        export_record("Module", 9),
        export_record("builtinModules", 10),
        export_record("createRequire", 11),
        export_record("isBuiltin", 12),
        export_record("getSourceMapsSupport", 13),
        export_record("setSourceMapsSupport", 14),
        export_record("syncBuiltinESMExports", 17),
        export_record("SourceMap", 18),
        export_record("findSourceMap", 19),
        export_record("constants", 25),
        export_record("enableCompileCache", 26),
        export_record("flushCompileCache", 27),
        export_record("getCompileCacheDir", 28),
        export_record("registerHooks", 29),
        export_record("findPackageJSON", 30),
    };
    const errors_exports = [_]ExportInfo{
        export_record("validateObject", 20),
        export_record("validateFunction", 22),
        export_record("validateString", 31),
        export_record("ERR_MISSING_ARGS", 32),
        export_record("ERR_INVALID_ARG_TYPE", 33),
        export_record("ERR_INVALID_MODULE_SPECIFIER", 34),
        export_record("ERR_MODULE_NOT_FOUND", 35),
        export_record("ERR_UNSUPPORTED_DIR_IMPORT", 36),
        export_record("ERR_UNSUPPORTED_RESOLVE_REQUEST", 37),
    };
    const process_exports = [_]ExportInfo{
        export_record("getSourceMapsSupport", 15),
        export_record("setSourceMapsSupport", 16),
        export_record("default", 23),
    };
    const os_exports = [_]ExportInfo{export_record("tmpdir", 24)};
    const requested_path = [_]u64{0};
    const requested_commonjs = [_]u64{ 1, 3, 4, 5, 0 };
    var program: Program(6) = .{
        .program = .{
            .module_count = 6,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("node:path", &path_exports, &.{}),
            module_info("node:internal/commonjs", &commonjs_exports, &requested_path),
            module_info("node:module", &module_exports, &requested_commonjs),
            module_info("node:internal/globals/process", &process_exports, &.{}),
            module_info("node:internal/errors", &errors_exports, &.{}),
            module_info("node:os", &os_exports, &.{}),
        },
    };
    const get_support = object.create_plain_object(rt);
    const set_support = object.create_plain_object(rt);
    var globals = [_]u64{path} ++ [_]u64{value_module.empty_value} ** 14 ++
        [_]u64{ get_support, set_support } ++ [_]u64{value_module.empty_value} ** 3 ++
        [_]u64{
            object.create_plain_object(rt), object.create_plain_object(rt),
            object.create_plain_object(rt), object.create_plain_object(rt),
            object.create_plain_object(rt),
        } ++ [_]u64{value_module.empty_value} ** 6 ++
        [_]u64{
            object.create_plain_object(rt), object.create_plain_object(rt),
            object.create_plain_object(rt), object.create_plain_object(rt),
            object.create_plain_object(rt), object.create_plain_object(rt),
            object.create_plain_object(rt), object.create_plain_object(rt),
        } ++ [_]u64{value_module.empty_value};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    try node_commonjs.evaluate_commonjs(rt, 1);
    try expect_function(rt, globals[39], "registerWorkers", 2, true);
    const register_requires = globals[1];
    const builtin_modules = globals[2];
    const module_constructor = globals[3];
    const node_module_paths = globals[4];
    const loader = globals[5];
    const is_builtin = globals[6];
    const create_require = globals[7];
    try expect_function(rt, register_requires, "registerRequires", 2, true);
    try expect_function(rt, module_constructor, "Module", 0, true);
    try expect_function(rt, node_module_paths, "nodeModulePaths", 1, true);
    try expect_function(rt, loader, "loader", 3, true);
    try expect_function(rt, is_builtin, "isBuiltin", 1, true);
    try expect_function(rt, create_require, "createRequire", 1, true);
    try testing.expect(object.is_array(builtin_modules));
    try expect_text_list(rt, builtin_modules, &node_commonjs.builtin_module_names);
    try testing.expectEqual(@as(u64, 56), array_module.length_of(builtin_modules));
    try expect_text(rt, array_module.dense_elements_of(builtin_modules)[0], "_stream_duplex");
    try expect_text(rt, array_module.dense_elements_of(builtin_modules)[55], "zlib");

    const prototype = try property(rt, module_constructor, "prototype");
    try expect_descriptor(rt, module_constructor, "prototype", true, false, false);
    try testing.expectEqual(module_constructor, try property(rt, prototype, "constructor"));
    try expect_descriptor(rt, prototype, "constructor", true, false, true);
    const prototype_require = try property(rt, prototype, "require");
    try expect_function(rt, prototype_require, "require", 1, true);
    try expect_descriptor(rt, prototype, "require", true, true, true);
    try expect_own_keys(rt, prototype, &.{"require"});
    const cache = try property(rt, module_constructor, "_cache");
    try testing.expectEqual(
        null_value,
        try object.get_prototype_of(rt, cache),
    );
    try testing.expectEqual(
        builtin_modules,
        try property(rt, module_constructor, "builtinModules"),
    );
    try expect_descriptor(rt, module_constructor, "_cache", true, true, true);
    try expect_descriptor(rt, module_constructor, "builtinModules", true, true, true);
    try expect_own_keys(rt, module_constructor, &.{ "_cache", "builtinModules" });

    const finish = try property(rt, loader, "finish");
    const named = try property(rt, loader, "named");
    try expect_function(rt, finish, "finish", 1, true);
    try expect_function(rt, named, "named", 2, true);
    try expect_descriptor(rt, loader, "finish", true, true, true);
    try expect_descriptor(rt, loader, "named", true, true, true);
    try expect_own_keys(rt, loader, &.{ "finish", "named", "registerWorkers" });

    _ = try node_modules.evaluate_native_module(rt, 2);
    try testing.expectEqual(module_constructor, globals[8]);
    try testing.expectEqual(module_constructor, globals[9]);
    try testing.expectEqual(builtin_modules, globals[10]);
    try testing.expectEqual(create_require, globals[11]);
    try testing.expectEqual(is_builtin, globals[12]);
    try testing.expectEqual(module_constructor, try property(rt, module_constructor, "Module"));
    try testing.expectEqual(create_require, try property(rt, module_constructor, "createRequire"));
    try testing.expectEqual(is_builtin, try property(rt, module_constructor, "isBuiltin"));
    try expect_own_keys(
        rt,
        module_constructor,
        &.{
            "_cache",       "builtinModules",       "Module",               "createRequire",
            "isBuiltin",    "getSourceMapsSupport", "setSourceMapsSupport",
            "SourceMap",    "findSourceMap",        "syncBuiltinESMExports",
            "constants",    "enableCompileCache",   "flushCompileCache",
            "getCompileCacheDir", "registerHooks",        "findPackageJSON",
        },
    );
    try testing.expectEqual(globals[30], try property(rt, module_constructor, "findPackageJSON"));
}

test "loader state helpers read and write the state and properties" {
    //
    // The state helpers store and read values, the path helpers read the node:path
    // object and its methods at call time, and the property helpers read, assign and
    // delete as strict-mode JavaScript does, on objects and primitives alike.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;

    node_commonjs.set_state_value(rt, state, "extra", number(7));
    try expect_number(try node_commonjs.state_value(rt, state, "extra"), 7);
    const held = node_commonjs.make_require_held(rt, state, text(rt, "module"));
    try testing.expectEqual(state, try node_commonjs.loader_state_of_held(rt, held));
    try expect_text(rt, try node_commonjs.require_module_of_held(rt, held), "module");
    try testing.expectEqual(fixture.path, try node_commonjs.path_of_state(rt, state));

    const dirname = try node_commonjs.read_path_method(rt, state, "dirname");
    try testing.expectEqual(try property(rt, fixture.path, "dirname"), dirname);
    const folder = try node_commonjs.call_method(
        rt,
        fixture.path,
        "dirname",
        &.{text(rt, "/a/b.js")},
    );
    try expect_text(rt, folder, "/a");
    const replacement = make_recorder(rt, "dirname", 1, text(rt, "/replaced"));
    try set_property(rt, fixture.path, "dirname", replacement);
    const replaced = try node_commonjs.call_method(
        rt,
        fixture.path,
        "dirname",
        &.{text(rt, "/a/b.js")},
    );
    try expect_text(rt, replaced, "/replaced");
    const replacement_calls = try recorder_calls(rt, replacement);
    try testing.expectEqual(@as(u64, 1), array_module.length_of(replacement_calls));

    const target = object.create_plain_object(rt);
    try node_commonjs.assign_property(rt, target, "answer", number(42));
    try expect_number(try node_commonjs.read_property(rt, target, "answer"), 42);
    try node_commonjs.assign_key(rt, target, text(rt, "other"), text(rt, "value"));
    try expect_text(rt, try node_commonjs.read_key(rt, target, text(rt, "other")), "value");
    try node_commonjs.delete_key(rt, target, text(rt, "other"));
    try testing.expectEqual(undefined_value, try property(rt, target, "other"));
    try expect_number(try node_commonjs.read_property(rt, text(rt, "abc"), "length"), 3);
    const nullish = outcome_of_void(
        rt,
        node_commonjs.assign_property(rt, undefined_value, "id", number(1)),
    );
    try expect_error(
        rt,
        nullish,
        "TypeError",
        null,
        "Cannot set properties of undefined (setting 'id')",
    );
    const primitive = outcome_of_void(
        rt,
        node_commonjs.assign_property(rt, text(rt, "x"), "id", number(1)),
    );
    switch (primitive) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const frozen = object.create_plain_object(rt);
    const freeze = test_runtime.lookup(rt, "Object.freeze");
    _ = try call_value(rt, freeze, undefined_value, &.{frozen});
    const frozen_assign = outcome_of_void(
        rt,
        node_commonjs.assign_property(rt, frozen, "id", number(1)),
    );
    switch (frozen_assign) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const frozen_delete = outcome_of_void(
        rt,
        node_commonjs.delete_key(rt, target, text(rt, "answer")),
    );
    switch (frozen_delete) {
        .value => {},
        .thrown => {
            return error.TestUnexpectedThrow;
        },
    }

    const method_target = object.create_plain_object(rt);
    const method = make_recorder(rt, "method", 1, number(9));
    try set_property(rt, method_target, "method", method);
    const method_result = try node_commonjs.call_method(rt, method_target, "method", &.{number(1)});
    try expect_number(method_result, 9);
    const registry = try fixture.value("registry");
    _ = try node_commonjs.call_collection(rt, state, "registry", "set", &.{ number(3), target });
    const registered = try node_commonjs.call_collection(
        rt,
        state,
        "registry",
        "get",
        &.{number(3)},
    );
    try testing.expectEqual(target, registered);
    try testing.expect(value_module.is_object(registry));
}

test "value helpers convert, join and make arrays, maps and errors" {
    //
    // The small helpers answer typeof names, truthiness and template text, join
    // strings, make arrays of text and values, make maps and the table key from the
    // globals, define the table under that key without writable, enumerable or
    // configurable, and make global errors with and without a code.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;

    try testing.expect(node_commonjs.is_truthy(text(rt, "x")));
    try testing.expect(!node_commonjs.is_truthy(text(rt, "")));
    try testing.expect(!node_commonjs.is_truthy(number(0)));
    try testing.expect(node_commonjs.is_truthy(object.create_plain_object(rt)));
    try expect_number(node_commonjs.number_value(2.5), 2.5);
    try testing.expectEqualStrings("undefined", node_commonjs.type_name_of(undefined_value));
    try testing.expectEqualStrings("object", node_commonjs.type_name_of(null_value));
    try testing.expectEqualStrings("boolean", node_commonjs.type_name_of(value_module.true_value));
    try testing.expectEqualStrings("number", node_commonjs.type_name_of(number(1)));
    try testing.expectEqualStrings("string", node_commonjs.type_name_of(text(rt, "x")));
    const symbol_value = try node_commonjs.make_table_key(rt);
    try testing.expectEqualStrings("symbol", node_commonjs.type_name_of(symbol_value));
    const bigint_value = try call_value(
        rt,
        test_runtime.lookup(rt, "BigInt"),
        undefined_value,
        &.{number(3)},
    );
    try testing.expectEqualStrings("bigint", node_commonjs.type_name_of(bigint_value));
    const module_function = try fixture.value("Module");
    try testing.expectEqualStrings("function", node_commonjs.type_name_of(module_function));
    const plain = object.create_plain_object(rt);
    try testing.expectEqualStrings("object", node_commonjs.type_name_of(plain));

    try expect_text(rt, try node_commonjs.template_text(rt, number(12)), "12");
    try expect_text(rt, try node_commonjs.template_text(rt, null_value), "null");
    const symbol_text = test_runtime.outcome_of(rt, node_commonjs.template_text(rt, symbol_value));
    try expect_error(
        rt,
        symbol_text,
        "TypeError",
        null,
        "Cannot convert a Symbol value to a string",
    );
    try expect_text(rt, try node_commonjs.join_text(rt, text(rt, "a"), text(rt, "b")), "ab");
    try expect_text(rt, try node_commonjs.append_words(rt, text(rt, "a"), "b"), "ab");
    try expect_text(rt, try node_commonjs.prepend_words(rt, "a", text(rt, "b")), "ab");

    const text_array = node_commonjs.make_text_array(rt, &.{ "one", "two" });
    try expect_text_list(rt, text_array, &.{ "one", "two" });
    const value_array = node_commonjs.make_value_array(rt, &.{ number(1), text(rt, "two") });
    try testing.expectEqual(@as(u64, 2), array_module.length_of(value_array));
    try expect_number(array_module.dense_elements_of(value_array)[0], 1);

    const map = try node_commonjs.make_map(rt);
    _ = try node_commonjs.call_method(rt, map, "set", &.{ text(rt, "key"), number(5) });
    try expect_number(try node_commonjs.call_method(rt, map, "get", &.{text(rt, "key")}), 5);
    const weak_map = try node_commonjs.make_weak_map(rt);
    const weak_key = object.create_plain_object(rt);
    _ = try node_commonjs.call_method(rt, weak_map, "set", &.{ weak_key, number(6) });
    try expect_number(try node_commonjs.call_method(rt, weak_map, "get", &.{weak_key}), 6);
    const description = try property(rt, symbol_value, "description");
    try expect_text(rt, description, "jsn.requireTable");

    const module = object.create_plain_object(rt);
    const table = make_table(rt, object.create_plain_object(rt));
    try node_commonjs.define_table(rt, state, module, table);
    const table_key = try fixture.value("tableKey");
    try testing.expectEqual(table, try node_commonjs.read_key(rt, module, table_key));
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, module, table_key, &descriptor);
    try testing.expect(found);
    try testing.expectEqual(table, descriptor.value);
    try testing.expect(descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(descriptor.fields & object.descriptor_field.configurable == 0);
    try expect_own_keys(rt, module, &.{});

    const plain_error = try node_commonjs.make_global_error(rt, "Error", text(rt, "went wrong"));
    try expect_text(rt, try property(rt, plain_error, "name"), "Error");
    try expect_text(rt, try property(rt, plain_error, "message"), "went wrong");
    try testing.expectEqual(undefined_value, try property(rt, plain_error, "code"));
    const coded = try node_commonjs.make_coded_error(
        rt,
        "TypeError",
        text(rt, "bad type"),
        "ERR_EXAMPLE",
    );
    try expect_text(rt, try property(rt, coded, "name"), "TypeError");
    try expect_text(rt, try property(rt, coded, "code"), "ERR_EXAMPLE");
    try expect_descriptor(rt, coded, "code", true, true, true);
}

test "invalid_arg_type names what was received" {
    //
    // The ERR_INVALID_ARG_TYPE message names undefined and null themselves, a
    // function by its name, an object by its constructor, an object with no
    // constructor name as an object, and other values by type with a shortened
    // showing, quoted for a string.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;

    const cases = [_]struct {
        actual: Value,
        received: []const u8,
    }{
        .{
            .actual = undefined_value,
            .received = " Received undefined",
        },
        .{
            .actual = null_value,
            .received = " Received null",
        },
        .{
            .actual = number(12),
            .received = " Received type number (12)",
        },
        .{
            .actual = value_module.true_value,
            .received = " Received type boolean (true)",
        },
        .{
            .actual = text(rt, "short"),
            .received = " Received type string ('short')",
        },
    };
    for (cases) |case| {
        try expect_text(rt, try node_commonjs.received_text(rt, case.actual), case.received);
    }
    const long_text = text(rt, "abcdefghijklmnopqrstuvwxyz0123456789");
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, long_text),
        " Received type string ('abcdefghijklmnopqrstuvwxy...')",
    );
    const symbol_value = try node_commonjs.make_table_key(rt);
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, symbol_value),
        " Received type symbol (Symbol(jsn.requireTable))",
    );
    const bigint_value = try call_value(
        rt,
        test_runtime.lookup(rt, "BigInt"),
        undefined_value,
        &.{number(3)},
    );
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, bigint_value),
        " Received type bigint (3)",
    );
    const named_function = make_recorder(rt, "namedFunction", 0, undefined_value);
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, named_function),
        " Received function namedFunction",
    );
    const module = try node_commonjs.construct_module(
        rt,
        fixture.state,
        text(rt, "/a.js"),
        undefined_value,
    );
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, module),
        " Received an instance of Module",
    );
    const null_prototype = object.create_object(rt, null_value);
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, null_prototype),
        " Received object",
    );
    const odd_constructor = object.create_plain_object(rt);
    try set_property(rt, odd_constructor, "constructor", text(rt, "not a constructor"));
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, odd_constructor),
        " Received object",
    );
    const null_constructor = object.create_plain_object(rt);
    try set_property(rt, null_constructor, "constructor", null_value);
    try expect_text(
        rt,
        try node_commonjs.received_text(rt, null_constructor),
        " Received object",
    );

    const error_value = try node_commonjs.invalid_arg_type(rt, "id", "of type string", number(4));
    try expect_text(rt, try property(rt, error_value, "name"), "TypeError");
    try expect_text(rt, try property(rt, error_value, "code"), "ERR_INVALID_ARG_TYPE");
    try expect_text(
        rt,
        try property(rt, error_value, "message"),
        "The \"id\" argument must be of type string. Received type number (4)",
    );
}

test "update_children and slashes follow the JavaScript" {
    //
    // A child is pushed onto a parent's children, twice without scanning and once
    // with scanning, and nowhere for a missing parent or falsy children. Slashes
    // converts backslashes only when the path separator is a backslash.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const parent = object.create_plain_object(rt);
    const children = node_shared.make_array(rt);
    try set_property(rt, parent, "children", children);
    const child = object.create_plain_object(rt);
    try node_commonjs.update_children(rt, parent, child, false);
    try node_commonjs.update_children(rt, parent, child, false);
    try node_commonjs.update_children(rt, parent, child, true);
    try testing.expectEqual(@as(u64, 2), array_module.length_of(children));
    const other = object.create_plain_object(rt);
    try node_commonjs.update_children(rt, parent, other, true);
    try testing.expectEqual(@as(u64, 3), array_module.length_of(children));
    try node_commonjs.update_children(rt, undefined_value, child, false);
    try node_commonjs.update_children(rt, null_value, child, true);
    const childless = object.create_plain_object(rt);
    try node_commonjs.update_children(rt, childless, child, false);
    try set_property(rt, childless, "children", null_value);
    try node_commonjs.update_children(rt, childless, child, false);
    const push_recorder = make_recorder(rt, "push", 1, number(1));
    const custom_children = object.create_plain_object(rt);
    try set_property(rt, custom_children, "push", push_recorder);
    try set_property(rt, childless, "children", custom_children);
    try node_commonjs.update_children(rt, childless, child, false);
    const push_calls = try recorder_calls(rt, push_recorder);
    try testing.expectEqual(@as(u64, 1), array_module.length_of(push_calls));

    try expect_text(rt, try node_commonjs.slashes(rt, state, text(rt, "a\\b")), "a\\b");
    try expect_number(try node_commonjs.slashes(rt, state, number(3)), 3);
    try set_property(rt, fixture.path, "sep", text(rt, "\\"));
    try expect_text(rt, try node_commonjs.slashes(rt, state, text(rt, "a\\b\\c")), "a/b/c");
    try expect_text(rt, try node_commonjs.slashes(rt, state, text(rt, "a/b")), "a/b");
}

test "node_module_paths lists the node_modules folders" {
    //
    // The folders run from the module's folder up to the root, skipping a folder
    // named node_modules, with "/node_modules" once at the end; the root gives only
    // "/node_modules", a relative folder is resolved first, and backslash separators
    // are made slashes.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;

    try expect_text_list(
        rt,
        try node_commonjs.node_module_paths(rt, state, text(rt, "/")),
        &.{"/node_modules"},
    );
    try expect_text_list(
        rt,
        try node_commonjs.node_module_paths(rt, state, text(rt, "/a/b")),
        &.{ "/a/b/node_modules", "/a/node_modules", "/node_modules" },
    );
    try expect_text_list(
        rt,
        try node_commonjs.node_module_paths(rt, state, text(rt, "/a/node_modules/b")),
        &.{ "/a/node_modules/b/node_modules", "/a/node_modules", "/node_modules" },
    );
    try expect_text_list(
        rt,
        try node_commonjs.node_module_paths(rt, state, text(rt, "/node_modules")),
        &.{"/node_modules"},
    );
    try expect_text_list(
        rt,
        try node_commonjs.node_module_paths(rt, state, text(rt, "a/b")),
        &.{
            "/work/a/b/node_modules", "/work/a/node_modules",
            "/work/node_modules",     "/node_modules",
        },
    );
    const paths_function = try fixture.value("nodeModulePaths");
    const through_export = try call_value(rt, paths_function, undefined_value, &.{text(rt, "/x")});
    try expect_text_list(rt, through_export, &.{ "/x/node_modules", "/node_modules" });
    const constructed = try function.construct(
        rt,
        paths_function,
        &.{text(rt, "/x")},
        paths_function,
    );
    try expect_text_list(rt, constructed, &.{ "/x/node_modules", "/node_modules" });

    const paths = node_commonjs.make_value_array(
        rt,
        &.{ text(rt, "/a/node_modules"), text(rt, "/node_modules"), text(rt, "/node_modules") },
    );
    const filter = node_commonjs.make_paths_filter(rt, paths);
    try expect_function(rt, filter, "", 2, false);
    const prototype_value = try property(rt, filter, "prototype");
    try testing.expectEqual(undefined_value, prototype_value);
    try testing.expectEqual(
        value_module.true_value,
        try call_value(rt, filter, undefined_value, &.{ text(rt, "/a/node_modules"), number(0) }),
    );
    try testing.expectEqual(
        value_module.false_value,
        try call_value(rt, filter, undefined_value, &.{ text(rt, "/node_modules"), number(1) }),
    );
    try testing.expectEqual(
        value_module.true_value,
        try call_value(rt, filter, undefined_value, &.{ text(rt, "/node_modules"), number(2) }),
    );
    const filter_construct = test_runtime.outcome_of(
        rt,
        function.construct(rt, filter, &.{}, filter),
    );
    switch (filter_construct) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }

    var windows: Fixture = undefined;
    try windows.init("\\");
    defer windows.deinit();
    const windows_paths = try node_commonjs.node_module_paths(
        windows.rt,
        windows.state,
        text(windows.rt, "/a/b"),
    );
    try expect_text_list(
        windows.rt,
        windows_paths,
        &.{ "/a/b/node_modules", "/a/node_modules", "/node_modules" },
    );
}

test "is_builtin answers for bare, scheme and scheme-only names" {
    //
    // Bare and node: names of listed modules are built in, the scheme-only modules
    // are built in with the scheme and not without it, other names and non-strings
    // are not, and the list is read as it stands, so a name added to builtinModules
    // becomes built in.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const is_builtin = try fixture.value("isBuiltin");

    const yes = [_][]const u8{
        "path", "node:path", "fs/promises", "node:fs/promises", "assert/strict",
        "node:sea", "node:sqlite", "node:test", "node:test/reporters", "_stream_readable",
    };
    for (yes) |name| {
        const answer = try call_value(rt, is_builtin, undefined_value, &.{text(rt, name)});
        try testing.expectEqual(value_module.true_value, answer);
    }
    const no = [_][]const u8{
        "sea", "sqlite", "test", "node:nope", "nope", "", "node:", "path/posix/extra",
        "constants", "punycode", "domain", "sys", "_http_agent", "node:constants",
    };
    for (no) |name| {
        const answer = try call_value(rt, is_builtin, undefined_value, &.{text(rt, name)});
        try testing.expectEqual(value_module.false_value, answer);
    }
    try testing.expectEqual(
        value_module.false_value,
        try node_commonjs.is_builtin_value(rt, state, number(3)),
    );
    try testing.expectEqual(
        value_module.false_value,
        try node_commonjs.is_builtin_value(rt, state, undefined_value),
    );
    try testing.expectEqual(
        value_module.false_value,
        try node_commonjs.is_builtin_value(rt, state, null_value),
    );
    const builtin_modules = try fixture.value("builtinModules");
    array_module.append(rt, builtin_modules, text(rt, "custom-builtin"));
    try testing.expectEqual(
        value_module.true_value,
        try node_commonjs.is_builtin_value(rt, state, text(rt, "custom-builtin")),
    );
    const includes = make_recorder(rt, "includes", 1, text(rt, "yes"));
    try set_property(rt, builtin_modules, "includes", includes);
    try expect_text(
        rt,
        try node_commonjs.is_builtin_value(rt, state, text(rt, "path")),
        "yes",
    );
    const constructed = try function.construct(
        rt,
        is_builtin,
        &.{text(rt, "path")},
        is_builtin,
    );
    try testing.expect(value_module.is_object(constructed));
    try testing.expect(!object.is_array(constructed));
}

test "Module constructor assigns its fields in order" {
    //
    // A new Module holds its id, the dirname of the id as its path, an empty exports
    // object, a null filename, loaded false and an empty children array, in that key
    // order, joins its parent's children and records its parent; the id defaults to
    // the empty string, a plain call assigns on its this, and a subclass instance
    // keeps the subclass prototype.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const constructor = try fixture.value("Module");

    const parent = try node_commonjs.construct_module(
        rt,
        state,
        text(rt, "/app/main.js"),
        undefined_value,
    );
    const module = try function.construct(
        rt,
        constructor,
        &.{ text(rt, "/app/lib/helper.js"), parent },
        constructor,
    );
    try expect_text(rt, try property(rt, module, "id"), "/app/lib/helper.js");
    try expect_text(rt, try property(rt, module, "path"), "/app/lib");
    const exports = try property(rt, module, "exports");
    try testing.expect(value_module.is_object(exports));
    try expect_own_keys(rt, exports, &.{});
    try testing.expectEqual(null_value, try property(rt, module, "filename"));
    try testing.expectEqual(value_module.false_value, try property(rt, module, "loaded"));
    const children = try property(rt, module, "children");
    try testing.expect(object.is_array(children));
    try testing.expectEqual(@as(u64, 0), array_module.length_of(children));
    try expect_own_keys(
        rt,
        module,
        &.{ "id", "path", "exports", "filename", "loaded", "children" },
    );
    for ([_][]const u8{ "id", "path", "exports", "filename", "loaded", "children" }) |name| {
        try expect_descriptor(rt, module, name, true, true, true);
    }
    const parent_children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(parent_children));
    try testing.expectEqual(module, array_module.dense_elements_of(parent_children)[0]);
    const recorded_parent = try node_commonjs.call_collection(
        rt,
        state,
        "parents",
        "get",
        &.{module},
    );
    try testing.expectEqual(parent, recorded_parent);
    const prototype = try property(rt, constructor, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, module));

    const defaulted = try function.construct(rt, constructor, &.{}, constructor);
    try expect_text(rt, try property(rt, defaulted, "id"), "");
    try expect_text(rt, try property(rt, defaulted, "path"), ".");
    const undefined_id = try function.construct(
        rt,
        constructor,
        &.{undefined_value},
        constructor,
    );
    try expect_text(rt, try property(rt, undefined_id, "id"), "");

    const target = object.create_plain_object(rt);
    const plain_result = try call_value(rt, constructor, target, &.{text(rt, "/x/y.js")});
    try testing.expectEqual(undefined_value, plain_result);
    try expect_text(rt, try property(rt, target, "id"), "/x/y.js");
    try expect_text(rt, try property(rt, target, "path"), "/x");
    const no_this = call_outcome(rt, constructor, undefined_value, &.{text(rt, "/x.js")});
    try expect_error(
        rt,
        no_this,
        "TypeError",
        null,
        "Cannot set properties of undefined (setting 'id')",
    );
    const primitive_this = call_outcome(rt, constructor, text(rt, "x"), &.{text(rt, "/x.js")});
    switch (primitive_this) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    const bad_id_target = object.create_plain_object(rt);
    const bad_id = call_outcome(rt, constructor, bad_id_target, &.{number(1)});
    switch (bad_id) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        },
    }
    try expect_number(try property(rt, bad_id_target, "id"), 1);
    try testing.expectEqual(undefined_value, try property(rt, bad_id_target, "path"));

    const subclass_prototype = object.create_plain_object(rt);
    const subclass = make_recorder(rt, "SubModule", 0, undefined_value);
    try set_property(rt, subclass, "prototype", subclass_prototype);
    const subclassed = try function.construct(
        rt,
        constructor,
        &.{text(rt, "/sub.js")},
        subclass,
    );
    try testing.expectEqual(subclass_prototype, try object.get_prototype_of(rt, subclassed));
    try expect_text(rt, try property(rt, subclassed, "id"), "/sub.js");

    const direct = object.create_plain_object(rt);
    try node_commonjs.module_constructor(rt, state, direct, text(rt, "/direct.js"), parent);
    try expect_text(rt, try property(rt, direct, "path"), "/");
}

test "loader runs a CommonJS module and finish gives its exports" {
    //
    // The loader records the factory, makes the entry module with id ".", its
    // filename, path, paths and require table, puts it in the registry, cache and
    // main module, and runs its factory with undefined this and its exports, require,
    // module, filename and path; requiring a helper inside runs the helper factory
    // and caches its exports, and finish marks the module loaded.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/lib/helper.js", &.{}, &.{}),
            module_info("node:path", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const dummy = try make_module(rt, state, "/elsewhere.js", "/elsewhere.js", "/");
    const early_require = try node_commonjs.make_require_function(rt, state, dummy);
    try testing.expectEqual(undefined_value, try property(rt, early_require, "main"));

    const helper_table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    const helper_factory = make_factory(rt, "exports", undefined_value, undefined_value);
    try seed_factory(rt, state, 1, helper_table, helper_factory);
    const main_table = make_table(
        rt,
        try table_entries(rt, &.{ "./lib/helper.js", "node:path" }, &.{ 1, 2 }),
    );
    const main_factory = make_factory(rt, "require", text(rt, "./lib/helper.js"), undefined_value);
    const meta = object.create_plain_object(rt);
    module_records.record_of(rt, 0).import_meta = meta;
    const loader = try fixture.value("loader");
    const module = try call_value(
        rt,
        loader,
        undefined_value,
        &.{ meta, main_table, main_factory },
    );
    try expect_text(rt, try property(rt, module, "id"), ".");
    try expect_text(rt, try property(rt, module, "filename"), "/app/main.js");
    try expect_text(rt, try property(rt, module, "path"), "/app");
    try expect_text_list(
        rt,
        try property(rt, module, "paths"),
        &.{ "/app/node_modules", "/node_modules" },
    );
    try testing.expectEqual(value_module.false_value, try property(rt, module, "loaded"));
    try expect_own_keys(
        rt,
        module,
        &.{ "id", "path", "exports", "filename", "loaded", "children", "paths" },
    );
    const table_key = try fixture.value("tableKey");
    try testing.expectEqual(main_table, try node_commonjs.read_key(rt, module, table_key));
    var table_descriptor: object.PropertyDescriptor = .{};
    const table_found = try object.get_own_property(rt, module, table_key, &table_descriptor);
    try testing.expect(table_found);
    try testing.expect(table_descriptor.fields & object.descriptor_field.writable == 0);
    try testing.expect(table_descriptor.fields & object.descriptor_field.enumerable == 0);
    try testing.expect(table_descriptor.fields & object.descriptor_field.configurable == 0);
    const symbols = try call_value(
        rt,
        test_runtime.lookup(rt, "Object.getOwnPropertySymbols"),
        undefined_value,
        &.{module},
    );
    try testing.expectEqual(@as(u64, 1), array_module.length_of(symbols));
    try testing.expectEqual(table_key, array_module.dense_elements_of(symbols)[0]);

    const exports = try property(rt, module, "exports");
    const first = try property(rt, exports, "first");
    const second = try property(rt, exports, "second");
    try testing.expectEqual(first, second);
    try expect_number(try property(rt, first, "answer"), 42);
    const children = try property(rt, module, "children");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(children));
    const helper_module = array_module.dense_elements_of(children)[0];
    try expect_text(rt, try property(rt, helper_module, "id"), "/app/lib/helper.js");
    try expect_text(rt, try property(rt, helper_module, "filename"), "/app/lib/helper.js");
    try expect_text(rt, try property(rt, helper_module, "path"), "/app/lib");
    try testing.expectEqual(value_module.true_value, try property(rt, helper_module, "loaded"));
    try testing.expectEqual(first, try property(rt, helper_module, "exports"));
    const cache = try fixture.value("cache");
    try testing.expectEqual(
        module,
        try node_commonjs.read_key(rt, cache, text(rt, "/app/main.js")),
    );
    try testing.expectEqual(
        helper_module,
        try node_commonjs.read_key(rt, cache, text(rt, "/app/lib/helper.js")),
    );
    try testing.expectEqual(module, try fixture.value("mainModule"));
    const registered = try node_commonjs.call_collection(
        rt,
        state,
        "registry",
        "get",
        &.{number(0)},
    );
    try testing.expectEqual(module, registered);
    const factory_record = try node_commonjs.call_collection(
        rt,
        state,
        "factories",
        "get",
        &.{number(0)},
    );
    try testing.expectEqual(main_table, try property(rt, factory_record, "table"));
    try testing.expectEqual(main_factory, try property(rt, factory_record, "factory"));
    try expect_own_keys(rt, factory_record, &.{ "table", "factory" });

    try testing.expectEqual(undefined_value, try factory_value(rt, main_factory, "this"));
    const factory_arguments = try factory_value(rt, main_factory, "arguments");
    const argument_values = array_module.dense_elements_of(factory_arguments);
    try testing.expectEqual(exports, argument_values[0]);
    const require_function = argument_values[1];
    try expect_function(rt, require_function, "require", 1, true);
    try testing.expectEqual(module, argument_values[2]);
    try expect_text(rt, argument_values[3], "/app/main.js");
    try expect_text(rt, argument_values[4], "/app");
    try testing.expectEqual(module, try property(rt, require_function, "main"));
    try testing.expectEqual(cache, try property(rt, require_function, "cache"));
    try expect_own_keys(rt, require_function, &.{ "resolve", "main", "cache" });
    try expect_descriptor(rt, require_function, "resolve", true, true, true);
    try expect_descriptor(rt, require_function, "main", true, true, true);
    try expect_descriptor(rt, require_function, "cache", true, true, true);
    const resolve_function = try property(rt, require_function, "resolve");
    try expect_function(rt, resolve_function, "resolve", 2, true);
    try expect_own_keys(rt, resolve_function, &.{"paths"});
    const paths_function = try property(rt, resolve_function, "paths");
    try expect_function(rt, paths_function, "paths", 1, true);

    const finish = try property(rt, loader, "finish");
    const finished = try call_value(rt, finish, undefined_value, &.{module});
    try testing.expectEqual(exports, finished);
    try testing.expectEqual(value_module.true_value, try property(rt, module, "loaded"));
    try testing.expectEqual(exports, try node_commonjs.loader_finish(rt, module));
    const named = try property(rt, loader, "named");
    try set_property(rt, exports, "namedValue", number(11));
    try expect_number(
        try call_value(rt, named, undefined_value, &.{ exports, text(rt, "namedValue") }),
        11,
    );
    try testing.expectEqual(
        module,
        try node_commonjs.loader_named(rt, require_function, text(rt, "main")),
    );
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.loader_named(rt, number(3), text(rt, "x")),
    );
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.loader_named(rt, null_value, text(rt, "x")),
    );
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.loader_named(rt, text(rt, "abc"), text(rt, "x")),
    );
    const constructed_finish = try function.construct(rt, finish, &.{module}, finish);
    try testing.expectEqual(exports, constructed_finish);
}

test "create_module, run_factory and loader with a missing meta" {
    //
    // create_module takes its parent from the require stack, run_factory reads the
    // factory's call property and passes the module's values, and the loader with an
    // import.meta no module has records its factory under -1 and then throws the
    // module index error.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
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
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/helper.js", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const require_stack = try fixture.value("requireStack");
    _ = try node_commonjs.call_method(rt, require_stack, "push", &.{parent});
    const table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    const module = try node_commonjs.create_module(rt, state, number(1), table);
    _ = try node_commonjs.call_method(rt, require_stack, "pop", &.{});
    try expect_text(rt, try property(rt, module, "id"), "/app/helper.js");
    const parent_children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(parent_children));
    try testing.expectEqual(module, array_module.dense_elements_of(parent_children)[0]);
    try testing.expectEqual(undefined_value, try fixture.value("mainModule"));

    const factory = make_factory(rt, "exports", undefined_value, undefined_value);
    try node_commonjs.run_factory(rt, state, module, factory);
    try expect_number(try property(rt, try property(rt, module, "exports"), "answer"), 42);
    try testing.expectEqual(undefined_value, try factory_value(rt, factory, "this"));

    const record = try node_commonjs.make_factory_record(rt, table, factory);
    try testing.expectEqual(table, try property(rt, record, "table"));
    try testing.expectEqual(factory, try property(rt, record, "factory"));

    const missing_meta = object.create_plain_object(rt);
    const outcome = test_runtime.outcome_of(
        rt,
        node_commonjs.loader(rt, state, missing_meta, table, factory),
    );
    try expect_error(rt, outcome, "TypeError", null, "The module index is out of range");
    const recorded = try node_commonjs.call_collection(
        rt,
        state,
        "factories",
        "get",
        &.{number(-1)},
    );
    try testing.expectEqual(table, try property(rt, recorded, "table"));
}

test "require cycle gives the exports as they stand" {
    //
    // Two CommonJS modules requiring each other: the inner require of the first gives
    // its exports with the name it set before requiring, both modules end loaded and
    // cached, and each is the other's child once.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/a.js", &.{}, &.{}),
            module_info("/app/b.js", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const a_table = make_table(rt, try table_entries(rt, &.{"./b.js"}, &.{2}));
    const a_factory = make_factory(rt, "cycle", text(rt, "./b.js"), undefined_value);
    try seed_factory(rt, state, 1, a_table, a_factory);
    const b_table = make_table(rt, try table_entries(rt, &.{"./a.js"}, &.{1}));
    const b_factory = make_factory(rt, "cycle", text(rt, "./a.js"), undefined_value);
    try seed_factory(rt, state, 2, b_table, b_factory);
    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const parent_table = make_table(rt, try table_entries(rt, &.{"./a.js"}, &.{1}));
    try node_commonjs.define_table(rt, state, parent, parent_table);
    const require_function = try node_commonjs.make_require_function(rt, state, parent);
    const a_exports = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./a.js")},
    );
    try expect_text(rt, try property(rt, a_exports, "name"), "cycle");
    try expect_text(rt, try property(rt, a_exports, "otherName"), "cycle");
    const cache = try fixture.value("cache");
    const a_module = try node_commonjs.read_key(rt, cache, text(rt, "/app/a.js"));
    const b_module = try node_commonjs.read_key(rt, cache, text(rt, "/app/b.js"));
    try testing.expectEqual(value_module.true_value, try property(rt, a_module, "loaded"));
    try testing.expectEqual(value_module.true_value, try property(rt, b_module, "loaded"));
    const a_children = try property(rt, a_module, "children");
    const b_children = try property(rt, b_module, "children");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(a_children));
    try testing.expectEqual(@as(u64, 1), array_module.length_of(b_children));
    try testing.expectEqual(b_module, array_module.dense_elements_of(a_children)[0]);
    try testing.expectEqual(a_module, array_module.dense_elements_of(b_children)[0]);
    const again = try call_value(rt, require_function, undefined_value, &.{text(rt, "./a.js")});
    try testing.expectEqual(a_exports, again);
    try expect_number(try factory_value(rt, a_factory, "count"), 1);
    const parent_children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 1), array_module.length_of(parent_children));
}

test "a factory that threw runs again on the next require" {
    //
    // When a CommonJS module's code throws, the module is taken out of the registry,
    // the cache and its parent's children, the thrown value reaches the requirer, and
    // requiring it again runs the factory again; after it succeeds its exports are
    // cached and the factory does not run a third time.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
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
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/flaky.js", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const thrown = try node_commonjs.make_global_error(rt, "Error", text(rt, "flaky failed"));
    const table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    const factory = make_factory(rt, "throw-once", undefined_value, thrown);
    try seed_factory(rt, state, 1, table, factory);
    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const parent_table = make_table(rt, try table_entries(rt, &.{"./flaky.js"}, &.{1}));
    try node_commonjs.define_table(rt, state, parent, parent_table);
    const require_function = try node_commonjs.make_require_function(rt, state, parent);
    const first = call_outcome(rt, require_function, undefined_value, &.{text(rt, "./flaky.js")});
    switch (first) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |value| {
            try testing.expectEqual(thrown, value);
        },
    }
    const cache = try fixture.value("cache");
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.read_key(rt, cache, text(rt, "/app/flaky.js")),
    );
    const registered = try node_commonjs.call_collection(
        rt,
        state,
        "registry",
        "get",
        &.{number(1)},
    );
    try testing.expectEqual(undefined_value, registered);
    const parent_children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(parent_children));
    const require_stack = try fixture.value("requireStack");
    try expect_number(try property(rt, require_stack, "length"), 0);

    const exports = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./flaky.js")},
    );
    try expect_number(try property(rt, exports, "runs"), 2);
    const again = try call_value(rt, require_function, undefined_value, &.{text(rt, "./flaky.js")});
    try testing.expectEqual(exports, again);
    try expect_number(try factory_value(rt, factory, "count"), 2);
    try testing.expectEqual(@as(u64, 1), array_module.length_of(parent_children));

    const always_table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    const always_factory = make_factory(rt, "throw-always", undefined_value, thrown);
    try seed_factory(rt, state, 1, always_table, always_factory);
    const registry = try fixture.value("registry");
    _ = try node_commonjs.call_method(rt, registry, "delete", &.{number(1)});
    try node_commonjs.delete_key(rt, cache, text(rt, "/app/flaky.js"));
    const failed = call_outcome(rt, require_function, undefined_value, &.{text(rt, "./flaky.js")});
    switch (failed) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |value| {
            try testing.expectEqual(thrown, value);
        },
    }
    try expect_number(try factory_value(rt, always_factory, "count"), 1);
}

test "require gives built-in, JSON and ES module values" {
    //
    // Requiring a built-in module gives its default export, a JSON module its value,
    // an ES module with a module.exports export that value and any other ES module
    // its require facade with __esModule; each is kept in the registry and cache as a
    // loaded module, and a second require gives the same value.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const path_default = fixture.path;
    const json_value = object.create_plain_object(rt);
    try set_property(rt, json_value, "setting", number(3));
    const esm_default = object.create_plain_object(rt);
    const esm_other = number(8);
    const legacy_exports = object.create_plain_object(rt);
    const path_exports = [_]ExportInfo{export_record("default", 0)};
    const json_exports = [_]ExportInfo{export_record("default", 1)};
    const esm_exports = [_]ExportInfo{
        export_record("default", 2),
        export_record("other", 3),
    };
    const legacy_module_exports = [_]ExportInfo{export_record("module.exports", 4)};
    var program: Program(5) = .{
        .program = .{
            .module_count = 5,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("node:path", &path_exports, &.{}),
            module_info("/app/data.json", &json_exports, &.{}),
            module_info("/app/esm.mjs", &esm_exports, &.{}),
            module_info("/app/legacy.mjs", &legacy_module_exports, &.{}),
        },
    };
    var globals = [_]u64{ path_default, json_value, esm_default, esm_other, legacy_exports };
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);
    const path_namespace = object.create_plain_object(rt);
    try set_property(rt, path_namespace, "default", path_default);
    mark_evaluated(rt, 1, path_namespace);
    const json_namespace = object.create_plain_object(rt);
    try set_property(rt, json_namespace, "default", json_value);
    mark_evaluated(rt, 2, json_namespace);
    const esm_namespace = object.create_plain_object(rt);
    try set_property(rt, esm_namespace, "default", esm_default);
    try set_property(rt, esm_namespace, "other", esm_other);
    mark_evaluated(rt, 3, esm_namespace);
    const legacy_namespace = object.create_plain_object(rt);
    try set_property(rt, legacy_namespace, "module.exports", legacy_exports);
    mark_evaluated(rt, 4, legacy_namespace);

    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const entries = try table_entries(
        rt,
        &.{ "path", "node:path", "./data.json", "./esm.mjs", "./legacy.mjs" },
        &.{ 1, 1, 2, 3, 4 },
    );
    const table = make_table(rt, entries);
    try node_commonjs.define_table(rt, state, parent, table);
    const require_function = try node_commonjs.make_require_function(rt, state, parent);

    const required_path = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "path")},
    );
    try testing.expectEqual(path_default, required_path);
    const required_node_path = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "node:path")},
    );
    try testing.expectEqual(path_default, required_node_path);
    const cache = try fixture.value("cache");
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.read_key(rt, cache, text(rt, "node:path")),
    );

    const required_json = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./data.json")},
    );
    try testing.expectEqual(json_value, required_json);
    const json_module = try node_commonjs.read_key(rt, cache, text(rt, "/app/data.json"));
    try expect_text(rt, try property(rt, json_module, "id"), "/app/data.json");
    try expect_text(rt, try property(rt, json_module, "filename"), "/app/data.json");
    try expect_text(rt, try property(rt, json_module, "path"), "/app");
    try expect_text_list(
        rt,
        try property(rt, json_module, "paths"),
        &.{ "/app/node_modules", "/node_modules" },
    );
    try testing.expectEqual(value_module.true_value, try property(rt, json_module, "loaded"));
    try testing.expectEqual(json_value, try property(rt, json_module, "exports"));

    const required_esm = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./esm.mjs")},
    );
    try testing.expectEqual(value_module.true_value, try property(rt, required_esm, "__esModule"));
    try testing.expectEqual(esm_default, try property(rt, required_esm, "default"));
    try expect_number(try property(rt, required_esm, "other"), 8);
    const esm_module = try node_commonjs.read_key(rt, cache, text(rt, "/app/esm.mjs"));
    try testing.expectEqual(required_esm, try property(rt, esm_module, "exports"));
    const required_esm_again = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./esm.mjs")},
    );
    try testing.expectEqual(required_esm, required_esm_again);

    const required_legacy = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./legacy.mjs")},
    );
    try testing.expectEqual(legacy_exports, required_legacy);
    const parent_children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 3), array_module.length_of(parent_children));
}

test "require.resolve and resolve.paths answer from the module" {
    //
    // Resolve gives the request itself for a built-in module and the filename for a
    // file, and throws MODULE_NOT_FOUND for a request naming no module, a node:
    // request included. Paths gives null for a built-in, the module's path for a
    // relative request and a copy of the module's paths for a bare specifier. Both
    // throw ERR_INVALID_ARG_TYPE for a request that is not a string.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("node:path", &.{}, &.{}),
            module_info("/app/helper.js", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const table = make_table(
        rt,
        try table_entries(rt, &.{ "path", "node:path", "./helper.js" }, &.{ 1, 1, 2 }),
    );
    try node_commonjs.define_table(rt, state, parent, table);
    const require_function = try node_commonjs.make_require_function(rt, state, parent);
    const resolve_function = try property(rt, require_function, "resolve");
    try expect_text(
        rt,
        try call_value(rt, resolve_function, undefined_value, &.{text(rt, "path")}),
        "path",
    );
    try expect_text(
        rt,
        try call_value(rt, resolve_function, undefined_value, &.{text(rt, "node:path")}),
        "node:path",
    );
    try expect_text(
        rt,
        try call_value(rt, resolve_function, undefined_value, &.{text(rt, "./helper.js")}),
        "/app/helper.js",
    );
    try expect_text(
        rt,
        try node_commonjs.resolve_filename(rt, state, parent, text(rt, "./helper.js")),
        "/app/helper.js",
    );
    const missing = call_outcome(
        rt,
        resolve_function,
        undefined_value,
        &.{text(rt, "./missing.js")},
    );
    try expect_error(
        rt,
        missing,
        "Error",
        "MODULE_NOT_FOUND",
        "Cannot find module './missing.js'\nRequire stack:\n- /app/main.js",
    );
    const missing_builtin = call_outcome(
        rt,
        resolve_function,
        undefined_value,
        &.{text(rt, "node:nope")},
    );
    switch (missing_builtin) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "MODULE_NOT_FOUND");
        },
    }
    const bad_request = call_outcome(rt, resolve_function, undefined_value, &.{number(3)});
    try expect_error(
        rt,
        bad_request,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"request\" argument must be of type string. Received type number (3)",
    );

    const paths_function = try property(rt, resolve_function, "paths");
    try testing.expectEqual(
        null_value,
        try call_value(rt, paths_function, undefined_value, &.{text(rt, "path")}),
    );
    try testing.expectEqual(
        null_value,
        try call_value(rt, paths_function, undefined_value, &.{text(rt, "node:test")}),
    );
    for ([_][]const u8{ "./helper.js", "../helper.js", ".", ".." }) |request| {
        const answer = try call_value(rt, paths_function, undefined_value, &.{text(rt, request)});
        try expect_text_list(rt, answer, &.{"/app"});
    }
    const bare_paths = try call_value(
        rt,
        paths_function,
        undefined_value,
        &.{text(rt, "some-package")},
    );
    try expect_text_list(rt, bare_paths, &.{ "/app/node_modules", "/node_modules" });
    array_module.append(rt, bare_paths, text(rt, "/extra"));
    const module_paths = try property(rt, parent, "paths");
    try testing.expectEqual(@as(u64, 2), array_module.length_of(module_paths));
    const bad_paths = call_outcome(rt, paths_function, undefined_value, &.{null_value});
    try expect_error(
        rt,
        bad_paths,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"request\" argument must be of type string. Received null",
    );
    try testing.expect(try node_commonjs.request_is_relative(rt, text(rt, "./x")));
    try testing.expect(try node_commonjs.request_is_relative(rt, text(rt, "..")));
    try testing.expect(!try node_commonjs.request_is_relative(rt, text(rt, "/x")));
    try testing.expect(try node_commonjs.request_is_path(rt, text(rt, "/x")));
    try testing.expect(try node_commonjs.request_is_path(rt, text(rt, ".")));
    try testing.expect(!try node_commonjs.request_is_path(rt, text(rt, "package")));
}

test "require errors carry the require stack and codes" {
    //
    // A missing module throws MODULE_NOT_FOUND with the filenames of the requiring
    // chain in its message and as its requireStack, a node: request naming no
    // built-in module throws ERR_UNKNOWN_BUILTIN_MODULE, and Module.prototype.require
    // validates its id before requiring.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const constructor = try fixture.value("Module");
    const grandparent = try node_commonjs.construct_module(
        rt,
        state,
        text(rt, "/app/main.js"),
        undefined_value,
    );
    try set_property(rt, grandparent, "filename", text(rt, "/app/main.js"));
    const parent = try node_commonjs.construct_module(
        rt,
        state,
        text(rt, "/app/helper.js"),
        grandparent,
    );
    try set_property(rt, parent, "filename", text(rt, "/app/helper.js"));
    try set_property(rt, parent, "path", text(rt, "/app"));
    const paths = try node_commonjs.node_module_paths(rt, state, text(rt, "/app"));
    try set_property(rt, parent, "paths", paths);

    const stack = try node_commonjs.require_stack_of(rt, state, parent);
    try expect_text_list(rt, stack, &.{ "/app/helper.js", "/app/main.js" });
    const no_filename = try node_commonjs.construct_module(
        rt,
        state,
        text(rt, "/app/other.js"),
        parent,
    );
    const skipped = try node_commonjs.require_stack_of(rt, state, no_filename);
    try expect_text_list(rt, skipped, &.{ "/app/helper.js", "/app/main.js" });

    const error_value = try node_commonjs.not_found_error(
        rt,
        state,
        parent,
        text(rt, "./missing.js"),
    );
    try expect_text(rt, try property(rt, error_value, "name"), "Error");
    try expect_text(rt, try property(rt, error_value, "code"), "MODULE_NOT_FOUND");
    try expect_text(
        rt,
        try property(rt, error_value, "message"),
        "Cannot find module './missing.js'\nRequire stack:\n- /app/helper.js\n- /app/main.js",
    );
    try expect_text_list(
        rt,
        try property(rt, error_value, "requireStack"),
        &.{ "/app/helper.js", "/app/main.js" },
    );
    try expect_descriptor(rt, error_value, "code", true, true, true);
    try expect_descriptor(rt, error_value, "requireStack", true, true, true);
    const bare_error = try node_commonjs.not_found_error(
        rt,
        state,
        undefined_value,
        text(rt, "missing"),
    );
    try expect_text(
        rt,
        try property(rt, bare_error, "message"),
        "Cannot find module 'missing'",
    );
    try expect_text_list(rt, try property(rt, bare_error, "requireStack"), &.{});

    const require_function = try node_commonjs.make_require_function(rt, state, parent);
    const unknown = call_outcome(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "node:nope")},
    );
    try expect_error(
        rt,
        unknown,
        "Error",
        "ERR_UNKNOWN_BUILTIN_MODULE",
        "No such built-in module: node:nope",
    );
    const scheme_only = call_outcome(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "node:sea")},
    );
    try expect_error(
        rt,
        scheme_only,
        "Error",
        "ERR_UNKNOWN_BUILTIN_MODULE",
        "No such built-in module: node:sea",
    );
    const missing = call_outcome(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./missing.js")},
    );
    try expect_error(
        rt,
        missing,
        "Error",
        "MODULE_NOT_FOUND",
        "Cannot find module './missing.js'\nRequire stack:\n- /app/helper.js\n- /app/main.js",
    );

    const prototype = try property(rt, constructor, "prototype");
    const prototype_require = try property(rt, prototype, "require");
    const bad_id = call_outcome(rt, prototype_require, parent, &.{number(2)});
    try expect_error(
        rt,
        bad_id,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"id\" argument must be of type string. Received type number (2)",
    );
    const empty_id = call_outcome(rt, prototype_require, parent, &.{text(rt, "")});
    try expect_error(
        rt,
        empty_id,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'id' must be a non-empty string. Received ''",
    );
    const no_id = call_outcome(rt, prototype_require, parent, &.{});
    try expect_error(
        rt,
        no_id,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"id\" argument must be of type string. Received undefined",
    );
}

test "forget_module clears the registry, cache and children" {
    //
    // Forgetting a module removes it from the registry and cache and from its
    // parent's children, and forgetting a module the registry does not hold, or one
    // whose parent has no children array, adds nowhere.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const module = try node_commonjs.construct_module(
        rt,
        state,
        text(rt, "/app/helper.js"),
        parent,
    );
    try set_property(rt, module, "filename", text(rt, "/app/helper.js"));
    _ = try node_commonjs.call_collection(rt, state, "registry", "set", &.{ number(4), module });
    const cache = try fixture.value("cache");
    try node_commonjs.assign_key(rt, cache, text(rt, "/app/helper.js"), module);
    try node_commonjs.forget_module(rt, state, number(4), parent);
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.call_collection(rt, state, "registry", "get", &.{number(4)}),
    );
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.read_key(rt, cache, text(rt, "/app/helper.js")),
    );
    const children = try property(rt, parent, "children");
    try testing.expectEqual(@as(u64, 0), array_module.length_of(children));
    try node_commonjs.forget_module(rt, state, number(4), parent);
    try node_commonjs.forget_module(rt, state, number(99), undefined_value);

    const odd_parent = object.create_plain_object(rt);
    try set_property(rt, odd_parent, "children", text(rt, "not an array"));
    _ = try node_commonjs.call_collection(rt, state, "registry", "set", &.{ number(5), module });
    try node_commonjs.assign_key(rt, cache, text(rt, "/app/helper.js"), module);
    try node_commonjs.forget_module(rt, state, number(5), odd_parent);
    try testing.expectEqual(
        undefined_value,
        try node_commonjs.read_key(rt, cache, text(rt, "/app/helper.js")),
    );
}

test "index_of_request uses the table and falls back to run time" {
    //
    // A parent's require table answers the index when it can, a table answer of -2
    // and a parent with no table fall back to resolving at run time, and a table
    // answer of -1 stands.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    var program: Program(3) = .{
        .program = .{
            .module_count = 3,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/helper.js", &.{}, &.{}),
            module_info("node:path", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);

    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    try expect_number(
        try node_commonjs.index_of_request(rt, state, parent, text(rt, "./helper.js")),
        1,
    );
    try expect_number(
        try node_commonjs.index_of_request(rt, state, parent, text(rt, "path")),
        2,
    );
    const table = make_table(
        rt,
        try table_entries(rt, &.{ "./mapped.js", "./missing.js" }, &.{ 1, -1 }),
    );
    try node_commonjs.define_table(rt, state, parent, table);
    try expect_number(
        try node_commonjs.index_of_request(rt, state, parent, text(rt, "./mapped.js")),
        1,
    );
    try expect_number(
        try node_commonjs.index_of_request(rt, state, parent, text(rt, "./missing.js")),
        -1,
    );
    try expect_number(
        try node_commonjs.index_of_request(rt, state, parent, text(rt, "./helper.js")),
        1,
    );
    try expect_text_list(
        rt,
        try table_calls(rt, table),
        &.{ "./mapped.js", "./missing.js", "./helper.js" },
    );
}

test "resolve_at_run_time finds files the way require does" {
    //
    // A specifier the compiler could not see resolves to a built-in module by name, a
    // relative or absolute path with .js, .json and index files tried, and a bare
    // specifier in the parent's node_modules folders; a node: name with no built-in
    // module and a name no candidate matches give -1.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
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
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/helper.js", &.{}, &.{}),
            module_info("/app/data.json", &.{}, &.{}),
            module_info("/app/folder/index.js", &.{}, &.{}),
            module_info("/app/node_modules/pkg/index.json", &.{}, &.{}),
            module_info("/node_modules/top.js", &.{}, &.{}),
            module_info("node:path", &.{}, &.{}),
            module_info("/app/exact", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);
    const parent = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");

    const cases = [_]struct {
        request: []const u8,
        index: f64,
    }{
        .{
            .request = "path",
            .index = 6,
        },
        .{
            .request = "node:path",
            .index = 6,
        },
        .{
            .request = "node:nope",
            .index = -1,
        },
        .{
            .request = "./helper",
            .index = 1,
        },
        .{
            .request = "./helper.js",
            .index = 1,
        },
        .{
            .request = "./data",
            .index = 2,
        },
        .{
            .request = "./folder",
            .index = 3,
        },
        .{
            .request = "./exact",
            .index = 7,
        },
        .{
            .request = "../app/helper.js",
            .index = 1,
        },
        .{
            .request = "/app/helper.js",
            .index = 1,
        },
        .{
            .request = "pkg",
            .index = 4,
        },
        .{
            .request = "top",
            .index = 5,
        },
        .{
            .request = "./missing",
            .index = -1,
        },
        .{
            .request = "missing-package",
            .index = -1,
        },
        .{
            .request = ".",
            .index = -1,
        },
        .{
            .request = "..",
            .index = -1,
        },
    };
    for (cases) |case| {
        const index = try node_commonjs.resolve_at_run_time(
            rt,
            state,
            parent,
            text(rt, case.request),
        );
        try expect_number(index, case.index);
    }

    const bases = try node_commonjs.resolve_bases(rt, state, parent, text(rt, "./helper"), true);
    try expect_text_list(rt, bases, &.{"/app/helper"});
    const bare_bases = try node_commonjs.resolve_bases(rt, state, parent, text(rt, "pkg"), false);
    try expect_text_list(rt, bare_bases, &.{ "/app/node_modules/pkg", "/node_modules/pkg" });
    const join_folder = node_commonjs.make_join_folder(rt, state, text(rt, "pkg"));
    try expect_function(rt, join_folder, "", 1, false);
    try expect_text(
        rt,
        try call_value(rt, join_folder, undefined_value, &.{text(rt, "/app/node_modules")}),
        "/app/node_modules/pkg",
    );
    const candidates = try node_commonjs.candidate_files(rt, text(rt, "/app/helper"));
    try expect_text_list(
        rt,
        candidates,
        &.{
            "/app/helper", "/app/helper.js", "/app/helper.json",
            "/app/helper/index.js", "/app/helper/index.json",
        },
    );
    try expect_number(
        try node_commonjs.find_candidate_index(
            rt,
            node_commonjs.make_value_array(rt, &.{ text(rt, "/nope"), text(rt, "/app/helper") }),
        ),
        1,
    );
    try expect_number(
        try node_commonjs.find_candidate_index(
            rt,
            node_commonjs.make_value_array(rt, &.{text(rt, "/nope")}),
        ),
        -1,
    );
    const found = try node_commonjs.find_in_base(rt, text(rt, "/app/data"));
    try testing.expect(found != null);
    try expect_number(found.?, 2);
    const not_found = try node_commonjs.find_in_base(rt, text(rt, "/nope"));
    try testing.expectEqual(@as(?Value, null), not_found);

    const pathless = object.create_plain_object(rt);
    try set_property(rt, pathless, "path", null_value);
    try set_property(rt, pathless, "paths", null_value);
    try expect_number(
        try node_commonjs.resolve_at_run_time(rt, state, pathless, text(rt, "./missing-xyz")),
        -1,
    );
    try expect_number(
        try node_commonjs.resolve_at_run_time(rt, state, pathless, text(rt, "missing-xyz")),
        -1,
    );
}

test "for-of helpers step and close an iterator" {
    //
    // The for-of helpers step an array's iterator to its end, close it for a return
    // and close it on a throw keeping the thrown value.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const list = node_commonjs.make_value_array(rt, &.{ number(1), number(2) });
    var loop = try node_commonjs.for_of_start(rt, list);
    const first = try node_commonjs.for_of_next(rt, &loop);
    try testing.expect(first != null);
    try expect_number(first.?, 1);
    try node_commonjs.for_of_close(rt, &loop);
    var second_loop = try node_commonjs.for_of_start(rt, list);
    _ = try node_commonjs.for_of_next(rt, &second_loop);
    const second = try node_commonjs.for_of_next(rt, &second_loop);
    try testing.expect(second != null);
    try expect_number(second.?, 2);
    try testing.expectEqual(@as(?Value, null), try node_commonjs.for_of_next(rt, &second_loop));
    try node_commonjs.for_of_close(rt, &second_loop);
    var throw_loop = try node_commonjs.for_of_start(rt, list);
    const thrown = text(rt, "thrown value");
    _ = runtime_state.throw_value(rt, thrown) catch {};
    node_commonjs.for_of_close_on_throw(rt, &throw_loop);
    try testing.expectEqual(thrown, rt.pending_exception);
    rt.pending_exception = undefined_value;
    const not_iterable = outcome_of_for_of(
        rt,
        node_commonjs.for_of_start(rt, number(3)),
    );
    switch (not_iterable) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |value| {
            try expect_text(rt, try property(rt, value, "name"), "TypeError");
        },
    }
}

test "createRequire makes a require for a path or file URL" {
    //
    // createRequire takes an absolute path, a folder path ending in a slash, a file
    // URL string with escapes and a Windows file URL, and an object with an href,
    // and the require it makes resolves from that file, with the table the file
    // registered through registerRequires when it has one.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    var program: Program(4) = .{
        .program = .{
            .module_count = 4,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.mjs", &.{}, &.{}),
            module_info("/app/helper.js", &.{}, &.{}),
            module_info("node:path", &.{}, &.{}),
            module_info("/app/with space/main.mjs", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);
    const path_namespace = object.create_plain_object(rt);
    try set_property(rt, path_namespace, "default", fixture.path);
    mark_evaluated(rt, 2, path_namespace);
    const helper_factory = make_factory(rt, "exports", undefined_value, undefined_value);
    const helper_table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    try seed_factory(rt, state, 1, helper_table, helper_factory);

    const create_require = try fixture.value("createRequire");
    const require_function = try call_value(
        rt,
        create_require,
        undefined_value,
        &.{text(rt, "/app/main.mjs")},
    );
    try expect_function(rt, require_function, "require", 1, true);
    const helper = try call_value(
        rt,
        require_function,
        undefined_value,
        &.{text(rt, "./helper.js")},
    );
    try expect_number(try property(rt, helper, "answer"), 42);
    const resolve_function = try property(rt, require_function, "resolve");
    try expect_text(
        rt,
        try call_value(rt, resolve_function, undefined_value, &.{text(rt, "./helper.js")}),
        "/app/helper.js",
    );
    const paths_function = try property(rt, resolve_function, "paths");
    try expect_text_list(
        rt,
        try call_value(rt, paths_function, undefined_value, &.{text(rt, "pkg")}),
        &.{ "/app/node_modules", "/node_modules" },
    );
    try testing.expectEqual(undefined_value, try property(rt, require_function, "main"));
    try testing.expectEqual(
        try fixture.value("cache"),
        try property(rt, require_function, "cache"),
    );

    const folder_require = try node_commonjs.create_require(rt, state, text(rt, "/app/"));
    const folder_resolve = try property(rt, folder_require, "resolve");
    try expect_text(
        rt,
        try call_value(rt, folder_resolve, undefined_value, &.{text(rt, "./helper.js")}),
        "/app/helper.js",
    );
    const url_require = try node_commonjs.create_require(
        rt,
        state,
        text(rt, "file:///app/with%20space/main.mjs"),
    );
    const url_paths = try property(rt, try property(rt, url_require, "resolve"), "paths");
    try expect_text_list(
        rt,
        try call_value(rt, url_paths, undefined_value, &.{text(rt, "./helper.js")}),
        &.{"/app/with space"},
    );
    const windows_require = try node_commonjs.create_require(
        rt,
        state,
        text(rt, "file:///C:/app/main.mjs"),
    );
    const windows_paths = try property(rt, try property(rt, windows_require, "resolve"), "paths");
    try expect_text_list(
        rt,
        try call_value(rt, windows_paths, undefined_value, &.{text(rt, "./helper.js")}),
        &.{"C:/app"},
    );
    const href_object = object.create_plain_object(rt);
    try set_property(rt, href_object, "href", text(rt, "file:///app/main.mjs"));
    const href_require = try node_commonjs.create_require(rt, state, href_object);
    try testing.expect(object.is_callable(href_require));

    const meta = object.create_plain_object(rt);
    module_records.record_of(rt, 0).import_meta = meta;
    const registered_table = make_table(
        rt,
        try table_entries(rt, &.{"./mapped.js"}, &.{1}),
    );
    const register_requires = try fixture.value("registerRequires");
    const register_result = try call_value(
        rt,
        register_requires,
        undefined_value,
        &.{ meta, registered_table },
    );
    try testing.expectEqual(undefined_value, register_result);
    const tabled_require = try node_commonjs.create_require(rt, state, text(rt, "/app/main.mjs"));
    const mapped = try call_value(
        rt,
        tabled_require,
        undefined_value,
        &.{text(rt, "./mapped.js")},
    );
    try testing.expectEqual(helper, mapped);
    const direct_table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    try node_commonjs.register_requires(rt, state, meta, direct_table);
    const recorded = try node_commonjs.call_collection(
        rt,
        state,
        "esmTables",
        "get",
        &.{number(0)},
    );
    try testing.expectEqual(direct_table, recorded);
    const constructed = try function.construct(
        rt,
        create_require,
        &.{text(rt, "/app/main.mjs")},
        create_require,
    );
    try testing.expect(object.is_callable(constructed));
    const constructed_register = try function.construct(
        rt,
        register_requires,
        &.{ meta, direct_table },
        register_requires,
    );
    try testing.expect(value_module.is_object(constructed_register));
    try testing.expect(!object.is_callable(constructed_register));
}

test "createRequire rejects filenames that name no file" {
    //
    // A filename that is not a string or an object with a string href throws
    // ERR_INVALID_ARG_TYPE naming what was received, a relative path throws
    // ERR_INVALID_ARG_VALUE showing the filename as JSON, and a file URL with a bad
    // escape throws the URIError decodeURIComponent throws.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const create_require = try fixture.value("createRequire");

    const number_name = call_outcome(rt, create_require, undefined_value, &.{number(3)});
    try expect_error(
        rt,
        number_name,
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"filename\" argument must be a file URL object, file URL string, or " ++
            "absolute path string. Received type number (3)",
    );
    const href_number = object.create_plain_object(rt);
    try set_property(rt, href_number, "href", number(3));
    const bad_href = call_outcome(rt, create_require, undefined_value, &.{href_number});
    switch (bad_href) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_ARG_TYPE");
            try expect_text(
                rt,
                try property(rt, thrown, "message"),
                "The \"filename\" argument must be a file URL object, file URL string, or " ++
                    "absolute path string. Received an instance of Object",
            );
        },
    }
    const relative = call_outcome(
        rt,
        create_require,
        undefined_value,
        &.{text(rt, "relative/main.mjs")},
    );
    try expect_error(
        rt,
        relative,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'filename' must be a file URL object, file URL string, or " ++
            "absolute path string. Received \"relative/main.mjs\"",
    );
    const invalid_error = try node_commonjs.invalid_filename_error(rt, text(rt, "relative.js"));
    try expect_text(rt, try property(rt, invalid_error, "code"), "ERR_INVALID_ARG_VALUE");
    const bad_escape = call_outcome(
        rt,
        create_require,
        undefined_value,
        &.{text(rt, "file:///app/%E0%A4%A")},
    );
    switch (bad_escape) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "URIError");
        },
    }
    try testing.expect(try node_commonjs.is_windows_file_path(rt, text(rt, "/C:/app/main.mjs")));
    try testing.expect(!try node_commonjs.is_windows_file_path(rt, text(rt, "/app/main.mjs")));
    try testing.expect(!try node_commonjs.is_windows_file_path(rt, text(rt, "C:/app/main.mjs")));
}

test "native bridge helpers answer module indexes and paths" {
    //
    // The module index of an import.meta and of a path, the checked index and its
    // errors, the module path, evaluating a module that has run, is running, threw
    // or waits on a top-level await, the require facade and the current directory
    // match the native functions the JavaScript module called.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    try expect_number(node_commonjs.module_index_of_meta(rt, object.create_plain_object(rt)), -1);
    try expect_number(try node_commonjs.module_index_of_path(rt, text(rt, "/app/main.js")), -1);
    try testing.expectEqual(@as(u64, 0), node_commonjs.module_count(rt));

    const esm_exports = [_]ExportInfo{export_record("default", 0)};
    var program: Program(4) = .{
        .program = .{
            .module_count = 4,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/esm.mjs", &esm_exports, &.{}),
            module_info("/app/failed.mjs", &.{}, &.{}),
            module_info("/app/async.mjs", &.{}, &.{}),
        },
    };
    const esm_default = object.create_plain_object(rt);
    var globals = [_]u64{esm_default};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);
    try testing.expectEqual(@as(u64, 4), node_commonjs.module_count(rt));
    const meta = object.create_plain_object(rt);
    module_records.record_of(rt, 1).import_meta = meta;
    try expect_number(node_commonjs.module_index_of_meta(rt, meta), 1);
    try expect_number(
        node_commonjs.module_index_of_meta(rt, object.create_plain_object(rt)),
        -1,
    );
    try expect_number(try node_commonjs.module_index_of_path(rt, text(rt, "/app/esm.mjs")), 1);
    try expect_number(try node_commonjs.module_index_of_path(rt, text(rt, "/app/nope.js")), -1);
    try expect_number(try node_commonjs.module_index_of_path(rt, number(1)), -1);
    try testing.expectEqual(@as(u64, 2), try node_commonjs.checked_module_index(rt, number(2)));
    const not_number = test_runtime.outcome_of(
        rt,
        node_commonjs.checked_module_index(rt, text(rt, "1")),
    );
    try expect_error(rt, not_number, "TypeError", null, "The module index must be a number");
    for ([_]f64{ -1, 4, 1.5 }) |bad_index| {
        const outcome = test_runtime.outcome_of(
            rt,
            node_commonjs.checked_module_index(rt, number(bad_index)),
        );
        try expect_error(rt, outcome, "TypeError", null, "The module index is out of range");
    }
    try expect_text(rt, try node_commonjs.module_path_value(rt, number(1)), "/app/esm.mjs");

    const namespace = object.create_plain_object(rt);
    try set_property(rt, namespace, "default", esm_default);
    mark_evaluated(rt, 1, namespace);
    try testing.expectEqual(namespace, try node_commonjs.evaluate_module_value(rt, number(1)));
    const facade = try node_commonjs.require_facade_value(rt, number(1));
    try testing.expectEqual(value_module.true_value, try property(rt, facade, "__esModule"));
    try testing.expectEqual(esm_default, try property(rt, facade, "default"));

    const evaluating_namespace = object.create_plain_object(rt);
    const evaluating_record = module_records.record_of(rt, 0);
    evaluating_record.status = .evaluating;
    evaluating_record.namespace = evaluating_namespace;
    try testing.expectEqual(
        evaluating_namespace,
        try node_commonjs.evaluate_module_value(rt, number(0)),
    );

    const failure = try node_commonjs.make_global_error(rt, "Error", text(rt, "module failed"));
    const failed_record = module_records.record_of(rt, 2);
    failed_record.status = .evaluated;
    failed_record.cycle_root = 2;
    failed_record.evaluation_error = failure;
    const rejected = promise.create_intrinsic_promise(rt);
    promise.reject_promise(rt, rejected, failure);
    failed_record.top_level_promise = rejected;
    const failed = test_runtime.outcome_of(rt, node_commonjs.evaluate_module_value(rt, number(2)));
    switch (failed) {
        .value => {
            return error.TestExpectedThrow;
        },
        .thrown => |thrown| {
            try testing.expectEqual(failure, thrown);
        },
    }

    const async_record = module_records.record_of(rt, 3);
    async_record.status = .evaluating_async;
    async_record.cycle_root = 3;
    async_record.top_level_promise = promise.create_intrinsic_promise(rt);
    const async_outcome = test_runtime.outcome_of(
        rt,
        node_commonjs.evaluate_module_value(rt, number(3)),
    );
    try expect_error(
        rt,
        async_outcome,
        "Error",
        null,
        "require() cannot be used on an ESM graph with top-level await. Use import() " ++
            "instead. To see where the top-level await comes from, use " ++
            "--experimental-print-required-tla.",
    );

    const directory = try node_commonjs.cwd_value(rt);
    try testing.expect(value_module.is_string(directory));
    try testing.expect(string.length_of(directory) > 0);
    const directory_bytes = try bytes_of(rt, directory);
    defer testing.allocator.free(directory_bytes);
    //
    // The directory is absolute: a leading slash, or a drive letter and a colon on Windows.
    //
    const is_drive = directory_bytes.len > 2 and std.ascii.isAlphabetic(directory_bytes[0]) and
        directory_bytes[1] == ':';
    try testing.expect(directory_bytes[0] == '/' or is_drive);
}

test "require reads the module require method at call time" {
    //
    // A require function calls the module's require property as it stands when it is
    // called, so replacing Module.prototype.require changes what require does, and
    // the held object keeps the loader state and module for resolve and paths.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const module = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const held = node_commonjs.make_require_held(rt, state, module);
    try testing.expectEqual(state, try node_commonjs.loader_state_of_held(rt, held));
    try testing.expectEqual(module, try node_commonjs.require_module_of_held(rt, held));
    const require_function = try node_commonjs.make_require_function(rt, state, module);
    const replacement = make_recorder(rt, "require", 1, text(rt, "replaced answer"));
    try set_property(rt, module, "require", replacement);
    try expect_text(
        rt,
        try call_value(rt, require_function, undefined_value, &.{text(rt, "./anything.js")}),
        "replaced answer",
    );
    const calls = try recorder_calls(rt, replacement);
    try testing.expectEqual(@as(u64, 1), array_module.length_of(calls));
    const entry = array_module.dense_elements_of(calls)[0];
    try testing.expectEqual(module, try property(rt, entry, "this"));
    const arguments = try property(rt, entry, "arguments");
    try expect_text(rt, array_module.dense_elements_of(arguments)[0], "./anything.js");
    const constructed = try function.construct(
        rt,
        require_function,
        &.{text(rt, "./anything.js")},
        require_function,
    );
    try testing.expect(value_module.is_object(constructed));
    try testing.expect(constructed != text(rt, "replaced answer"));
}

test "main module factory sees require.main and the cache" {
    //
    // The entry module's factory finds require.main is its own module and the cache
    // holds it under its filename while it runs, and require_from_inner gives the
    // namespace of an evaluated module and the exports of a factory it runs again.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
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
            module_info("/app/main.js", &.{}, &.{}),
            module_info("/app/esm.mjs", &.{}, &.{}),
        },
    };
    var globals = [_]u64{};
    install_program(rt, &program.program, &globals);
    defer module_records.deinit_module_records(rt);
    const meta = object.create_plain_object(rt);
    module_records.record_of(rt, 0).import_meta = meta;
    const table = make_table(rt, try table_entries(rt, &.{}, &.{}));
    const factory = make_factory(rt, "main", undefined_value, undefined_value);
    const module = try node_commonjs.loader(rt, state, meta, table, factory);
    const exports = try property(rt, module, "exports");
    try testing.expectEqual(value_module.true_value, try property(rt, exports, "isMain"));
    try testing.expectEqual(value_module.true_value, try property(rt, exports, "cached"));

    const namespace = object.create_plain_object(rt);
    mark_evaluated(rt, 1, namespace);
    const outcome = try node_commonjs.require_from_inner(rt, state, number(1));
    try testing.expect(!outcome.from_factory);
    try testing.expectEqual(namespace, outcome.namespace);
    const registry = try fixture.value("registry");
    _ = try node_commonjs.call_method(rt, registry, "delete", &.{number(0)});
    const factory_outcome = try node_commonjs.require_from_inner(rt, state, number(0));
    try testing.expect(factory_outcome.from_factory);
    try testing.expectEqual(
        value_module.true_value,
        try property(rt, factory_outcome.factory_exports, "isMain"),
    );
}

test "replacing Module properties and globals does not move the loader" {
    //
    // Replacing Module._cache or Module.builtinModules leaves the loader's own cache
    // and list in place for require.cache and isBuiltin, and the globals the loader
    // reads, such as Error and Map, are read when it uses them.
    //
    var fixture: Fixture = undefined;
    try fixture.init("/");
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = fixture.state;
    const constructor = try fixture.value("Module");
    const cache = try fixture.value("cache");
    const builtin_modules = try fixture.value("builtinModules");
    try set_property(rt, constructor, "_cache", object.create_plain_object(rt));
    try set_property(rt, constructor, "builtinModules", node_shared.make_array(rt));
    const module = try make_module(rt, state, "/app/main.js", "/app/main.js", "/app");
    const require_function = try node_commonjs.make_require_function(rt, state, module);
    try testing.expectEqual(cache, try property(rt, require_function, "cache"));
    try testing.expectEqual(
        value_module.true_value,
        try node_commonjs.is_builtin_value(rt, state, text(rt, "path")),
    );
    try testing.expect(object.is_array(builtin_modules));

    const global = runtime_state.intrinsic(rt, .global_object);
    const original_error = try property(rt, global, "Error");
    const error_result = object.create_plain_object(rt);
    const fake_error = make_recorder(rt, "Error", 1, error_result);
    try set_property(rt, global, "Error", fake_error);
    const made_error = try node_commonjs.make_coded_error(
        rt,
        "Error",
        text(rt, "replaced"),
        "ERR_REPLACED",
    );
    try set_property(rt, global, "Error", original_error);
    try testing.expectEqual(error_result, made_error);
    try expect_text(rt, try property(rt, made_error, "code"), "ERR_REPLACED");

    const original_map = try property(rt, global, "Map");
    const map_result = object.create_plain_object(rt);
    const fake_map = make_recorder(rt, "Map", 0, map_result);
    try set_property(rt, global, "Map", fake_map);
    const made_map = try node_commonjs.make_map(rt);
    try set_property(rt, global, "Map", original_map);
    try testing.expectEqual(map_result, made_map);
}

//
// Builds the LoweredModule of a native built-in Node.js module from its description in
// node-modules.zig, so the linker links it like a module lowered from JavaScript source. The
// module has one program cell per export and one for its namespace object. Its instantiate
// function sets each export cell to EMPTY and fills the namespace cell, as a lowered module's
// does, and its body function calls jsn_native_module_evaluate in the runtime, which fills the
// export cells with values its Zig implementation makes. Its dependencies are static requests,
// so the runtime evaluates them before the body, and the module linker resolves imports of the
// module against its export cells, which keeps module identity, require and dynamic import
// working as they do for a JavaScript module. docs/node-modules.md explains the mechanism.
//

const std = @import("std");
const ir = @import("ir.zig");
const lower_builder = @import("lower-builder.zig");
const lower_module = @import("lower-module.zig");
const node_modules = @import("node-modules.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const LoweredModule = lower_module.LoweredModule;
const NativeModule = node_modules.NativeModule;
const values = ir.values;

//
// The module-local global id of a native module's namespace cell. The export cells follow it,
// one per name in NativeModule.exports, in order.
//
pub const namespace_global: ir.GlobalId = 0;

//
// The data id of the blob that holds a native module's own index, which the linker patches and
// both of its functions read.
//
const module_index_data: ir.DataId = 0;

//
// The data id of the instantiate function's FunctionInfo blob.
//
const instantiate_info_data: ir.DataId = 1;

//
// The data id of the body function's FunctionInfo blob.
//
const body_info_data: ir.DataId = 2;

//
// The FunctionKind numbers of runtime-abi.md for the two functions a native module has: a
// normal function for instantiate, a module body for the body.
//
const function_kind_normal: u32 = 0;
const function_kind_module_body: u32 = 15;

//
// The FunctionInfo flag bit of a strict function, which both functions of a native module are,
// as every module function is.
//
const function_flag_strict: u32 = 1;

//
// The byte offsets in a FunctionInfo record, as runtime-abi.md gives them.
//
const function_info_offsets = struct {
    pub const code_address: u32 = 0;
    pub const kind: u32 = 8;
    pub const flags: u32 = 12;
    pub const module_index: u32 = 24;
    pub const name: u32 = 48;
};

//
// Builds the lowered module of the native built-in module `native` into `lowered`, which the
// caller frees with lower_module.free_lowered_module. The export names and dependency
// specifiers are copied, so `native` may be a constant of the module table.
//
pub fn lower_native_module(
    gpa: Allocator,
    native: NativeModule,
    lowered: *LoweredModule,
) Allocator.Error!void {
    assert(native.exports.len <= std.math.maxInt(u32) - 1);
    assert(native.dependencies.len <= std.math.maxInt(u32));
    assert(native.global_modules & ~node_modules.all_global_modules == 0);

    lowered.* = .{
        .functions = &.{},
        .data_blobs = &.{},
        .global_count = @intCast(native.exports.len + 1),
        .import_bindings = &.{},
        .data_patches = &.{},
        .instantiate_info = instantiate_info_data,
        .body_info = body_info_data,
        .has_top_level_await = false,
        .namespace_global = namespace_global,
        .requested_modules = &.{},
        .local_exports = &.{},
        .indirect_exports = &.{},
        .star_exports = &.{},
        .global_modules = native.global_modules,
    };
    errdefer lower_module.free_lowered_module(gpa, lowered);

    lowered.data_blobs = try build_data_blobs(gpa);
    lowered.data_patches = try build_data_patches(gpa);
    lowered.requested_modules = try build_requests(gpa, native.dependencies);
    lowered.local_exports = try build_exports(gpa, native.exports);
    lowered.functions = try build_functions(gpa, native.exports.len, native.entry);
    assert(lowered.functions.len == 2);
    assert(lowered.data_blobs.len == 3);
}

//
// Builds the lowered module that gives the exports of the module at `path`, its default export and
// every other name, and has no code of its own, into `lowered`, which the caller frees with
// lower_module.free_lowered_module. It is what node gives a CommonJS module for each query and
// fragment, and a TypeScript one for each `type` import attribute, that it is imported with: a
// namespace of its own around the one module.exports.
//
pub fn lower_alias_module(gpa: Allocator, path: []const u8, lowered: *LoweredModule) Allocator.Error!void {
    try lower_native_module(gpa, .{
        .exports = &.{},
        .dependencies = &.{path},
        .entry = "",
    }, lowered);
    errdefer lower_module.free_lowered_module(gpa, lowered);
    lowered.star_exports = try gpa.dupe(lower_module.StarExport, &.{.{
        .request = 0,
        .location = .{ .line = 1, .column = 1 },
    }});
    const export_name = try gpa.dupe(u8, "default");
    errdefer gpa.free(export_name);
    const import_name = try gpa.dupe(u8, "default");
    errdefer gpa.free(import_name);
    lowered.indirect_exports = try gpa.dupe(lower_module.IndirectExport, &.{.{
        .export_name = export_name,
        .request = 0,
        .import_name = import_name,
        .location = .{ .line = 1, .column = 1 },
    }});
}

//
// Returns the three data blobs of a native module: the module index word the linker patches,
// and the FunctionInfo records of its instantiate and body functions. The caller owns them and
// frees them with free_lowered_module.
//
pub fn build_data_blobs(gpa: Allocator) Allocator.Error![]ir.DataBlob {
    const blobs = try gpa.alloc(ir.DataBlob, 3);
    var made: usize = 0;
    errdefer {
        for (blobs[0..made]) |blob| {
            gpa.free(blob.bytes);
            gpa.free(blob.function_references);
        }
        gpa.free(blobs);
    }

    const index_bytes = try gpa.alloc(u8, 8);
    @memset(index_bytes, 0);
    blobs[module_index_data] = .{
        .id = module_index_data,
        .bytes = index_bytes,
        .alignment = 8,
        .function_references = &.{},
        .data_references = &.{},
    };
    made = 1;
    blobs[instantiate_info_data] =
        try build_function_info(gpa, instantiate_info_data, 0, function_kind_normal);
    made = 2;
    blobs[body_info_data] =
        try build_function_info(gpa, body_info_data, 1, function_kind_module_body);
    made = 3;
    assert(blobs[0].bytes.len == 8);
    return blobs;
}

//
// Returns the FunctionInfo blob of function `function_id`, of kind `kind`, with no name and a
// length of 0, as the instantiate and body functions of a lowered module have. The caller owns
// the blob's bytes and references.
//
pub fn build_function_info(
    gpa: Allocator,
    data: ir.DataId,
    function_id: ir.FunctionId,
    kind: u32,
) Allocator.Error!ir.DataBlob {
    assert(kind == function_kind_normal or kind == function_kind_module_body);

    const bytes = try gpa.alloc(u8, function_info_offsets.name);
    errdefer gpa.free(bytes);
    @memset(bytes, 0);
    const offsets = function_info_offsets;
    std.mem.writeInt(u32, bytes[offsets.kind..][0..4], kind, .little);
    std.mem.writeInt(u32, bytes[offsets.flags..][0..4], function_flag_strict, .little);
    const references = try gpa.alloc(ir.FunctionReference, 1);
    references[0] = .{
        .offset = offsets.code_address,
        .function = function_id,
    };
    assert(bytes.len == 48);
    return .{
        .id = data,
        .bytes = bytes,
        .alignment = 8,
        .function_references = references,
        .data_references = &.{},
    };
}

//
// Returns the data patches of a native module: the linker writes the module's own index into
// the index blob and into each FunctionInfo record. The caller owns the result.
//
pub fn build_data_patches(gpa: Allocator) Allocator.Error![]lower_module.DataPatch {
    const patches = try gpa.alloc(lower_module.DataPatch, 3);
    patches[0] = .{
        .data = module_index_data,
        .offset = 0,
        .module = .own,
    };
    patches[1] = .{
        .data = instantiate_info_data,
        .offset = function_info_offsets.module_index,
        .module = .own,
    };
    patches[2] = .{
        .data = body_info_data,
        .offset = function_info_offsets.module_index,
        .module = .own,
    };
    assert(patches.len == 3);
    return patches;
}

//
// Returns a static module request for each specifier in `dependencies`, in order, so the
// runtime evaluates each dependency before the native module's body. The caller owns the
// requests and their specifiers.
//
pub fn build_requests(
    gpa: Allocator,
    dependencies: []const []const u8,
) Allocator.Error![]lower_module.ModuleRequest {
    const requests = try gpa.alloc(lower_module.ModuleRequest, dependencies.len);
    var made: usize = 0;
    errdefer {
        for (requests[0..made]) |request| {
            gpa.free(request.specifier);
        }
        gpa.free(requests);
    }
    for (dependencies, 0..) |specifier, index| {
        assert(specifier.len > 0);
        requests[index] = .{
            .specifier = try gpa.dupe(u8, specifier),
            .location = .{ .line = 1, .column = 1 },
            .is_static = true,
        };
        made = index + 1;
    }
    assert(made == dependencies.len);
    return requests;
}

//
// Returns a local export for each name in `exports`, in order, bound to the cell after the
// namespace cell at the name's position. The caller owns the exports and their names.
//
pub fn build_exports(
    gpa: Allocator,
    exports: []const []const u8,
) Allocator.Error![]lower_module.LocalExport {
    const made_exports = try gpa.alloc(lower_module.LocalExport, exports.len);
    var made: usize = 0;
    errdefer {
        for (made_exports[0..made]) |entry| {
            gpa.free(entry.export_name);
        }
        gpa.free(made_exports);
    }
    for (exports, 0..) |name, index| {
        assert(name.len > 0);
        made_exports[index] = .{
            .export_name = try gpa.dupe(u8, name),
            .global = @intCast(index + 1),
            .location = .{ .line = 1, .column = 1 },
        };
        made = index + 1;
    }
    assert(made == exports.len);
    return made_exports;
}

//
// Returns the instantiate and body functions of a native module with `export_count` exports.
// The caller owns them and frees them with free_lowered_module.
//
pub fn build_functions(
    gpa: Allocator,
    export_count: usize,
    entry: []const u8,
) Allocator.Error![]lower_module.LoweredFunction {
    const functions = try gpa.alloc(lower_module.LoweredFunction, 2);
    var made: usize = 0;
    errdefer {
        for (functions[0..made]) |*lowered| {
            gpa.free(lowered.function.instructions);
            gpa.free(lowered.argument_slots);
        }
        gpa.free(functions);
    }
    functions[0] = try build_instantiate_function(gpa, export_count);
    made = 1;
    functions[1] = try build_body_function(gpa, entry);
    made = 2;
    assert(functions[0].function.id == 0);
    assert(functions[1].function.id == 1);
    return functions;
}

//
// Returns the instantiate function of a native module with `export_count` exports: EMPTY in
// each export cell, so a read before the body runs throws as a read of an uninitialized binding
// does, then the module's namespace object in the namespace cell, then undefined. The caller
// owns the result.
//
pub fn build_instantiate_function(
    gpa: Allocator,
    export_count: usize,
) Allocator.Error!lower_module.LoweredFunction {
    var builder: lower_builder.FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &builder);

    const throw_label = lower_builder.new_label(&builder);
    const empty = lower_builder.allocate_slot(&builder);
    try lower_builder.emit_constant(gpa, &builder, empty, values.empty_value);
    const address = lower_builder.allocate_slot(&builder);
    var index: usize = 0;
    while (index < export_count) : (index += 1) {
        try emit_store_global(gpa, &builder, address, @intCast(index + 1), empty);
    }
    const module_index = lower_builder.allocate_slot(&builder);
    try emit_load_module_index(gpa, &builder, module_index);
    const namespace = lower_builder.allocate_slot(&builder);
    try lower_builder.emit_call(
        gpa,
        &builder,
        namespace,
        "jsn_module_namespace",
        &.{module_index},
        throw_label,
    );
    try emit_store_global(gpa, &builder, address, namespace_global, namespace);
    const result = lower_builder.allocate_slot(&builder);
    try lower_builder.emit_constant(gpa, &builder, result, values.undefined_value);
    try lower_builder.emit_return(gpa, &builder, result);
    try emit_throw_exit(gpa, &builder, throw_label);
    const lowered = try lower_builder.finish_builder(gpa, &builder, 0);
    is_built = true;
    assert(lowered.function.id == 0);
    return lowered;
}

//
// Returns the body function of a native module: it calls `entry`, the module's runtime function
// (NativeModule.entry), with the module's index, which fills the export cells in the runtime, and
// returns undefined. With an empty `entry` it calls nothing. The caller owns the result.
//
pub fn build_body_function(gpa: Allocator, entry: []const u8) Allocator.Error!lower_module.LoweredFunction {
    var builder: lower_builder.FunctionBuilder = undefined;
    lower_builder.init_builder(&builder);
    var is_built = false;
    errdefer if (!is_built) lower_builder.deinit_builder(gpa, &builder);

    const throw_label = lower_builder.new_label(&builder);
    const result = lower_builder.allocate_slot(&builder);
    if (entry.len == 0) {
        try lower_builder.emit_constant(gpa, &builder, result, values.undefined_value);
    } else {
        const module_index = lower_builder.allocate_slot(&builder);
        try emit_load_module_index(gpa, &builder, module_index);
        try lower_builder.emit_call(
            gpa,
            &builder,
            result,
            entry,
            &.{module_index},
            throw_label,
        );
    }
    try lower_builder.emit_return(gpa, &builder, result);
    try emit_throw_exit(gpa, &builder, throw_label);
    const lowered = try lower_builder.finish_builder(gpa, &builder, 1);
    is_built = true;
    assert(lowered.function.id == 1);
    return lowered;
}

//
// Appends code that loads the module's own index, from the blob the linker patches, into
// `destination`.
//
pub fn emit_load_module_index(
    gpa: Allocator,
    builder: *lower_builder.FunctionBuilder,
    destination: ir.Slot,
) Allocator.Error!void {
    assert(destination < builder.slot_count);
    try lower_builder.emit(gpa, builder, .{
        .load_data_address = .{
            .destination = destination,
            .data = module_index_data,
        },
    });
    try lower_builder.emit_load_field(gpa, builder, destination, destination, 0);
}

//
// Appends code that stores `source` in the program cell `global`, using `address` for the
// cell's address.
//
pub fn emit_store_global(
    gpa: Allocator,
    builder: *lower_builder.FunctionBuilder,
    address: ir.Slot,
    global: ir.GlobalId,
    source: ir.Slot,
) Allocator.Error!void {
    assert(address < builder.slot_count);
    assert(source < builder.slot_count);
    try lower_builder.emit(gpa, builder, .{
        .load_global_address = .{
            .destination = address,
            .global = global,
        },
    });
    try lower_builder.emit_store_field(gpa, builder, address, 0, source);
}

//
// Appends the exception exit of a native module function at `throw_label`: it returns the
// exception value, as the exit lowering adds to every function does.
//
pub fn emit_throw_exit(
    gpa: Allocator,
    builder: *lower_builder.FunctionBuilder,
    throw_label: ir.Label,
) Allocator.Error!void {
    assert(throw_label < builder.label_count);
    try lower_builder.place_label(gpa, builder, throw_label);
    const exception = lower_builder.allocate_slot(builder);
    try lower_builder.emit_constant(gpa, builder, exception, values.exception_value);
    try lower_builder.emit_return(gpa, builder, exception);
}

test {
    _ = @import("native-module.test.zig");
}

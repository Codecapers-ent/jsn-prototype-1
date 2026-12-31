//
// Reads the ProgramInfo record the linker writes and passes to jsn_runtime_start: the program's
// writable global cells, the relocations to slide, and one ModuleInfo per module with its
// functions, path, requested modules, environment cell and exports. Every address in these
// records is a link-time address; apply_relocations adds the load slide to each before anything
// else reads them.
//

const std = @import("std");
const function_info = @import("function-info.zig");

const assert = std.debug.assert;
const FunctionInfo = function_info.FunctionInfo;

//
// The fixed part of the record. module_count ModuleInfo records follow it.
//
pub const ProgramInfo = extern struct {
    //
    // How many modules the program has.
    //
    module_count: u64,

    //
    // The address of the program's 8-byte global cells, zero at start and GC roots.
    //
    globals_address: u64,

    //
    // How many global cells there are.
    //
    globals_count: u64,

    //
    // The link-time address of the relocation table: link-time addresses of 8-byte slots,
    // anywhere in the executable, that hold link-time addresses.
    //
    relocations_address: u64,

    //
    // How many relocations the table has.
    //
    relocation_count: u64,

    //
    // The address the linker placed the runtime image at; the slide is the actual image base
    // minus this.
    //
    linked_image_base: u64,

    //
    // The offset from this record of the table of functions that call sites read, or 0 when the
    // program cannot read call sites (docs/call-sites.md). Each 24-byte entry holds the offset
    // of a function's code from this record, its code size and frame size as u32s, then the
    // offset of its FunctionInfo record from this record, in the order of the code.
    //
    call_site_functions_offset: u64 = 0,

    //
    // How many entries the table of functions has.
    //
    call_site_function_count: u64 = 0,

    //
    // The offset from this record of the table of call positions: each 16-byte entry holds the
    // offset from this record of the code a source position marks, then its line and column as
    // u32s, in the order of the code.
    //
    call_site_positions_offset: u64 = 0,

    //
    // How many entries the table of call positions has.
    //
    call_site_position_count: u64 = 0,
};

//
// The ModuleInfo flag bit of a module with top-level await, whose body is an async module body.
//
pub const module_flag_async: u64 = 1 << 0;

//
// The ModuleInfo flag bit of a module that defines globals, such as EventTarget, which the
// runtime evaluates before the entry module.
//
pub const module_flag_globals: u64 = 1 << 1;

//
// The ModuleInfo flag bit of a module that could not be loaded because a file it imports
// statically, or the module itself, does not exist or cannot be read: an `import()` of it rejects
// with a TypeError of its failure message.
//
pub const module_flag_failed_resolution: u64 = 1 << 2;

//
// The ModuleInfo flag bit of a module that could not be loaded because it, or a module it imports
// statically, breaks the grammar: an `import()` of it rejects with a SyntaxError.
//
pub const module_flag_failed_syntax: u64 = 1 << 3;

//
// The ModuleInfo flag bit of a module that loaded but could not be linked, because a name it or a
// module it imports statically imports or re-exports does not resolve: an `import()` of it
// rejects with a SyntaxError.
//
pub const module_flag_failed_link: u64 = 1 << 4;

//
// The ModuleInfo flag bit of a module compiled from a CommonJS file, which node runs with its
// CommonJS loader rather than its ES module loader.
//
pub const module_flag_commonjs: u64 = 1 << 5;

//
// The ModuleInfo flag bit of a module that could not be loaded because it, or a module it imports
// statically, imports a module with import attributes node refuses: an `import()` of it rejects
// with node's error for them. Its failure message holds the path of the module they name and the
// attributes, as failed_attributes_of reads them.
//
pub const module_flag_failed_attributes: u64 = 1 << 6;

//
// The ModuleInfo flag bit of a module with conditions: static imports whose attributes node
// refuses unless its loader has a job for the module they name. The failure message then starts
// with the conditions' length, a little-endian u32, and the conditions, as conditions_of reads
// them.
//
pub const module_flag_conditions: u64 = 1 << 7;

//
// The ModuleInfo flag bit of a module that failed for the syntax error of a module it imports, not
// for one of its own.
//
pub const module_flag_failed_import: u64 = 1 << 8;

//
// The flag bits of a module that cannot run. Such a module has no code: its instantiate_info and
// body_info are zero, it exports nothing, and its failure message says why. The modules it requests
// are those node's loader has loaded by the time the module fails.
//
pub const module_flags_failed: u64 = module_flags_failed_load | module_flag_failed_link;

//
// The flag bits of a module that could not be loaded, so node's loader keeps no job for it.
//
pub const module_flags_failed_load: u64 = module_flag_failed_resolution |
    module_flag_failed_syntax | module_flag_failed_attributes;

//
// One module of the program, in load order, the entry module first.
//
pub const ModuleInfo = extern struct {
    //
    // The FunctionInfo of the function that creates the module's environment, stores its pointer
    // in the environment cell, initializes hoisted function declarations and sets lexical
    // bindings to empty.
    //
    instantiate_info: u64,

    //
    // The FunctionInfo of the module's body.
    //
    body_info: u64,

    //
    // The module_flag bits.
    //
    flags: u64,

    //
    // The address of the module's path, WTF-8 bytes, for import.meta.url and error messages.
    //
    path_address: u64,

    //
    // The byte length of the path.
    //
    path_length: u64,

    //
    // The address of the u64 indexes of the modules it imports statically, in source order.
    //
    requested_modules_address: u64,

    //
    // How many modules it imports statically.
    //
    requested_module_count: u64,

    //
    // The address of the global cell its instantiate function stores the module environment
    // pointer in, so exports and namespaces can read its bindings.
    //
    environment_cell_address: u64,

    //
    // The address of its ExportInfo records, one per exported name.
    //
    exports_address: u64,

    //
    // How many names it exports.
    //
    export_count: u64,

    //
    // For a module that cannot run, the address of the message of the error an `import()` of it
    // rejects with, WTF-8 bytes: the compile error after the path, line and column it is at.
    // Zero for any other module.
    //
    failure_message_address: u64 = 0,

    //
    // The byte length of the failure message.
    //
    failure_message_length: u64 = 0,

    //
    // The address of what tells this module from the others of the same file, WTF-8 bytes. node has a
    // module for each URL, and for each `type` import attribute a TypeScript file is imported with,
    // so the program holds a module for each: the query and fragment of its URL, then, for a module
    // with a type, a zero byte, which no URL holds, and the type. Zero for the module with neither.
    //
    instance_address: u64 = 0,

    //
    // The byte length of that text.
    //
    instance_length: u64 = 0,
};

//
// The ExportInfo kind of a name bound to a module environment slot.
//
pub const export_kind_binding: u64 = 0;

//
// The ExportInfo kind of a name bound to another module's namespace object (`export * as ns`).
//
pub const export_kind_namespace: u64 = 1;

//
// The ExportInfo kind of a name bound to a program global cell: `slot` is the cell's index.
//
pub const export_kind_global: u64 = 2;

//
// One exported name, resolved by the linker through re-exports and `export *` to the binding
// that holds its value.
//
pub const ExportInfo = extern struct {
    //
    // The address of the exported name's WTF-8 bytes.
    //
    name_address: u64,

    //
    // The byte length of the name.
    //
    name_length: u64,

    //
    // export_kind_binding or export_kind_namespace.
    //
    kind: u64,

    //
    // The module whose environment holds the binding, or whose namespace the name is.
    //
    module_index: u64,

    //
    // The binding's slot in that module's environment.
    //
    slot: u64,
};

comptime {
    assert(@sizeOf(ProgramInfo) == 10 * 8);
    assert(@sizeOf(ModuleInfo) == 14 * 8);
    assert(@sizeOf(ExportInfo) == 5 * 8);
}

//
// Adds the slide between the actual image base and the linked one to every relocated slot, so
// the image's and the program's absolute addresses point where they were loaded. The slide is 0
// on Linux and Windows, where executables load at their linked base.
//
pub fn apply_relocations(program: *const ProgramInfo, image_base: u64) void {
    const slide = image_base -% program.linked_image_base;
    if (slide == 0) {
        return;
    }
    assert(program.relocations_address != 0);
    const table: [*]const u64 = @ptrFromInt(program.relocations_address +% slide);
    for (table[0..program.relocation_count]) |link_address| {
        const slot: *u64 = @ptrFromInt(link_address +% slide);
        slot.* +%= slide;
    }
}

//
// Returns the ModuleInfo records that follow the program record.
//
pub fn modules_of(program: *const ProgramInfo) []const ModuleInfo {
    const first: [*]const ModuleInfo = @ptrCast(@as([*]const ProgramInfo, @ptrCast(program)) + 1);
    assert(program.module_count > 0);
    return first[0..program.module_count];
}

//
// Returns the program's global cells.
//
pub fn globals_of(program: *const ProgramInfo) []u64 {
    if (program.globals_count == 0) {
        return &.{};
    }
    const cells: [*]u64 = @ptrFromInt(program.globals_address);
    return cells[0..program.globals_count];
}

//
// Returns a module's path bytes.
//
pub fn path_of(module: *const ModuleInfo) []const u8 {
    if (module.path_length == 0) {
        return "";
    }
    const bytes: [*]const u8 = @ptrFromInt(module.path_address);
    return bytes[0..module.path_length];
}

//
// Returns the indexes of the modules a module imports statically.
//
pub fn requested_modules_of(module: *const ModuleInfo) []const u64 {
    if (module.requested_module_count == 0) {
        return &.{};
    }
    const indexes: [*]const u64 = @ptrFromInt(module.requested_modules_address);
    return indexes[0..module.requested_module_count];
}

//
// Returns the message of the error an `import()` of a module that cannot run rejects with, or an
// empty slice for any other module.
//
pub fn failure_message_of(module: *const ModuleInfo) []const u8 {
    const text = __failure_text_of(module);
    if (module.flags & module_flag_conditions == 0) {
        return text;
    }
    return text[4 + std.mem.readInt(u32, text[0..4], .little) ..];
}

//
// Returns the conditions of a module's static imports, none for a module without
// module_flag_conditions.
//
pub fn conditions_of(module: *const ModuleInfo) LoadConditions {
    if (module.flags & module_flag_conditions == 0) {
        return .{ .rest = "" };
    }
    const text = __failure_text_of(module);
    return .{ .rest = text[4..][0..std.mem.readInt(u32, text[0..4], .little)] };
}

//
// Reads a module's conditions, in the order of its requests.
//
pub const LoadConditions = struct {
    //
    // The bytes not read yet.
    //
    rest: []const u8,

    //
    // One condition: node refuses the import that is the module's request `position`, or comes
    // before that request where a module that cannot run lists what loaded before it failed, unless
    // it has a job for `module`, an index in the program, or 0xFFFFFFFF for a module the program
    // does not hold. `message` is what FailedAttributes reads.
    //
    pub const Condition = struct {
        position: u32,
        module: u32,
        message: []const u8,
    };

    //
    // Returns the next condition, or null after the last.
    //
    pub fn next(conditions: *LoadConditions) ?Condition {
        const rest = conditions.rest;
        if (rest.len == 0) {
            return null;
        }
        const length = std.mem.readInt(u32, rest[8..12], .little);
        conditions.rest = rest[12 + length ..];
        return .{
            .position = std.mem.readInt(u32, rest[0..4], .little),
            .module = std.mem.readInt(u32, rest[4..8], .little),
            .message = rest[12..][0..length],
        };
    }
};

//
// Returns the bytes the failure message fields of `module` give, or "" when they are zero.
//
pub fn __failure_text_of(module: *const ModuleInfo) []const u8 {
    if (module.failure_message_length == 0) {
        return "";
    }
    const bytes: [*]const u8 = @ptrFromInt(module.failure_message_address);
    return bytes[0..module.failure_message_length];
}

//
// Returns the text that tells `module` from the others of the same file, or null for the one with
// no query, fragment or `type` import attribute.
//
pub fn instance_of(module: *const ModuleInfo) ?[]const u8 {
    if (module.instance_address == 0) {
        return null;
    }
    const bytes: [*]const u8 = @ptrFromInt(module.instance_address);
    return bytes[0..module.instance_length];
}

//
// Returns the `type` import attribute that names this instance of a TypeScript module, or null
// for a module imported without one.
//
pub fn import_type_of(module: *const ModuleInfo) ?[]const u8 {
    const instance = instance_of(module) orelse return null;
    const end = std.mem.indexOfScalar(u8, instance, 0) orelse return null;
    return instance[end + 1 ..];
}

//
// Returns the query and the fragment of the module's URL, each with the `?` or `#` before it, or ""
// for a URL with neither.
//
pub fn url_suffix_of(module: *const ModuleInfo) []const u8 {
    const instance = instance_of(module) orelse return "";
    return instance[0 .. std.mem.indexOfScalar(u8, instance, 0) orelse instance.len];
}

//
// Reads the strings of a failure message of a module with module_flag_failed_attributes, each a
// little-endian u32 length and its WTF-8 bytes: the path of the module whose import node refuses,
// then each import attribute's key and value.
//
pub const FailedAttributes = struct {
    //
    // The bytes not read yet.
    //
    rest: []const u8,

    //
    // Returns the next string, or null after the last.
    //
    pub fn next(strings: *FailedAttributes) ?[]const u8 {
        if (strings.rest.len == 0) {
            return null;
        }
        const length = std.mem.readInt(u32, strings.rest[0..4], .little);
        const text = strings.rest[4..][0..length];
        strings.rest = strings.rest[4 + length ..];
        return text;
    }
};

//
// Returns a module's export records.
//
pub fn exports_of(module: *const ModuleInfo) []const ExportInfo {
    if (module.export_count == 0) {
        return &.{};
    }
    const records: [*]const ExportInfo = @ptrFromInt(module.exports_address);
    return records[0..module.export_count];
}

//
// Returns an exported name's bytes.
//
pub fn export_name_of(record: *const ExportInfo) []const u8 {
    assert(record.kind <= export_kind_global);
    if (record.name_length == 0) {
        return "";
    }
    const bytes: [*]const u8 = @ptrFromInt(record.name_address);
    return bytes[0..record.name_length];
}

//
// Returns the FunctionInfo at an address in a ModuleInfo.
//
pub fn function_info_at(address: u64) *const FunctionInfo {
    assert(address != 0);
    assert(address % 8 == 0);
    return @ptrFromInt(address);
}

test {
    _ = @import("program-info.test.zig");
}

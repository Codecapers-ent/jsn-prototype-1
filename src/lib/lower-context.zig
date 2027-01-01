//
// Holds the state lowering shares while it turns one module into IR, and the operations every
// lowering file uses on it: the module-wide tables (functions, data blobs, program cells, string
// constants, the frame slot of each binding and the environment slot of each scope), the state of
// the function being lowered (its builder, scope, exception handler and the stack of loops,
// switches, labels, finally blocks and iterators around the current statement), and reading,
// writing and initializing bindings wherever they live.
//

const std = @import("std");
const ir = @import("ir.zig");
const syntax_tree = @import("syntax-tree.zig");
const scope_analysis = @import("scope-analysis.zig");
const lower_builder = @import("lower-builder.zig");
const lower_module = @import("lower-module.zig");
const diagnostic_module = @import("diagnostic.zig");
const node_modules = @import("node-modules.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const Tree = syntax_tree.Tree;
const Analysis = scope_analysis.Analysis;
const Binding = scope_analysis.Binding;
const FunctionBuilder = lower_builder.FunctionBuilder;
const LoweredFunction = lower_module.LoweredFunction;
const SourceLocation = diagnostic_module.SourceLocation;
const no_index = scope_analysis.no_index;
const values = ir.values;

//
// The kinds of compiled function, numbered as the FunctionInfo record in runtime-abi.md numbers
// them.
//
pub const FunctionKind = enum(u32) {
    normal = 0,
    arrow = 1,
    method = 2,
    getter = 3,
    setter = 4,
    generator = 5,
    async_function = 6,
    async_generator = 7,
    async_arrow = 8,
    base_constructor = 9,
    derived_constructor = 10,
    class_field_initializer = 11,
    generator_method = 12,
    async_method = 13,
    async_generator_method = 14,
    module_body = 15,
    async_module_body = 16,
};

//
// The FunctionInfo flag bits of runtime-abi.md.
//
pub const function_flags = struct {
    pub const is_strict: u32 = 1;
    pub const has_simple_parameters: u32 = 2;
    pub const uses_arguments: u32 = 4;
};

//
// The byte offsets in a FunctionInfo record.
//
pub const function_info_offsets = struct {
    pub const code_address: u32 = 0;
    pub const kind: u32 = 8;
    pub const flags: u32 = 12;
    pub const length: u32 = 16;
    pub const name_length: u32 = 20;
    pub const module_index: u32 = 24;
    pub const source_address: u32 = 32;
    pub const source_start: u32 = 40;
    pub const source_length: u32 = 44;
    pub const name: u32 = 48;
};

//
// The byte offset of an environment's parent pointer and of its first slot, fixed by design.md.
//
pub const environment_parent_offset: u32 = 8;
pub const environment_first_slot_offset: u32 = 16;

//
// A string constant of the module: the cell that caches its string value and the blob of its
// bytes.
//
pub const StringConstant = struct {
    //
    // The module-local cell jsn_string_constant caches the value in.
    //
    global: ir.GlobalId,

    //
    // The module-local blob of the WTF-8 bytes.
    //
    data: ir.DataId,
};

//
// The module-wide state of lowering one module.
//
pub const ModuleLowering = struct {
    //
    // The module's whole tree, read only.
    //
    tree: *const Tree,

    //
    // The scope analysis of the tree, read only.
    //
    analysis: *const Analysis,

    //
    // The finished functions, by module-local id. A function's id is reserved before its body is
    // lowered, so an outer function can refer to it, and its entry is filled in when it is done.
    //
    functions: std.ArrayList(LoweredFunction),

    //
    // The data blobs, by module-local id.
    //
    data_blobs: std.ArrayList(ir.DataBlob),

    //
    // The words the linker sets to module indexes.
    //
    data_patches: std.ArrayList(lower_module.DataPatch),

    //
    // The next free module-local global id.
    //
    global_count: u32,

    //
    // Each string constant's bytes to its cell and blob, so each string is stored once. The keys
    // borrow the blobs' bytes.
    //
    string_constants: std.StringHashMapUnmanaged(StringConstant),

    //
    // Each byte blob's bytes to its id, for names and texts passed as bytes and a length. The
    // keys borrow the blobs' bytes.
    //
    byte_blobs: std.StringHashMapUnmanaged(ir.DataId),

    //
    // The frame slot of each binding that lives in one, by binding index, valid while its scope
    // is open.
    //
    binding_slots: []u32,

    //
    // The frame slot holding each scope's environment pointer, by scope index, valid while the
    // scope is open.
    //
    environment_slots: []u32,

    //
    // Whether each function scope is a derived class constructor, by scope index, so `this` in it
    // and in its arrow functions is checked for EMPTY.
    //
    is_derived_constructor: []bool,

    //
    // The blob holding the module's own index, or no_index until first needed.
    //
    module_index_data: ir.DataId,

    //
    // The modules the module requests, in source order.
    //
    requests: std.ArrayList(lower_module.ModuleRequest),

    //
    // The blob holding the index of each requested module, by request, or no_index until first
    // needed.
    //
    request_index_data: std.ArrayList(ir.DataId),

    //
    // The blob holding the module's whole source text, which each FunctionInfo record points at
    // for Function.prototype.toString, or null when the source is not embedded.
    //
    source_data: ?ir.DataId = null,

    //
    // The module's source text, borrowed, so a top-level await can name its source line in the
    // warning the program prints when the await never settles; empty when the compiler did not
    // read it.
    //
    source: []const u8 = "",

    //
    // The mask, over node_modules.global_modules, of the modules that define a global the
    // module's code names, so the compiler compiles them into the program.
    //
    global_modules: u64 = 0,

    //
    // The global names the module's code reads or writes, borrowed from its tree, so the linker
    // keeps the built-in area that makes each (docs/tree-shaking.md).
    //
    global_names: std.StringArrayHashMapUnmanaged(void) = .empty,

    //
    // Whether the module's code can reach the global object other than by a global's name, as
    // a non-strict function's `this` can, so the linker keeps every built-in area.
    //
    uses_global_object: bool = false,

    //
    // The text of every string constant the module's code makes, borrowed from its blob in
    // data_blobs since a caller may free the text it passed, property names among them, so the
    // linker keeps the built-in methods of those names (docs/tree-shaking.md).
    //
    string_names: std.StringArrayHashMapUnmanaged(void) = .empty,

    //
    // Whether the module's code names a property by a key worked out as it runs, as in
    // `value[name]`, so the linker keeps every built-in method.
    //
    uses_computed_keys: bool = false,

    //
    // The bindings the keys of `uses_computed_keys`'s kind read when each key is a number, a
    // BigInt or one of the program's string constants as long as those bindings hold such
    // values, as `i` in `value[i]` or `k` in `value[k]` after `const k = "log"`. Such a key names
    // no method the program's names do not, so the module uses computed keys only when one of
    // these bindings may hold something else (resolve_numeric_keys).
    //
    key_reads: std.ArrayList(KeyRead) = .empty,

    //
    // The bindings the module's code stores a value in that may be anything, as far as the
    // compiler can tell: every store but those note_binding_store takes as a key's kind.
    //
    not_numeric_bindings: std.ArrayList(u32) = .empty,

    //
    // The bindings the module's code stores a string literal in.
    //
    string_store_bindings: std.ArrayList(u32) = .empty,

    //
    // Each store of a value that is a key's kind as long as the bindings it reads hold such a
    // value, as `j = i + 1` reads `i`: one edge for each binding read.
    //
    numeric_store_edges: std.ArrayList(NumericStoreEdge) = .empty,

    //
    // The bindings the next store into a binding reads when that store's value is a key's kind
    // as long as they hold such a value, set by expect_numeric_store just before the store,
    // which takes it; null when the value may be anything.
    //
    numeric_store_reads: ?[]const KeyRead = null,

    //
    // Whether the next store's value can be a string literal, with numeric_store_reads.
    //
    numeric_store_has_string: bool = false,

    //
    // The bindings expect_numeric_store's expression reads, which numeric_store_reads borrows.
    //
    numeric_store_scratch: std.ArrayList(KeyRead) = .empty,

    //
    // The fixed starts of the strings the next store's value can be, as "get" for `"get" +
    // part`, with numeric_store_reads; borrowed from the tree.
    //
    numeric_store_prefixes: std.ArrayList([]const u8) = .empty,

    //
    // Whether the next store's value is one taken from the iteration of an array literal, with
    // numeric_store_reads (expect_iteration_store).
    //
    numeric_store_from_iteration: bool = false,

    //
    // The fixed starts of the strings each store into a binding can be.
    //
    prefix_stores: std.ArrayList(PrefixStore) = .empty,

    //
    // The bindings a store gives a value taken from the iteration of an array literal.
    //
    iteration_store_bindings: std.ArrayList(u32) = .empty,

    //
    // The fixed starts of the keys the module's code works out as it runs, borrowed from the
    // tree, as "get" in `value["get" + part]`: the linker keeps the built-in members whose names
    // start with one of them (docs/tree-shaking.md).
    //
    key_prefixes: std.StringArrayHashMapUnmanaged(void) = .empty,

    //
    // The fixed starts note_property_key finds in the key it is given, which it moves into
    // key_prefixes once the key is known to be narrowed.
    //
    key_prefix_scratch: std.ArrayList([]const u8) = .empty,

    //
    // Whether a key can be a string taken from the iteration of an array literal, which
    // resolve_numeric_keys sets (LoweredModule.keys_from_array_iteration).
    //
    keys_from_array_iteration: bool = false,

    //
    // The property nodes of the computed member reads whose object is a const binding, as `k`
    // in `table[k]`: a read lets no object out, as a write with a key of `__proto__` could
    // change the object's prototype (resolve_own_object_keys).
    //
    computed_reads: std.AutoHashMapUnmanaged(NodeIndex, void) = .empty,

    //
    // The keys worked out as the module runs, narrowed by nothing else, that name a property of
    // an object a const binding holds, which resolve_own_object_keys narrows when the object is
    // the program's own.
    //
    own_object_keys: std.ArrayList(OwnObjectKey) = .empty,

    //
    // The bindings the keys of own_object_keys read, as key_reads holds those of other keys.
    //
    own_key_reads: std.ArrayList(KeyRead) = .empty,

    //
    // The prototypes whose every member a key reaches through an object of the program's own,
    // which resolve_own_object_keys sets.
    //
    prototype_members: PrototypeMembers = .{},

    //
    // Whether the module's code holds an `import()` or `import.source()` call, whose import
    // attributes the runtime checks with node's errors, so the compiler compiles in
    // node:internal/errors.
    //
    uses_dynamic_import: bool = false,

    //
    // Whether the module's code spreads an object into another, which reads every property it
    // has.
    //
    copies_properties: bool = false,
};

//
// Notes that the code of `module` names the global `name`, which it reads or writes through the
// global object, so the program holds the module that defines it, if a module does.
//
pub fn note_global(gpa: Allocator, module: *ModuleLowering, name: []const u8) Allocator.Error!void {
    assert(name.len > 0);
    module.global_modules |= node_modules.global_module_mask(name);
    try module.global_names.put(gpa, name, {});
}

//
// A store into a binding whose value is a number, a BigInt or one of the program's string
// constants as long as `read` holds such a value.
//
pub const NumericStoreEdge = struct {
    //
    // The binding stored into.
    //
    binding: u32,

    //
    // A binding the stored value reads.
    //
    read: u32,

    //
    // Whether the value uses `read` as a number, as `+` does, so the stored value is such a
    // value only when `read` holds a number or a BigInt; otherwise the value is `read`'s own,
    // as in `j = i`.
    //
    is_numeric: bool,
};

//
// A binding a key, or a stored value, reads.
//
pub const KeyRead = struct {
    //
    // The binding.
    //
    binding: u32,

    //
    // Whether the value uses the binding as a number, as `+` does: then the binding must hold a
    // number or a BigInt, and otherwise a number, a BigInt or one of the program's string
    // constants.
    //
    is_numeric: bool,
};

//
// A store into a binding of a string that starts with a fixed text, as `name = "get" + part`.
//
pub const PrefixStore = struct {
    //
    // The binding stored into.
    //
    binding: u32,

    //
    // The text the string starts with, borrowed from the tree.
    //
    prefix: []const u8,
};

//
// How a key worked out as the module runs names a property of an object of a const binding.
//
pub const OwnObjectUse = enum {
    //
    // A read, as `table[key]`, which can hand out whatever the object's prototype chain holds.
    //
    read,

    //
    // `key in table`, which only asks whether the object or its prototype chain has the key.
    //
    has,
};

//
// A key worked out as the module runs that names a property of the object a const binding
// holds.
//
pub const OwnObjectKey = struct {
    //
    // The const binding.
    //
    binding: u32,

    //
    // How the key names the property.
    //
    use: OwnObjectUse,

    //
    // Whether the key is a number, a BigInt or one of the program's string constants as long
    // as the bindings own_key_reads holds for it from reads_start to reads_end hold such values,
    // which narrows it as note_property_key narrows a key, whatever the object.
    //
    is_key_kind: bool,

    //
    // Where the key's reads start in own_key_reads.
    //
    reads_start: u32,

    //
    // Where the key's reads end in own_key_reads.
    //
    reads_end: u32,
};

//
// The prototypes whose every member a module's keys can reach through its own objects.
//
pub const PrototypeMembers = struct {
    //
    // Object.prototype's, through an object literal's or an array literal's prototype chain.
    //
    object: bool = false,

    //
    // Array.prototype's, through an array literal's prototype chain.
    //
    array: bool = false,
};

//
// Notes that the code of `module` names a property by the key expression `node`, which makes it
// use computed keys unless the key is a string or number literal, or as long as the bindings it
// reads hold such values a number, a BigInt or one of the program's string constants, which
// resolve_numeric_keys checks once the module is lowered. A number or a BigInt as a key names a
// property by its digits, or by `NaN`, `Infinity` or `-Infinity`, and `undefined` from a var read
// before its store by `undefined`, and no built-in method has any of those names; a string
// constant of the program is among the names the linker keeps methods for.
//
pub fn note_property_key(gpa: Allocator, module: *ModuleLowering, node: NodeIndex) Allocator.Error!void {
    if (!try narrow_property_key(gpa, module, node)) module.uses_computed_keys = true;
}

//
// Notes the key expression `node` as note_property_key does, but returns false, noting nothing,
// where note_property_key would make the module use computed keys. A key that is a string with
// a fixed start, as `"get" + part` or `` `get${part}` ``, adds its start to key_prefixes.
//
pub fn narrow_property_key(gpa: Allocator, module: *ModuleLowering, node: NodeIndex) Allocator.Error!bool {
    switch (syntax_tree.node_at(module.tree, node).data) {
        .string_literal, .numeric_literal => return true,
        else => {},
    }
    if (module.uses_computed_keys) return true;
    const start = module.key_reads.items.len;
    var has_string = false;
    module.key_prefix_scratch.clearRetainingCapacity();
    if (!try is_key_expression(gpa, module, node, false, &module.key_reads, &has_string, &module.key_prefix_scratch)) {
        module.key_reads.shrinkRetainingCapacity(start);
        return false;
    }
    for (module.key_prefix_scratch.items) |prefix| try module.key_prefixes.put(gpa, prefix, {});
    return true;
}

//
// Notes that the code of `module` reads the property of the object `object` by the computed key
// `key`, as note_property_key does, except that a key nothing else narrows, on a const binding's
// object, is left for resolve_own_object_keys, which narrows it when the object is the program's
// own.
//
pub fn note_member_read_key(gpa: Allocator, module: *ModuleLowering, object: NodeIndex, key: NodeIndex) Allocator.Error!void {
    const binding = own_object_binding(module, object) orelse return note_property_key(gpa, module, key);
    try module.computed_reads.put(gpa, key, {});
    try note_own_object_key(gpa, module, binding, key, .read);
}

//
// Notes the key `key` on the object of the const binding `binding`, which resolve_numeric_keys
// narrows as it narrows other keys when the bindings it reads hold a key's kind of value, and
// otherwise as resolve_own_object_keys can.
//
fn note_own_object_key(gpa: Allocator, module: *ModuleLowering, binding: u32, key: NodeIndex, use: OwnObjectUse) Allocator.Error!void {
    switch (syntax_tree.node_at(module.tree, key).data) {
        .string_literal, .numeric_literal => return,
        else => {},
    }
    if (module.uses_computed_keys) return;
    const start: u32 = @intCast(module.own_key_reads.items.len);
    var has_string = false;
    module.key_prefix_scratch.clearRetainingCapacity();
    const is_key_kind = try is_key_expression(gpa, module, key, false, &module.own_key_reads, &has_string, &module.key_prefix_scratch);
    if (is_key_kind) {
        for (module.key_prefix_scratch.items) |prefix| try module.key_prefixes.put(gpa, prefix, {});
    } else {
        module.own_key_reads.shrinkRetainingCapacity(start);
    }
    try module.own_object_keys.append(gpa, .{
        .binding = binding,
        .use = use,
        .is_key_kind = is_key_kind,
        .reads_start = start,
        .reads_end = @intCast(module.own_key_reads.items.len),
    });
}

//
// Notes that the code of `module` asks whether the object `object` has the key `key`, in
// `key in object`, as note_member_read_key does for a read.
//
pub fn note_in_key(gpa: Allocator, module: *ModuleLowering, key: NodeIndex, object: NodeIndex) Allocator.Error!void {
    const binding = own_object_binding(module, object) orelse return note_property_key(gpa, module, key);
    try note_own_object_key(gpa, module, binding, key, .has);
}

//
// The const binding the expression `node` reads, when it is a name outside any `with`, or null.
//
pub fn own_object_binding(module: *const ModuleLowering, node: NodeIndex) ?u32 {
    if (syntax_tree.node_at(module.tree, node).data != .identifier) return null;
    const binding = module.analysis.node_map[node];
    if (binding == no_index or module.analysis.with_map[node] != no_index) return null;
    if (module.analysis.bindings.items[binding].kind != .const_binding) return null;
    return binding;
}

//
// The text a string the expression `node` makes starts with, borrowed from the tree, when it is
// a `+` whose leftmost operand is a string literal or a template, as `"get" + part`, which makes
// a string that starts with the literal whatever the other operands are, or a template whose
// first part is not empty, as `` `get${part}` ``; null otherwise, or when the text is empty.
// is_key_expression takes a template without substitutions as the whole string it is.
//
pub fn string_prefix_of(module: *const ModuleLowering, node: NodeIndex) ?[]const u8 {
    var leftmost = node;
    while (true) {
        const data = syntax_tree.node_at(module.tree, leftmost).data;
        if (data != .binary_expression) {
            break;
        }
        if (data.binary_expression.operator != .@"+") return null;
        leftmost = data.binary_expression.left;
    }
    switch (syntax_tree.node_at(module.tree, leftmost).data) {
        .string_literal => |text| {
            if (leftmost == node) return null;
            const bytes = syntax_tree.string_bytes(module.tree, text);
            return if (bytes.len > 0) bytes else null;
        },
        .template_literal => |fields| {
            // A template without substitutions is a whole string, which starts with its text
            // as the leftmost operand of a `+`.
            const first = syntax_tree.node_list_items(module.tree, fields.quasis)[0];
            const cooked = syntax_tree.node_at(module.tree, first).data.template_element.cooked orelse return null;
            const bytes = syntax_tree.string_bytes(module.tree, cooked);
            return if (bytes.len > 0) bytes else null;
        },
        else => return null,
    }
}

//
// Whether the value of the expression `node` is a number, a BigInt or, unless `numeric` is set,
// one of the program's string constants, as long as each binding it appends to `reads` holds
// such a value, as KeyRead says: a numeric or string literal, a template without
// substitutions, `++` or `--`, unary `-`, `+` or `~`, a binary operator that converts both
// sides with ToNumeric, `+` of two numbers, a conditional, comma or logical expression whose
// results are such values, or a read of a binding; or, unless `numeric` is set, a string with a
// fixed start (string_prefix_of), whose start it appends to `prefixes`. Sets `has_string` when
// the value can be a string. A false answer may leave bindings in `reads` and starts in
// `prefixes`. Anything else, such as a call, a property or a string made by `+` that starts with
// something else, may be anything.
//
pub fn is_key_expression(
    gpa: Allocator,
    module: *ModuleLowering,
    node: NodeIndex,
    numeric: bool,
    reads: *std.ArrayList(KeyRead),
    has_string: *bool,
    prefixes: *std.ArrayList([]const u8),
) Allocator.Error!bool {
    // The expressions whose values the value can be, next one last. The value is a key's when each
    // of them is, so a chain of conditionals, logical operators or, for a number, `+` takes no
    // stack.
    var pending: std.ArrayList(NodeIndex) = .empty;
    defer pending.deinit(gpa);
    try pending.append(gpa, node);
    while (pending.pop()) |item| {
        switch (syntax_tree.node_at(module.tree, item).data) {
            .numeric_literal, .bigint_literal, .update_expression => {},
            .string_literal => {
                if (numeric) return false;
                has_string.* = true;
            },
            .template_literal => |fields| {
                if (numeric) return false;
                if (syntax_tree.node_list_items(module.tree, fields.expressions).len > 0) {
                    const prefix = string_prefix_of(module, item) orelse return false;
                    try prefixes.append(gpa, prefix);
                }
                // Without substitutions it is a string constant, which lowering adds to the
                // module's string names.
                has_string.* = true;
            },
            .unary_expression => |fields| switch (fields.operator) {
                .@"-", .@"+", .@"~" => {},
                else => return false,
            },
            .binary_expression => |fields| switch (fields.operator) {
                .@"+" => {
                    if (numeric) {
                        try pending.appendSlice(gpa, &.{ fields.right, fields.left });
                        continue;
                    }
                    const start = reads.items.len;
                    if (try is_key_expression(gpa, module, item, true, reads, has_string, prefixes)) {
                        continue;
                    }
                    reads.shrinkRetainingCapacity(start);
                    const prefix = string_prefix_of(module, item) orelse return false;
                    has_string.* = true;
                    try prefixes.append(gpa, prefix);
                },
                .@"-", .@"*", .@"/", .@"%", .@"**", .@"&", .@"|", .@"^", .@"<<", .@">>", .@">>>" => {},
                else => return false,
            },
            .conditional_expression => |fields| {
                try pending.appendSlice(gpa, &.{ fields.alternate, fields.consequent });
            },
            .logical_expression => |fields| {
                // `||`, `&&` and `??` each give one of their operands.
                try pending.appendSlice(gpa, &.{ fields.right, fields.left });
            },
            .sequence_expression => |list| {
                const items = syntax_tree.node_list_items(module.tree, list);
                try pending.append(gpa, items[items.len - 1]);
            },
            .identifier => {
                const binding = module.analysis.node_map[item];
                if (binding == no_index or module.analysis.with_map[item] != no_index) return false;
                try reads.append(gpa, .{ .binding = binding, .is_numeric = numeric });
            },
            else => return false,
        }
    }
    return true;
}

//
// Sets the store into a binding that comes next to be one of a key's kind of value, so it does
// not stop the binding from holding only numbers, BigInts and the program's string constants: a
// store of the expression `node`'s value, when it is such a value, with `numeric` asking for a
// number, as the right side of `+=` is, and `also_read`, a binding the value also reads as a
// number, such as the target of `+=`. A null `node` stores a number or BigInt that reads only
// `also_read`. The caller clears numeric_store_reads after the store, which takes it when the
// store is into a binding.
//
pub fn expect_numeric_store(
    gpa: Allocator,
    module: *ModuleLowering,
    node: ?NodeIndex,
    numeric: bool,
    also_read: ?u32,
) Allocator.Error!void {
    module.numeric_store_reads = null;
    module.numeric_store_has_string = false;
    module.numeric_store_from_iteration = false;
    if (module.uses_computed_keys) return;
    module.numeric_store_scratch.clearRetainingCapacity();
    module.numeric_store_prefixes.clearRetainingCapacity();
    if (node) |expression| {
        if (!try is_key_expression(
            gpa,
            module,
            expression,
            numeric,
            &module.numeric_store_scratch,
            &module.numeric_store_has_string,
            &module.numeric_store_prefixes,
        )) return;
    }
    if (also_read) |binding| try module.numeric_store_scratch.append(gpa, .{ .binding = binding, .is_numeric = true });
    module.numeric_store_reads = module.numeric_store_scratch.items;
}

//
// Sets the store into a binding that comes next, of a value a for-of loop takes from iterating
// the array literal whose elements are `elements`, to be one of a key's kind of value when each
// element is one, as expect_numeric_store does for one expression: `name` in
// `for (const name of ["log", "warn"])`. The array's iterator gives its elements only while
// %ArrayIteratorPrototype%.next is the built-in one, which the linker checks
// (LoweredModule.keys_from_array_iteration). A hole, a spread or any other element leaves the
// store one that may be anything.
//
pub fn expect_iteration_store(
    gpa: Allocator,
    module: *ModuleLowering,
    elements: []const NodeIndex,
) Allocator.Error!void {
    module.numeric_store_reads = null;
    module.numeric_store_has_string = false;
    module.numeric_store_from_iteration = false;
    if (module.uses_computed_keys) return;
    module.numeric_store_scratch.clearRetainingCapacity();
    module.numeric_store_prefixes.clearRetainingCapacity();
    for (elements) |element| {
        switch (syntax_tree.node_at(module.tree, element).data) {
            .array_hole, .spread_element => return,
            else => {},
        }
        if (!try is_key_expression(
            gpa,
            module,
            element,
            false,
            &module.numeric_store_scratch,
            &module.numeric_store_has_string,
            &module.numeric_store_prefixes,
        )) return;
    }
    module.numeric_store_from_iteration = true;
    module.numeric_store_reads = module.numeric_store_scratch.items;
}

//
// Notes a store into `binding`: of a key's kind of value, with the reads numeric_store_reads
// names, when that is set, which this clears, and otherwise a store of a value that may be
// anything.
//
pub fn note_binding_store(gpa: Allocator, module: *ModuleLowering, binding: u32) Allocator.Error!void {
    const reads = module.numeric_store_reads;
    const has_string = module.numeric_store_has_string;
    const from_iteration = module.numeric_store_from_iteration;
    module.numeric_store_reads = null;
    module.numeric_store_has_string = false;
    module.numeric_store_from_iteration = false;
    if (module.uses_computed_keys) return;
    if (reads) |list| {
        if (has_string) try module.string_store_bindings.append(gpa, binding);
        for (module.numeric_store_prefixes.items) |prefix| {
            try module.prefix_stores.append(gpa, .{ .binding = binding, .prefix = prefix });
        }
        module.numeric_store_prefixes.clearRetainingCapacity();
        if (from_iteration) try module.iteration_store_bindings.append(gpa, binding);
        for (list) |read| {
            try module.numeric_store_edges.append(gpa, .{ .binding = binding, .read = read.binding, .is_numeric = read.is_numeric });
        }
        return;
    }
    try module.not_numeric_bindings.append(gpa, binding);
}

//
// Sets `module.uses_computed_keys` when a binding that a key of key_reads reads may hold a value
// that is not a key's kind: a binding that is not a var, let or const binding, one with a store
// that may be anything, or one with a store that reads such a binding; and, where the key uses
// the binding as a number, one that may hold a string, through a string literal stored into it
// or through the bindings its stores read, worked out until nothing changes.
//
pub fn resolve_numeric_keys(gpa: Allocator, module: *ModuleLowering) Allocator.Error!void {
    if (module.uses_computed_keys) return;
    if (module.key_reads.items.len == 0 and module.own_object_keys.items.len == 0) return;
    const bindings = module.analysis.bindings.items;
    // A binding that may hold anything, and one that may hold a string constant.
    var not_key = try std.DynamicBitSetUnmanaged.initEmpty(gpa, bindings.len);
    defer not_key.deinit(gpa);
    var not_number = try std.DynamicBitSetUnmanaged.initEmpty(gpa, bindings.len);
    defer not_number.deinit(gpa);
    for (bindings, 0..) |record, index| {
        switch (record.kind) {
            .var_binding, .let_binding, .const_binding => {},
            else => {
                not_key.set(index);
                not_number.set(index);
            },
        }
    }
    for (module.not_numeric_bindings.items) |binding| {
        not_key.set(binding);
        not_number.set(binding);
    }
    for (module.string_store_bindings.items) |binding| not_number.set(binding);
    var is_changed = true;
    while (is_changed) {
        is_changed = false;
        for (module.numeric_store_edges.items) |edge| {
            const makes_anything = not_key.isSet(edge.read) or (edge.is_numeric and not_number.isSet(edge.read));
            if (makes_anything and !not_key.isSet(edge.binding)) {
                not_key.set(edge.binding);
                not_number.set(edge.binding);
                is_changed = true;
            } else if (!edge.is_numeric and not_number.isSet(edge.read) and !not_number.isSet(edge.binding)) {
                not_number.set(edge.binding);
                is_changed = true;
            }
        }
    }
    for (module.key_reads.items) |read| {
        if (not_key.isSet(read.binding) or (read.is_numeric and not_number.isSet(read.binding))) {
            module.uses_computed_keys = true;
            return;
        }
    }
    // A key on the object of a const binding that is not a key's kind is narrowed by the
    // object, when resolve_own_object_keys can.
    var own_keys: std.ArrayList(OwnObjectKey) = .empty;
    defer own_keys.deinit(gpa);
    for (module.own_object_keys.items) |*key| {
        if (key.is_key_kind) {
            for (module.own_key_reads.items[key.reads_start..key.reads_end]) |read| {
                if (not_key.isSet(read.binding) or (read.is_numeric and not_number.isSet(read.binding))) {
                    key.is_key_kind = false;
                    break;
                }
            }
        }
        if (!key.is_key_kind) try own_keys.append(gpa, key.*);
    }
    try resolve_own_object_keys(gpa, module, own_keys.items);
    if (module.uses_computed_keys) return;
    // The bindings whose values a key can be: those a key reads, and those whose values a
    // store into one of them copies, worked out until nothing changes. A key whose binding holds
    // a string with a fixed start names the members that start with it, and one whose binding
    // holds a string from the iteration of an array literal holds one only while the array's
    // iterator is the built-in one.
    var into_key = try std.DynamicBitSetUnmanaged.initEmpty(gpa, bindings.len);
    defer into_key.deinit(gpa);
    for (module.key_reads.items) |read| into_key.set(read.binding);
    for (module.own_object_keys.items) |key| {
        if (!key.is_key_kind) continue;
        for (module.own_key_reads.items[key.reads_start..key.reads_end]) |read| into_key.set(read.binding);
    }
    is_changed = true;
    while (is_changed) {
        is_changed = false;
        for (module.numeric_store_edges.items) |edge| {
            if (edge.is_numeric or !into_key.isSet(edge.binding) or into_key.isSet(edge.read)) continue;
            into_key.set(edge.read);
            is_changed = true;
        }
    }
    for (module.prefix_stores.items) |store| {
        if (into_key.isSet(store.binding)) try module.key_prefixes.put(gpa, store.prefix, {});
    }
    for (module.iteration_store_bindings.items) |binding| {
        if (into_key.isSet(binding)) module.keys_from_array_iteration = true;
    }
}

//
// What resolve_own_object_keys finds of a const binding a key names a property of.
//
const OwnObject = struct {
    //
    // The binding's references in the module's code, its declaration's included.
    //
    references: u32 = 0,

    //
    // The references that let the object out of no one's hands: the declaration, the object of
    // a member expression that is not called, a computed member read and the right side of
    // `in`.
    //
    contained: u32 = 0,

    //
    // Whether a use can give the object a prototype other than its literal's, or let code the
    // compiler cannot see do so: a call of one of its members, which gets the object as `this`,
    // a member named `__proto__`, an export, or a name inside `with`.
    //
    is_escaped: bool = false,

    //
    // The literal that made the object, once the scan finds its declaration.
    //
    literal: OwnLiteral = .none,
};

//
// The literal a const binding's declaration gives it, as resolve_own_object_keys sees it.
//
const OwnLiteral = enum {
    //
    // Not yet found, or not a literal resolve_own_object_keys narrows.
    //
    none,

    //
    // An object literal, whose prototype is Object.prototype.
    //
    object,

    //
    // An object literal with `__proto__: null`, which has no prototype.
    //
    null_object,

    //
    // An array literal, whose prototype is Array.prototype.
    //
    array,
};

//
// Narrows `keys`, those of own_object_keys that are not a key's kind of value, which
// resolve_numeric_keys passes, or makes the module use computed keys when it cannot. A
// key names a property of the program's own object when the const binding was declared with an
// object or array literal that has no getter or setter and gives no prototype other than null,
// and the module's code uses the binding only as the object of member expressions it does not
// call, none named `__proto__` and none computed but reads, and as the right side of `in`: then
// no code can change the object's prototype, so a key can reach only its own properties and its
// literal's prototype chain. `key in object` then keeps every member of the prototypes on that
// chain, and nothing else; a read keeps nothing for an object with no prototype, but every
// member otherwise, since Object.prototype's methods look up keys they are given.
//
pub fn resolve_own_object_keys(gpa: Allocator, module: *ModuleLowering, keys: []const OwnObjectKey) Allocator.Error!void {
    if (module.uses_computed_keys or keys.len == 0) return;
    var objects: std.AutoHashMapUnmanaged(u32, OwnObject) = .empty;
    defer objects.deinit(gpa);
    for (keys) |key| try objects.put(gpa, key.binding, .{});
    const tree = module.tree;
    const node_map = module.analysis.node_map;
    for (tree.nodes.items, 0..) |node, index| {
        switch (node.data) {
            .identifier => {
                const object = objects.getPtr(node_map[index]) orelse continue;
                object.references += 1;
                if (module.analysis.with_map[index] != no_index) object.is_escaped = true;
            },
            .member_expression => |fields| {
                const object = own_object_of(module, &objects, fields.object) orelse continue;
                if (fields.is_computed) {
                    // A computed write could store a prototype under `__proto__`.
                    if (!module.computed_reads.contains(fields.property)) object.is_escaped = true;
                } else if (std.mem.eql(u8, member_name(module, fields.property), "__proto__")) {
                    object.is_escaped = true;
                }
                object.contained += 1;
            },
            .call_expression => |fields| mark_called(module, &objects, fields.callee),
            .tagged_template_expression => |fields| mark_called(module, &objects, fields.tag),
            .binary_expression => |fields| {
                if (fields.operator != .in) continue;
                const object = own_object_of(module, &objects, fields.right) orelse continue;
                object.contained += 1;
            },
            .variable_declarator => |fields| {
                const object = own_object_of(module, &objects, fields.id) orelse continue;
                object.contained += 1;
                object.literal = if (fields.init) |init| own_literal_of(module, init) else .none;
            },
            .export_named_declaration => |fields| {
                const declaration = fields.declaration orelse continue;
                const data = syntax_tree.node_at(tree, declaration).data;
                if (data != .variable_declaration) continue;
                for (syntax_tree.node_list_items(tree, data.variable_declaration.declarations)) |declarator| {
                    const id = syntax_tree.node_at(tree, declarator).data.variable_declarator.id;
                    if (own_object_of(module, &objects, id)) |object| object.is_escaped = true;
                }
            },
            else => {},
        }
    }
    for (keys) |key| {
        const object = objects.get(key.binding).?;
        const is_own = !object.is_escaped and object.contained == object.references and object.literal != .none;
        if (!is_own) {
            module.uses_computed_keys = true;
            return;
        }
        switch (key.use) {
            .read => if (object.literal != .null_object) {
                module.uses_computed_keys = true;
                return;
            },
            .has => switch (object.literal) {
                .none, .null_object => {},
                .object => module.prototype_members.object = true,
                .array => {
                    module.prototype_members.object = true;
                    module.prototype_members.array = true;
                },
            },
        }
    }
}

//
// The entry of `objects` for the const binding the expression `node` reads, or null.
//
fn own_object_of(module: *const ModuleLowering, objects: *std.AutoHashMapUnmanaged(u32, OwnObject), node: NodeIndex) ?*OwnObject {
    if (syntax_tree.node_at(module.tree, node).data != .identifier) return null;
    return objects.getPtr(module.analysis.node_map[node]);
}

//
// Marks escaped the object whose member the callee `callee` is, which the call gets as `this`.
//
fn mark_called(module: *const ModuleLowering, objects: *std.AutoHashMapUnmanaged(u32, OwnObject), callee: NodeIndex) void {
    var node = callee;
    if (syntax_tree.node_at(module.tree, node).data == .chain_expression) node = syntax_tree.node_at(module.tree, node).data.chain_expression;
    const data = syntax_tree.node_at(module.tree, node).data;
    if (data != .member_expression) return;
    if (own_object_of(module, objects, data.member_expression.object)) |object| object.is_escaped = true;
}

//
// The name of a non-computed member's property: an identifier's text, or empty for a private
// name.
//
fn member_name(module: *const ModuleLowering, property: NodeIndex) []const u8 {
    return switch (syntax_tree.node_at(module.tree, property).data) {
        .identifier => |text| syntax_tree.string_bytes(module.tree, text),
        else => "",
    };
}

//
// The literal the initializer `node` is, as resolve_own_object_keys narrows it: an array
// literal, or an object literal with no getter or setter whose only `__proto__: value` gives
// null.
//
fn own_literal_of(module: *const ModuleLowering, node: NodeIndex) OwnLiteral {
    const tree = module.tree;
    switch (syntax_tree.node_at(tree, node).data) {
        .array_expression => return .array,
        .object_expression => |list| {
            var literal: OwnLiteral = .object;
            for (syntax_tree.node_list_items(tree, list)) |item| {
                const property = switch (syntax_tree.node_at(tree, item).data) {
                    .property => |fields| fields,
                    else => continue,
                };
                if (property.kind != .init) return .none;
                if (property.is_computed or property.is_shorthand or property.is_method) continue;
                const name = switch (syntax_tree.node_at(tree, property.key).data) {
                    .identifier, .string_literal => |text| syntax_tree.string_bytes(tree, text),
                    else => continue,
                };
                if (!std.mem.eql(u8, name, "__proto__")) continue;
                if (syntax_tree.node_at(tree, property.value).data != .null_literal) return .none;
                literal = .null_object;
            }
            return literal;
        },
        else => return .none,
    }
}

//
// Sets up `module` to lower the module whose tree is `tree` and analysis `analysis`, which it
// borrows. The caller frees it with deinit_module_lowering.
//
pub fn init_module_lowering(
    gpa: Allocator,
    module: *ModuleLowering,
    tree: *const Tree,
    analysis: *const Analysis,
) Allocator.Error!void {
    module.* = .{
        .tree = tree,
        .analysis = analysis,
        .functions = .empty,
        .data_blobs = .empty,
        .data_patches = .empty,
        .global_count = analysis.global_count,
        .string_constants = .empty,
        .byte_blobs = .empty,
        .binding_slots = &.{},
        .environment_slots = &.{},
        .is_derived_constructor = &.{},
        .module_index_data = no_index,
        .requests = .empty,
        .request_index_data = .empty,
    };
    errdefer deinit_module_lowering(gpa, module);
    module.binding_slots = try gpa.alloc(u32, analysis.bindings.items.len);
    @memset(module.binding_slots, no_index);
    module.environment_slots = try gpa.alloc(u32, analysis.scopes.items.len);
    @memset(module.environment_slots, no_index);
    module.is_derived_constructor = try gpa.alloc(bool, analysis.scopes.items.len);
    @memset(module.is_derived_constructor, false);
    assert(module.global_count >= analysis.import_count);
}

//
// Frees everything `module` holds: the functions, blobs, patches and requests still in it (those
// lower_module has not moved into its result) and the tables.
//
pub fn deinit_module_lowering(gpa: Allocator, module: *ModuleLowering) void {
    assert(module.global_count >= module.analysis.import_count);
    module.global_names.deinit(gpa);
    module.string_names.deinit(gpa);
    module.key_reads.deinit(gpa);
    module.not_numeric_bindings.deinit(gpa);
    module.string_store_bindings.deinit(gpa);
    module.numeric_store_edges.deinit(gpa);
    module.numeric_store_scratch.deinit(gpa);
    module.numeric_store_prefixes.deinit(gpa);
    module.prefix_stores.deinit(gpa);
    module.iteration_store_bindings.deinit(gpa);
    module.key_prefixes.deinit(gpa);
    module.key_prefix_scratch.deinit(gpa);
    module.computed_reads.deinit(gpa);
    module.own_object_keys.deinit(gpa);
    module.own_key_reads.deinit(gpa);

    for (module.functions.items) |lowered| {
        gpa.free(lowered.function.instructions);
        gpa.free(lowered.argument_slots);
    }
    module.functions.deinit(gpa);
    for (module.data_blobs.items) |blob| {
        gpa.free(blob.bytes);
        gpa.free(blob.function_references);
        gpa.free(blob.data_references);
    }
    module.data_blobs.deinit(gpa);
    module.data_patches.deinit(gpa);
    module.string_constants.deinit(gpa);
    module.byte_blobs.deinit(gpa);
    gpa.free(module.binding_slots);
    gpa.free(module.environment_slots);
    gpa.free(module.is_derived_constructor);
    for (module.requests.items) |request| {
        gpa.free(request.specifier);
        free_request_attributes(gpa, request.attributes);
    }
    module.requests.deinit(gpa);
    module.request_index_data.deinit(gpa);
    module.* = undefined;
}

//
// Returns the index of the request for `specifier` with no import attributes, as
// add_attributed_request does.
//
pub fn add_module_request(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: []const u8,
    location: SourceLocation,
    is_static: bool,
) Allocator.Error!u32 {
    return add_attributed_request(gpa, module, specifier, &.{}, location, is_static);
}

//
// Returns the index of the request for `specifier` with the import attributes `attributes`, which
// are in the order of their keys, in the module's requests, adding it the first time at
// `location`. A static import or export marks it static.
//
pub fn add_attributed_request(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: []const u8,
    attributes: []const syntax_tree.RequestAttribute,
    location: SourceLocation,
    is_static: bool,
) Allocator.Error!u32 {
    for (module.requests.items, 0..) |*request, index| {
        if (!request.is_require and std.mem.eql(u8, request.specifier, specifier) and
            same_request_attributes(request.attributes, attributes))
        {
            if (is_static) {
                request.is_static = true;
            }
            return @intCast(index);
        }
    }
    try module.request_index_data.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupe(u8, specifier);
    errdefer gpa.free(copy);
    const attributes_copy = try copy_request_attributes(gpa, attributes);
    errdefer free_request_attributes(gpa, attributes_copy);
    try module.requests.append(gpa, .{
        .specifier = copy,
        .location = location,
        .is_static = is_static,
        .attributes = attributes_copy,
    });
    module.request_index_data.appendAssumeCapacity(no_index);
    assert(module.requests.items.len == module.request_index_data.items.len);
    return @intCast(module.requests.items.len - 1);
}

//
// Returns whether `left` and `right`, both in the order of their keys, are the same attributes.
//
pub fn same_request_attributes(
    left: []const syntax_tree.RequestAttribute,
    right: []const syntax_tree.RequestAttribute,
) bool {
    if (left.len != right.len) {
        return false;
    }
    for (left, right) |one, other| {
        if (!std.mem.eql(u8, one.key, other.key) or !std.mem.eql(u8, one.value, other.value)) {
            return false;
        }
    }
    return true;
}

//
// Returns a copy of `attributes` and their text, which free_request_attributes frees.
//
pub fn copy_request_attributes(
    gpa: Allocator,
    attributes: []const syntax_tree.RequestAttribute,
) Allocator.Error![]const syntax_tree.RequestAttribute {
    const copies = try gpa.alloc(syntax_tree.RequestAttribute, attributes.len);
    var made: usize = 0;
    errdefer {
        for (copies[0..made]) |copy| {
            gpa.free(copy.key);
            gpa.free(copy.value);
        }
        gpa.free(copies);
    }
    for (attributes, copies) |attribute, *copy| {
        const key = try gpa.dupe(u8, attribute.key);
        errdefer gpa.free(key);
        copy.* = .{
            .key = key,
            .value = try gpa.dupe(u8, attribute.value),
        };
        made += 1;
    }
    return copies;
}

//
// Frees what copy_request_attributes returned.
//
pub fn free_request_attributes(gpa: Allocator, attributes: []const syntax_tree.RequestAttribute) void {
    for (attributes) |attribute| {
        gpa.free(attribute.key);
        gpa.free(attribute.value);
    }
    gpa.free(attributes);
}

//
// Returns the index of the require request for `specifier` in the module's requests, adding it
// the first time at `location`. A require request is resolved the way `require` resolves a
// specifier, so it is kept apart from an import of the same specifier.
//
pub fn add_require_request(
    gpa: Allocator,
    module: *ModuleLowering,
    specifier: []const u8,
    location: SourceLocation,
) Allocator.Error!u32 {
    for (module.requests.items, 0..) |request, index| {
        if (request.is_require and std.mem.eql(u8, request.specifier, specifier)) {
            assert(!request.is_static);
            return @intCast(index);
        }
    }
    try module.request_index_data.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupe(u8, specifier);
    errdefer gpa.free(copy);
    try module.requests.append(gpa, .{
        .specifier = copy,
        .location = location,
        .is_static = false,
        .is_require = true,
    });
    module.request_index_data.appendAssumeCapacity(no_index);
    assert(module.requests.items.len == module.request_index_data.items.len);
    return @intCast(module.requests.items.len - 1);
}

//
// What a control entry around the current statement is.
//
pub const ControlKind = enum {
    //
    // A loop: `break` and `continue` go to it.
    //
    loop,

    //
    // A switch: only `break` goes to it.
    //
    switch_statement,

    //
    // A labelled statement that is not a loop: only `break` with its label goes to it.
    //
    labeled_block,

    //
    // A try statement with a finally block, which every exit through it runs first.
    //
    finally,

    //
    // A for-of loop's iterator, which every exit out of the loop closes.
    //
    iterator,
};

//
// A place a `break`, `continue` or `return` leaves through a finally block, which the finally
// block goes on to once it has run.
//
pub const FinallyExit = struct {
    //
    // What the exit is.
    //
    kind: ExitKind,

    //
    // The index of the control entry a break or continue goes to, or no_index for a return.
    //
    target: u32,
};

//
// What kind of exit.
//
pub const ExitKind = enum {
    break_statement,
    continue_statement,
    return_statement,
};

//
// One entry on the stack of loops, switches, labels, finally blocks and iterators around the
// current statement.
//
pub const ControlEntry = struct {
    //
    // What it is.
    //
    kind: ControlKind,

    //
    // The labels of a loop or labelled statement: a range of FunctionLowering.label_names.
    //
    label_start: u32,
    label_count: u32,

    //
    // Where a `break` goes, for a loop, switch or labelled block.
    //
    break_label: ir.Label,

    //
    // Where a `continue` goes, for a loop.
    //
    continue_label: ir.Label,

    //
    // The exception handler in effect outside the entry, where an exception thrown while leaving
    // it goes.
    //
    outer_handler: ir.Label,

    //
    // The finally block's start, for a finally entry.
    //
    finally_label: ir.Label,

    //
    // The slot holding the number of the exit a finally block continues with: 0 for falling off
    // the end of the try or catch block, 1 for a throw, 2 and up for the entries of `exits`.
    //
    completion_slot: ir.Slot,

    //
    // The slot holding the thrown value while a finally block runs for a throw.
    //
    value_slot: ir.Slot,

    //
    // The exits through a finally block, where exit i has completion number i + 2.
    //
    exits: std.ArrayList(FinallyExit),

    //
    // The slot holding the iterator record, for an iterator entry.
    //
    record_slot: ir.Slot,
};

//
// The completion numbers of a finally block that are not exits.
//
pub const completion_normal: u64 = 0;
pub const completion_throw: u64 = 1;
pub const completion_first_exit: u64 = 2;

//
// The state of lowering one function.
//
pub const FunctionLowering = struct {
    //
    // The module's state.
    //
    module: *ModuleLowering,

    //
    // The place in the source of the call being lowered now, which the runtime calls that can
    // run JavaScript code are marked with (`call`), or line 0 outside any call. lower_expression
    // sets it for each call and restores it after.
    //
    position: ir.SourcePosition = .{ .line = 0, .column = 0 },

    //
    // The place the last source_position instruction marked, so a run of calls from one place
    // takes one marker.
    //
    marked_position: ir.SourcePosition = .{ .line = 0, .column = 0 },

    //
    // The function's instructions so far.
    //
    builder: FunctionBuilder,

    //
    // The function's scope in the analysis.
    //
    function_scope: u32,

    //
    // The scope the lowering is in.
    //
    scope: u32,

    //
    // Where an exception goes from the current place: the innermost catch or finally block, an
    // iterator to close, or throw_label.
    //
    handler: ir.Label,

    //
    // The function's exception exit, which returns the exception value.
    //
    throw_label: ir.Label,

    //
    // The kind of function.
    //
    kind: FunctionKind,

    //
    // The slot holding the environment the function's closure was created with, or no_index when
    // the function does not read it.
    //
    closure_environment: u32,

    //
    // The slot a `return` through a finally block keeps its value in while the block runs, the
    // first slot after the parameters.
    //
    return_slot: ir.Slot,

    //
    // The loops, switches, labels, finally blocks and iterators around the current statement.
    //
    control: std.ArrayList(ControlEntry),

    //
    // The label names of the control entries, and the labels waiting for the next statement.
    //
    label_names: std.ArrayList([]const u8),

    //
    // How many names at the end of label_names wait for the next statement.
    //
    pending_label_count: u32,

    //
    // Where an optional chain being lowered goes when a `?.` finds null or undefined, or no_index
    // outside an optional chain.
    //
    optional_label: u32,

    //
    // The slot holding the stack of the `using` and `await using` values of the statement list
    // being lowered, or no_index outside a list that holds such a declaration.
    //
    using_stack: ir.Slot,

    //
    // Whether the function is non-strict code, which only a CommonJS module's code can be, so
    // its references follow non-strict mode's rules: an assignment to a name no scope declares makes
    // a property of the global object, and a failed write or delete is ignored rather than
    // thrown.
    //
    is_non_strict: bool = false,
};

//
// Sets up `function` to lower the function whose scope is `function_scope` in `module`, of `kind`.
//
pub fn init_function_lowering(
    function: *FunctionLowering,
    module: *ModuleLowering,
    function_scope: u32,
    kind: FunctionKind,
) void {
    assert(function_scope < module.analysis.scopes.items.len);

    function.* = .{
        .module = module,
        .builder = undefined,
        .function_scope = function_scope,
        .scope = function_scope,
        .handler = 0,
        .throw_label = 0,
        .kind = kind,
        .closure_environment = no_index,
        .return_slot = no_index,
        .control = .empty,
        .label_names = .empty,
        .pending_label_count = 0,
        .optional_label = no_index,
        .using_stack = no_index,
    };
    lower_builder.init_builder(&function.builder);
    function.throw_label = lower_builder.new_label(&function.builder);
    function.handler = function.throw_label;
    function.return_slot = lower_builder.allocate_slot(&function.builder);
    assert(function.handler == 0);
}

//
// Frees what `function` holds but its builder, which finish_builder or deinit_builder takes.
//
pub fn deinit_function_lowering(gpa: Allocator, function: *FunctionLowering) void {
    assert(function.control.items.len == 0 or function.control.items.len > 0);

    for (function.control.items) |*entry| {
        entry.exits.deinit(gpa);
    }
    function.control.deinit(gpa);
    function.label_names.deinit(gpa);
}

//
// Returns the tree of the module being lowered.
//
pub fn tree_of(function: *const FunctionLowering) *const Tree {
    return function.module.tree;
}

//
// Returns the node at `index`.
//
pub fn node_of(function: *const FunctionLowering, index: NodeIndex) *const syntax_tree.Node {
    return syntax_tree.node_at(function.module.tree, index);
}

//
// Returns the bytes of an Identifier, string literal or other node holding a StringReference.
//
pub fn string_of(
    function: *const FunctionLowering,
    reference: syntax_tree.StringReference,
) []const u8 {
    return syntax_tree.string_bytes(function.module.tree, reference);
}

//
// Returns the scope record at `index`.
//
pub fn scope_at(function: *const FunctionLowering, index: u32) *const scope_analysis.Scope {
    assert(index < function.module.analysis.scopes.items.len);

    return &function.module.analysis.scopes.items[index];
}

//
// Returns the binding record at `index`.
//
pub fn binding_at(function: *const FunctionLowering, index: u32) *const Binding {
    assert(index < function.module.analysis.bindings.items.len);

    return &function.module.analysis.bindings.items[index];
}

//
// Returns a new label of the function.
//
pub fn new_label(function: *FunctionLowering) ir.Label {
    return lower_builder.new_label(&function.builder);
}

//
// Returns a new slot of the function, given back with release_slots.
//
pub fn new_slot(function: *FunctionLowering) ir.Slot {
    return lower_builder.allocate_slot(&function.builder);
}

//
// Returns the first of `count` new consecutive slots.
//
pub fn new_slots(function: *FunctionLowering, count: u32) ir.Slot {
    return lower_builder.allocate_slots(&function.builder, count);
}

//
// Returns where the slot stack is, for release_slots.
//
pub fn slot_mark(function: *const FunctionLowering) u32 {
    return function.builder.slot_top;
}

//
// Gives back the slots handed out since `mark`.
//
pub fn release_slots(function: *FunctionLowering, mark: u32) void {
    lower_builder.release_slots(&function.builder, mark);
}

//
// Appends a call of runtime function `name` with `arguments` after the runtime state, going to
// the current exception handler when it throws.
//
pub fn call(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ?ir.Slot,
    name: []const u8,
    arguments: []const ir.Slot,
) Allocator.Error!void {
    try mark_position(gpa, function);
    try lower_builder.emit_call(
        gpa,
        &function.builder,
        destination,
        name,
        arguments,
        function.handler,
    );
}

//
// Appends a source_position instruction for the call being lowered, when it is a new place, so
// the frames of the JavaScript code a runtime call runs report that place as their caller's.
//
pub fn mark_position(gpa: Allocator, function: *FunctionLowering) Allocator.Error!void {
    const position = function.position;
    if (position.line == 0) {
        return;
    }
    if (position.line == function.marked_position.line and position.column == function.marked_position.column) {
        return;
    }
    try lower_builder.emit(gpa, &function.builder, .{ .source_position = position });
    function.marked_position = position;
}

//
// Appends a call of runtime function `name` that never throws.
//
pub fn call_infallible(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ?ir.Slot,
    name: []const u8,
    arguments: []const ir.Slot,
) Allocator.Error!void {
    try lower_builder.emit_call(gpa, &function.builder, destination, name, arguments, null);
}

//
// Appends a load of a constant.
//
pub fn constant(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    value: u64,
) Allocator.Error!void {
    try lower_builder.emit_constant(gpa, &function.builder, destination, value);
}

//
// Appends a copy of one slot to another.
//
pub fn move(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    source: ir.Slot,
) Allocator.Error!void {
    try lower_builder.emit_move(gpa, &function.builder, destination, source);
}

//
// Places a label.
//
pub fn place(gpa: Allocator, function: *FunctionLowering, label: ir.Label) Allocator.Error!void {
    try lower_builder.place_label(gpa, &function.builder, label);
}

//
// Appends a jump.
//
pub fn jump(gpa: Allocator, function: *FunctionLowering, label: ir.Label) Allocator.Error!void {
    try lower_builder.emit_jump(gpa, &function.builder, label);
}

//
// Appends a branch taken when `slot` holds `value`.
//
pub fn branch_if_equal(
    gpa: Allocator,
    function: *FunctionLowering,
    slot: ir.Slot,
    value: u64,
    target: ir.Label,
) Allocator.Error!void {
    try lower_builder.emit_branch_if_equal(gpa, &function.builder, slot, value, target);
}

//
// Appends a branch taken when `slot` does not hold `value`.
//
pub fn branch_if_not_equal(
    gpa: Allocator,
    function: *FunctionLowering,
    slot: ir.Slot,
    value: u64,
    target: ir.Label,
) Allocator.Error!void {
    try lower_builder.emit_branch_if_not_equal(gpa, &function.builder, slot, value, target);
}

//
// Adds a data blob owning `bytes` with no references and returns its id.
//
pub fn add_data_blob(
    gpa: Allocator,
    module: *ModuleLowering,
    bytes: []u8,
    alignment: u32,
) Allocator.Error!ir.DataId {
    assert(alignment >= 1);
    assert(alignment <= 8);

    const id: ir.DataId = @intCast(module.data_blobs.items.len);
    try module.data_blobs.append(gpa, .{
        .id = id,
        .bytes = bytes,
        .alignment = alignment,
        .function_references = &.{},
        .data_references = &.{},
    });
    return id;
}

//
// Returns the id of a blob holding a copy of `bytes`, adding it the first time, so each text is
// stored once per module.
//
pub fn byte_blob(
    gpa: Allocator,
    module: *ModuleLowering,
    bytes: []const u8,
) Allocator.Error!ir.DataId {
    if (module.byte_blobs.get(bytes)) |existing| {
        return existing;
    }
    const copy = try gpa.dupe(u8, bytes);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(copy);
    const id = try add_data_blob(gpa, module, copy, 1);
    is_owned = false;
    try module.byte_blobs.put(gpa, copy, id);
    assert(module.data_blobs.items[id].bytes.len == bytes.len);
    return id;
}

//
// Returns a new module-local global cell.
//
pub fn new_global(module: *ModuleLowering) ir.GlobalId {
    const global = module.global_count;
    module.global_count += 1;
    assert(module.global_count > global);
    return global;
}

//
// Returns the string constant for `bytes`, adding its cell and blob the first time.
//
pub fn string_constant_of(
    gpa: Allocator,
    module: *ModuleLowering,
    bytes: []const u8,
) Allocator.Error!StringConstant {
    if (module.string_constants.get(bytes)) |existing| {
        return existing;
    }
    const data = try byte_blob(gpa, module, bytes);
    try module.string_names.put(gpa, module.data_blobs.items[data].bytes, {});
    const entry: StringConstant = .{
        .global = new_global(module),
        .data = data,
    };
    try module.string_constants.put(gpa, module.data_blobs.items[data].bytes, entry);
    return entry;
}

//
// Appends the loads of a constant's cell address, blob address and byte length into three
// consecutive new slots and returns the first: the last three arguments of jsn_string_constant,
// jsn_bigint_constant and jsn_console_log_string.
//
pub fn load_constant_arguments(
    gpa: Allocator,
    function: *FunctionLowering,
    global: ir.GlobalId,
    data: ir.DataId,
) Allocator.Error!ir.Slot {
    const first = new_slots(function, 3);
    const length = function.module.data_blobs.items[data].bytes.len;
    try lower_builder.emit(gpa, &function.builder, .{
        .load_global_address = .{
            .destination = first,
            .global = global,
        },
    });
    try lower_builder.emit(gpa, &function.builder, .{
        .load_data_address = .{
            .destination = first + 1,
            .data = data,
        },
    });
    try constant(gpa, function, first + 2, length);
    return first;
}

//
// Appends code that puts the string value of `bytes` in `destination`.
//
pub fn load_string(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    bytes: []const u8,
) Allocator.Error!void {
    const string = try string_constant_of(gpa, function.module, bytes);
    const mark = slot_mark(function);
    const first = try load_constant_arguments(gpa, function, string.global, string.data);
    try call_infallible(
        gpa,
        function,
        destination,
        "jsn_string_constant",
        &.{ first, first + 1, first + 2 },
    );
    release_slots(function, mark);
}

//
// Appends code that puts the address of data blob `data` in `destination`.
//
pub fn load_data_address(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    data: ir.DataId,
) Allocator.Error!void {
    try lower_builder.emit(gpa, &function.builder, .{
        .load_data_address = .{
            .destination = destination,
            .data = data,
        },
    });
}

//
// Appends code that puts the address of global cell `global` in `destination`.
//
pub fn load_global_address(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    global: ir.GlobalId,
) Allocator.Error!void {
    try lower_builder.emit(gpa, &function.builder, .{
        .load_global_address = .{
            .destination = destination,
            .global = global,
        },
    });
}

//
// Appends code that puts the address and the byte length of a copy of `bytes` in two new
// consecutive slots and returns the first, for the (bytes, length) argument pairs of the runtime.
//
pub fn load_bytes_arguments(
    gpa: Allocator,
    function: *FunctionLowering,
    bytes: []const u8,
) Allocator.Error!ir.Slot {
    const data = try byte_blob(gpa, function.module, bytes);
    const first = new_slots(function, 2);
    try load_data_address(gpa, function, first, data);
    try constant(gpa, function, first + 1, bytes.len);
    return first;
}

//
// Appends a call of a runtime function that always throws with a message of `bytes`, such as
// jsn_throw_type_error, so control goes to the current exception handler.
//
pub fn throw_with_message(
    gpa: Allocator,
    function: *FunctionLowering,
    name: []const u8,
    bytes: []const u8,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const first = try load_bytes_arguments(gpa, function, bytes);
    try call(gpa, function, null, name, &.{ first, first + 1 });
    release_slots(function, mark);
}

//
// Returns the blob holding the module's own index, adding it and its data patch the first time.
//
pub fn module_index_blob(gpa: Allocator, module: *ModuleLowering) Allocator.Error!ir.DataId {
    if (module.module_index_data != no_index) {
        return module.module_index_data;
    }
    const bytes = try gpa.alloc(u8, 8);
    @memset(bytes, 0);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(bytes);
    const id = try add_data_blob(gpa, module, bytes, 8);
    is_owned = false;
    try module.data_patches.append(gpa, .{
        .data = id,
        .offset = 0,
        .module = .own,
    });
    module.module_index_data = id;
    return id;
}

//
// Returns the blob holding the index of requested module `request`, adding it and its data patch
// the first time.
//
pub fn request_index_blob(
    gpa: Allocator,
    module: *ModuleLowering,
    request: u32,
) Allocator.Error!ir.DataId {
    assert(request < module.request_index_data.items.len);

    if (module.request_index_data.items[request] != no_index) {
        return module.request_index_data.items[request];
    }
    const bytes = try gpa.alloc(u8, 8);
    @memset(bytes, 0);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(bytes);
    const id = try add_data_blob(gpa, module, bytes, 8);
    is_owned = false;
    try module.data_patches.append(gpa, .{
        .data = id,
        .offset = 0,
        .module = .{ .request = request },
    });
    module.request_index_data.items[request] = id;
    return id;
}

//
// Appends code that loads the 64-bit word in blob `data` into `destination`: a module index.
//
pub fn load_blob_word(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    data: ir.DataId,
) Allocator.Error!void {
    try load_data_address(gpa, function, destination, data);
    try lower_builder.emit_load_field(gpa, &function.builder, destination, destination, 0);
}

//
// Adds the FunctionInfo record of runtime-abi.md for function `id` and returns its blob: the code
// address the linker fills in, `kind`, `flags`, `length`, the module index the linker fills in
// and `name`.
//
pub fn function_info_blob(
    gpa: Allocator,
    module: *ModuleLowering,
    id: ir.FunctionId,
    kind: FunctionKind,
    flags: u32,
    length: u32,
    name: []const u8,
) Allocator.Error!ir.DataId {
    const offsets = function_info_offsets;
    const size = std.mem.alignForward(usize, offsets.name + name.len, 8);
    const bytes = try gpa.alloc(u8, size);
    var is_owned = true;
    errdefer if (is_owned) gpa.free(bytes);
    @memset(bytes, 0);
    std.mem.writeInt(u32, bytes[offsets.kind..][0..4], @intFromEnum(kind), .little);
    std.mem.writeInt(u32, bytes[offsets.flags..][0..4], flags, .little);
    std.mem.writeInt(u32, bytes[offsets.length..][0..4], length, .little);
    std.mem.writeInt(u32, bytes[offsets.name_length..][0..4], @intCast(name.len), .little);
    @memcpy(bytes[offsets.name..][0..name.len], name);
    const references = try gpa.alloc(ir.FunctionReference, 1);
    errdefer gpa.free(references);
    references[0] = .{
        .offset = offsets.code_address,
        .function = id,
    };
    try module.data_patches.ensureUnusedCapacity(gpa, 1);
    const data: ir.DataId = @intCast(module.data_blobs.items.len);
    try module.data_blobs.append(gpa, .{
        .id = data,
        .bytes = bytes,
        .alignment = 8,
        .function_references = references,
        .data_references = &.{},
    });
    is_owned = false;
    module.data_patches.appendAssumeCapacity(.{
        .data = data,
        .offset = offsets.module_index,
        .module = .own,
    });
    // A record made for a function the module has reserved is that function's, for the linker's
    // table of functions for call sites (docs/call-sites.md).
    if (id < module.functions.items.len) {
        module.functions.items[id].function.info = data;
    }
    return data;
}

//
// Points the FunctionInfo record in blob `data` at its source text, the bytes from `start` to
// `end` of the module's source, so Function.prototype.toString returns them: it writes the start
// and length and has the linker fill in the address of the module's source blob. It does nothing
// when the module's source is not embedded or the function has no source text.
//
pub fn set_function_source(
    gpa: Allocator,
    module: *ModuleLowering,
    data: ir.DataId,
    start: u32,
    end: u32,
) Allocator.Error!void {
    assert(start <= end);
    assert(data < module.data_blobs.items.len);

    const source = module.source_data orelse return;
    if (start == end) {
        return;
    }
    const offsets = function_info_offsets;
    const blob = &module.data_blobs.items[data];
    assert(blob.data_references.len == 0);
    const bytes: []u8 = @constCast(blob.bytes);
    assert(bytes.len >= offsets.name);
    std.mem.writeInt(u32, bytes[offsets.source_start..][0..4], start, .little);
    std.mem.writeInt(u32, bytes[offsets.source_length..][0..4], end - start, .little);
    const references = try gpa.alloc(ir.DataReference, 1);
    references[0] = .{
        .offset = offsets.source_address,
        .data = source,
    };
    blob.data_references = references;
}

//
// Reserves the next module-local function id, whose entry finish_function fills in, so a closure
// can refer to a function before its body is lowered.
//
pub fn reserve_function(gpa: Allocator, module: *ModuleLowering) Allocator.Error!ir.FunctionId {
    const id: ir.FunctionId = @intCast(module.functions.items.len);
    try module.functions.append(gpa, .{
        .function = .{
            .id = id,
            .slot_count = ir.parameter_slot_count,
            .label_count = 0,
            .instructions = &.{},
        },
        .argument_slots = &.{},
    });
    return id;
}

//
// Ends `function`: places its exception exit, which returns the exception value, and stores its
// finished IR under `id`.
//
pub fn finish_function(
    gpa: Allocator,
    function: *FunctionLowering,
    id: ir.FunctionId,
) Allocator.Error!void {
    assert(function.control.items.len == 0);
    assert(id < function.module.functions.items.len);

    try place(gpa, function, function.throw_label);
    const slot = new_slot(function);
    try constant(gpa, function, slot, values.exception_value);
    try lower_builder.emit_return(gpa, &function.builder, slot);
    var lowered = try lower_builder.finish_builder(gpa, &function.builder, id);
    lowered.function.info = function.module.functions.items[id].function.info;
    function.module.functions.items[id] = lowered;
}

//
// Returns the innermost scope that has an environment from `scope` out to the function's own
// scope, or no_index when none of them has one.
//
pub fn innermost_environment_scope(function: *const FunctionLowering, scope: u32) u32 {
    assert(scope != no_index);

    var current = scope;
    while (scope_at(function, current).environment_size == 0) {
        if (current == function.function_scope) {
            return no_index;
        }
        current = scope_at(function, current).parent;
    }
    assert(scope_at(function, current).function == function.function_scope);
    return current;
}

//
// Appends code that puts the environment pointer in effect at `scope` in a slot and returns the
// slot: the environment of the innermost scope that has one, else the closure environment, else
// a new slot holding 0.
//
pub fn current_environment(
    gpa: Allocator,
    function: *FunctionLowering,
    scope: u32,
) Allocator.Error!ir.Slot {
    const environment_scope = innermost_environment_scope(function, scope);
    if (environment_scope != no_index) {
        const slot = function.module.environment_slots[environment_scope];
        assert(slot != no_index);
        return slot;
    }
    if (function.closure_environment != no_index) {
        return function.closure_environment;
    }
    const slot = new_slot(function);
    try constant(gpa, function, slot, 0);
    return slot;
}

//
// Returns how many parent links lead from the closure environment of the current function to
// the environment of `target`, a scope of an outer function.
//
pub fn environment_hops(function: *const FunctionLowering, target: u32) u32 {
    var hops: u32 = 0;
    var current = scope_at(function, function.function_scope).parent;
    while (current != target) {
        assert(current != no_index);
        const record = scope_at(function, current);
        if (record.environment_size > 0) {
            hops += 1;
        }
        current = record.parent;
    }
    assert(scope_at(function, target).environment_size > 0);
    return hops;
}

//
// Where a binding lives, worked out for one access.
//
pub const BindingPlace = union(enum) {
    //
    // A frame slot.
    //
    frame: ir.Slot,

    //
    // A program cell.
    //
    global: ir.GlobalId,

    //
    // Slot `offset` from the environment pointer in slot `base`.
    //
    environment: EnvironmentPlace,
};

//
// A binding's place in an environment.
//
pub const EnvironmentPlace = struct {
    //
    // The slot holding the environment pointer.
    //
    base: ir.Slot,

    //
    // The byte offset of the binding in the environment.
    //
    offset: u32,
};

//
// Appends whatever code reaches binding `binding` from the current function (walking the parent
// links of outer environments into a new slot) and returns its place.
//
pub fn binding_place(
    gpa: Allocator,
    function: *FunctionLowering,
    binding: u32,
) Allocator.Error!BindingPlace {
    const record = binding_at(function, binding);
    if (record.global != no_index) {
        return .{ .global = record.global };
    }
    if (!record.is_captured) {
        if (record.kind == .function_name) {
            return .{ .frame = ir.parameter_slots.callee };
        }
        const slot = function.module.binding_slots[binding];
        assert(slot != no_index);
        return .{ .frame = slot };
    }
    const offset = environment_first_slot_offset + 8 * record.environment_index;
    const binding_function = scope_at(function, record.scope).function;
    if (binding_function == function.function_scope) {
        const base = function.module.environment_slots[record.scope];
        assert(base != no_index);
        return .{
            .environment = .{
                .base = base,
                .offset = offset,
            },
        };
    }
    assert(function.closure_environment != no_index);
    const hops = environment_hops(function, record.scope);
    if (hops == 0) {
        return .{
            .environment = .{
                .base = function.closure_environment,
                .offset = offset,
            },
        };
    }
    const base = new_slot(function);
    var source: ir.Slot = function.closure_environment;
    var hop: u32 = 0;
    while (hop < hops) : (hop += 1) {
        try lower_builder.emit_load_field(
            gpa,
            &function.builder,
            base,
            source,
            environment_parent_offset,
        );
        source = base;
    }
    return .{
        .environment = .{
            .base = base,
            .offset = offset,
        },
    };
}

//
// Appends a load of the value at `place` into `destination`.
//
pub fn load_place(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    place_value: BindingPlace,
) Allocator.Error!void {
    switch (place_value) {
        .frame => |slot| try move(gpa, function, destination, slot),
        .global => |global| {
            try load_global_address(gpa, function, destination, global);
            try lower_builder.emit_load_field(gpa, &function.builder, destination, destination, 0);
        },
        .environment => |fields| {
            try lower_builder.emit_load_field(
                gpa,
                &function.builder,
                destination,
                fields.base,
                fields.offset,
            );
        },
    }
}

//
// Appends a store of `source` at `place`.
//
pub fn store_place(
    gpa: Allocator,
    function: *FunctionLowering,
    place_value: BindingPlace,
    source: ir.Slot,
) Allocator.Error!void {
    switch (place_value) {
        .frame => |slot| try move(gpa, function, slot, source),
        .global => |global| {
            const address = new_slot(function);
            try load_global_address(gpa, function, address, global);
            try lower_builder.emit_store_field(gpa, &function.builder, address, 0, source);
        },
        .environment => |fields| {
            try lower_builder.emit_store_field(
                gpa,
                &function.builder,
                fields.base,
                fields.offset,
                source,
            );
        },
    }
}

//
// Returns whether a read of `binding` at node `reference` in the current function must check for
// EMPTY: true for the kinds with a TDZ, unless the binding belongs to the current function, is
// not in a switch, and the reference comes after its declaration.
//
pub fn needs_initialization_check(
    function: *const FunctionLowering,
    binding: u32,
    reference: NodeIndex,
) bool {
    const record = binding_at(function, binding);
    switch (record.kind) {
        .let_binding, .const_binding, .class_binding, .class_name, .default_export => {},
        .import_binding => return true,
        .parameter => {
            if (record.initialized_after == no_index) {
                return false;
            }
        },
        else => return false,
    }
    const scope = scope_at(function, record.scope);
    if (scope.function != function.function_scope) {
        return true;
    }
    if (scope.kind == .switch_block) {
        return true;
    }
    if (record.initialized_after == no_index) {
        return true;
    }
    if (reference == no_index) {
        return true;
    }
    return reference <= record.initialized_after;
}

//
// Appends a check that `slot`, the value of `binding`, is not EMPTY, throwing a ReferenceError
// that names the binding when it is.
//
pub fn check_initialized(
    gpa: Allocator,
    function: *FunctionLowering,
    slot: ir.Slot,
    binding: u32,
) Allocator.Error!void {
    const record = binding_at(function, binding);
    const done = new_label(function);
    try branch_if_not_equal(gpa, function, slot, values.empty_value, done);
    var name = record.name;
    if (name.len == 0) {
        name = "default";
    }
    const mark = slot_mark(function);
    const first = try load_bytes_arguments(gpa, function, name);
    try call(gpa, function, null, "jsn_throw_uninitialized", &.{ first, first + 1 });
    release_slots(function, mark);
    try place(gpa, function, done);
}

//
// Appends a read of binding `binding`, referred to at node `reference` (no_index when no node
// refers to it), into `destination`, with the EMPTY check when the binding needs one.
//
pub fn read_binding(
    gpa: Allocator,
    function: *FunctionLowering,
    destination: ir.Slot,
    binding: u32,
    reference: NodeIndex,
) Allocator.Error!void {
    const mark = slot_mark(function);
    const place_value = try binding_place(gpa, function, binding);
    try load_place(gpa, function, destination, place_value);
    release_slots(function, mark);
    if (needs_initialization_check(function, binding, reference)) {
        try check_initialized(gpa, function, destination, binding);
    }
}

//
// Appends a store of `source` into binding `binding` as its initialization: no check.
//
pub fn initialize_binding(
    gpa: Allocator,
    function: *FunctionLowering,
    binding: u32,
    source: ir.Slot,
) Allocator.Error!void {
    try note_binding_store(gpa, function.module, binding);
    const mark = slot_mark(function);
    const place_value = try binding_place(gpa, function, binding);
    try store_place(gpa, function, place_value, source);
    release_slots(function, mark);
}

//
// Appends an assignment of `source` to binding `binding` at node `reference`: a ReferenceError
// when the binding is still EMPTY, a TypeError when it cannot be assigned, else the store.
//
pub fn assign_binding(
    gpa: Allocator,
    function: *FunctionLowering,
    binding: u32,
    source: ir.Slot,
    reference: NodeIndex,
) Allocator.Error!void {
    try note_binding_store(gpa, function.module, binding);
    const record = binding_at(function, binding);
    const mark = slot_mark(function);
    const place_value = try binding_place(gpa, function, binding);
    if (needs_initialization_check(function, binding, reference)) {
        const current = new_slot(function);
        try load_place(gpa, function, current, place_value);
        try check_initialized(gpa, function, current, binding);
    }
    switch (record.kind) {
        // The name of a function expression is an immutable binding, which non-strict code
        // assigns to without effect and strict mode code cannot assign to.
        .function_name => if (!function.is_non_strict) {
            const first = try load_bytes_arguments(gpa, function, record.name);
            try call(gpa, function, null, "jsn_throw_const_assignment", &.{ first, first + 1 });
        },
        .const_binding, .class_name, .import_binding => {
            const first = try load_bytes_arguments(gpa, function, record.name);
            try call(gpa, function, null, "jsn_throw_const_assignment", &.{ first, first + 1 });
        },
        else => try store_place(gpa, function, place_value, source),
    }
    release_slots(function, mark);
}

test {
    _ = @import("lower-context.test.zig");
}

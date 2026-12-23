//
// Decides which import aliases, `import a = A.B;`, and which import declarations the TypeScript
// compiler leaves out of the JavaScript it emits, because nothing reads them as a value. The
// TypeScript compiler marks an alias referenced when an expression names it, and emits an alias
// only when it is referenced, when it is exported and stands for a value, or when it stands for a
// value at the top level of a file that is no module. It leaves out an import binding nothing
// reads as a value too.
//
// The parser tells this file of each alias, import binding and type-only name as it reads them,
// and of each identifier it reads as a reference. A reference is resolved to the innermost
// declaration of its name at the moment it is read, through the scopes ts-parse-scopes.zig keeps;
// a name no scope declares yet is kept until the module ends and resolved against the module's
// names then. finish_elision runs once the module is read: it turns each alias the compiler would
// leave out into an empty statement, and returns the import declarations none of whose bindings
// is read as a value, which the compiler leaves out only when the module they name does not
// exist, as node fails on such an import where the TypeScript compiler's JavaScript runs. It is
// part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_scopes = @import("ts-parse-scopes.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");
const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;

//
// A name kept in ElisionState.name_bytes, as where it starts and how long it is, because the
// tree's strings can move as they grow.
//
pub const KeptName = struct {
    //
    // Where the name starts in ElisionState.name_bytes.
    //
    offset: u32,

    //
    // How many bytes the name has.
    //
    length: u32,
};

//
// What the name of a reference resolved to.
//
pub const Resolution = union(enum) {
    //
    // The import alias of this index in ElisionState.aliases.
    //
    alias: u32,

    //
    // The import binding of this index in ElisionState.import_bindings.
    //
    import_binding: u32,

    //
    // A declaration that is neither, such as a variable, a function or a class.
    //
    other,

    //
    // No scope declares the name now.
    //
    unresolved,
};

//
// One import alias the parser read.
//
pub const AliasRecord = struct {
    //
    // The name the alias declares.
    //
    name: KeptName,

    //
    // The depth of the scope that holds the alias, 0 for the module scope.
    //
    depth: u32,

    //
    // Whether the scope that holds the alias is still open, so a reference can name it.
    //
    is_live: bool = true,

    //
    // The statement TypeScript emits for the alias, which finish_elision empties when the
    // compiler leaves the alias out, or null until set_alias_statement gives it.
    //
    statement: ?NodeIndex = null,

    //
    // Whether the alias is exported, `export import a = A.B;`.
    //
    is_exported: bool,

    //
    // Whether a reference read as a value names the alias, directly or through another alias
    // that names it.
    //
    is_referenced: bool = false,

    //
    // What the first name of the alias's target resolved to, so marking the alias referenced
    // marks that alias or import binding too, as TypeScript's markAliasSymbolAsReferenced does.
    //
    target: Resolution,

    //
    // Whether the alias stands for a value, as far as one file shows: its target's first name
    // is no type-only declaration, such as an interface or a namespace of types alone. A name
    // nothing declares counts as a value, as TypeScript's isAliasResolvedToValue counts an
    // unknown symbol.
    //
    target_is_value: bool,
};

//
// One name an import declaration binds.
//
pub const ImportBinding = struct {
    //
    // The name it binds.
    //
    name: KeptName,

    //
    // Whether a reference read as a value names it.
    //
    is_referenced: bool = false,
};

//
// One import declaration with bindings that the parser read.
//
pub const ImportDeclarationRecord = struct {
    //
    // Its ImportDeclaration node.
    //
    node: NodeIndex,

    //
    // Where its module specifier is, the location the module request listener heard.
    //
    specifier_location: SourceLocation,

    //
    // The index of its first binding in ElisionState.import_bindings.
    //
    bindings_start: u32,

    //
    // The index after its last binding in ElisionState.import_bindings.
    //
    bindings_end: u32,
};

//
// A name a scope declares as a namespace of types alone, which an alias's target can name though
// no value of that name exists.
//
pub const TypeName = struct {
    //
    // The name.
    //
    name: KeptName,

    //
    // The depth of the scope that declares it.
    //
    depth: u32,

    //
    // Whether that scope is still open.
    //
    is_live: bool = true,
};

//
// An import declaration finish_elision found none of whose bindings is read as a value.
//
pub const ErasableImport = struct {
    //
    // Its ImportDeclaration node, which the compiler turns into an empty statement when it
    // leaves the import out.
    //
    node: NodeIndex,

    //
    // Where its module specifier is, which names the module request the compiler drops then.
    //
    specifier_location: SourceLocation,
};

//
// What this file keeps while the parser reads a module. The parser frees it with deinit.
//
pub const ElisionState = struct {
    //
    // Each import alias read so far, in source order.
    //
    aliases: std.ArrayList(AliasRecord) = .empty,

    //
    // Each name an import declaration binds, in source order.
    //
    import_bindings: std.ArrayList(ImportBinding) = .empty,

    //
    // Each import declaration with bindings, in source order.
    //
    import_declarations: std.ArrayList(ImportDeclarationRecord) = .empty,

    //
    // Each type-only name read so far.
    //
    type_names: std.ArrayList(TypeName) = .empty,

    //
    // The names of references no scope declared when they were read, resolved against the
    // module's names when it ends.
    //
    pending_references: std.ArrayList(KeptName) = .empty,

    //
    // The bytes of every KeptName.
    //
    name_bytes: std.ArrayList(u8) = .empty,

    //
    // While more than 0, references are not noted: the parser is reading an alias's target,
    // whose first name counts only once the alias is referenced.
    //
    suppressed: u32 = 0,

    //
    // Whether the module has an import or export declaration, which makes it a module in
    // TypeScript's eyes. An alias at the top level of a file that is no module is emitted when
    // it stands for a value, referenced or not.
    //
    has_module_syntax: bool = false,

    //
    // The erasable imports finish_elision returns, owned here.
    //
    erasable_imports: std.ArrayList(ErasableImport) = .empty,

    //
    // Frees every list.
    //
    pub fn deinit(state: *ElisionState, gpa: Allocator) void {
        state.aliases.deinit(gpa);
        state.import_bindings.deinit(gpa);
        state.import_declarations.deinit(gpa);
        state.type_names.deinit(gpa);
        state.pending_references.deinit(gpa);
        state.name_bytes.deinit(gpa);
        state.erasable_imports.deinit(gpa);
    }
};

//
// Copies `name` into the state's name bytes and returns where it is. Returns error.OutOfMemory
// past 4 GiB of names, which an offset cannot count.
//
pub fn keep_name(gpa: Allocator, state: *ElisionState, name: []const u8) ParseError!KeptName {
    assert(name.len > 0);
    const end = @as(u64, state.name_bytes.items.len) + name.len;
    _ = std.math.cast(u32, end) orelse return error.OutOfMemory;
    const offset: u32 = @intCast(state.name_bytes.items.len);
    try state.name_bytes.appendSlice(gpa, name);
    return .{ .offset = offset, .length = @intCast(name.len) };
}

//
// Returns the bytes of the kept name `name`, borrowed until the state's name bytes next grow.
//
pub fn kept_bytes(state: *const ElisionState, name: KeptName) []const u8 {
    assert(@as(u64, name.offset) + name.length <= state.name_bytes.items.len);
    return state.name_bytes.items[name.offset..][0..name.length];
}

//
// Resolves `name` to the innermost declaration of it the scopes hold now.
//
pub fn resolve_name(parser: *const Parser, name: []const u8) Resolution {
    assert(name.len > 0);
    const state = &parser.elision;

    const depth = parse_scopes.innermost_declaring_depth(parser, name);
    var flags: parse_scopes.NameFlags = undefined;
    if (depth > 0) {
        flags = parse_scopes.innermost_flags(parser, name).?;
    } else {
        flags = parse_scopes.module_flags(parser, name) orelse return .unresolved;
    }
    if (flags.is_alias) {
        var index = state.aliases.items.len;
        while (index > 0) {
            index -= 1;
            const alias = state.aliases.items[index];
            if (alias.is_live and alias.depth == depth and
                std.mem.eql(u8, kept_bytes(state, alias.name), name))
            {
                return .{ .alias = @intCast(index) };
            }
        }
        return .other;
    }
    if (depth == 0 and flags.is_import) {
        var index = state.import_bindings.items.len;
        while (index > 0) {
            index -= 1;
            const binding = state.import_bindings.items[index];
            if (std.mem.eql(u8, kept_bytes(state, binding.name), name)) {
                return .{ .import_binding = @intCast(index) };
            }
        }
    }
    return .other;
}

//
// Marks what `resolution` names as read as a value: an alias, with what its target names when
// the alias stands for a value, or an import binding.
//
pub fn mark_referenced(parser: *Parser, resolution: Resolution) void {
    const state = &parser.elision;
    var current = resolution;
    while (true) {
        switch (current) {
            .alias => |index| {
                const alias = &state.aliases.items[index];
                // TypeScript's markAliasReferenced marks an alias only when it stands for a value.
                if (alias.is_referenced or !alias.target_is_value) {
                    return;
                }
                alias.is_referenced = true;
                current = alias.target;
            },
            .import_binding => |index| {
                state.import_bindings.items[index].is_referenced = true;
                return;
            },
            .other, .unresolved => return,
        }
    }
}

//
// Notes that the parser read `name` as a reference to a value. It marks the alias or import
// binding the name resolves to now, or keeps the name for the end of the module when nothing
// declares it yet.
//
pub fn note_reference(gpa: Allocator, parser: *Parser, name: []const u8) ParseError!void {
    assert(name.len > 0);
    const state = &parser.elision;

    if (state.suppressed > 0) {
        return;
    }
    if (state.aliases.items.len == 0 and state.import_bindings.items.len == 0 and
        state.type_names.items.len == 0)
    {
        // Nothing that could be left out has been read yet, so only a later declaration could
        // matter.
        try state.pending_references.append(gpa, try keep_name(gpa, state, name));
        return;
    }
    const resolution = resolve_name(parser, name);
    if (resolution == .unresolved) {
        try state.pending_references.append(gpa, try keep_name(gpa, state, name));
        return;
    }
    mark_referenced(parser, resolution);
}

//
// Notes the import binding `name`, which the import declaration being read binds.
//
pub fn note_import_binding(gpa: Allocator, parser: *Parser, name: []const u8) ParseError!void {
    assert(name.len > 0);
    const state = &parser.elision;
    const kept = try keep_name(gpa, state, name);
    try state.import_bindings.append(gpa, .{ .name = kept });
}

//
// Notes the import declaration `node`, whose module specifier is at `specifier_location` and
// whose bindings are the import bindings noted since `bindings_start`.
//
pub fn note_import_declaration(
    gpa: Allocator,
    parser: *Parser,
    node: NodeIndex,
    specifier_location: SourceLocation,
    bindings_start: u32,
) ParseError!void {
    const state = &parser.elision;
    assert(bindings_start <= state.import_bindings.items.len);

    const bindings_end: u32 = @intCast(state.import_bindings.items.len);
    if (bindings_start == bindings_end) {
        return;
    }
    try state.import_declarations.append(gpa, .{
        .node = node,
        .specifier_location = specifier_location,
        .bindings_start = bindings_start,
        .bindings_end = bindings_end,
    });
}

//
// Notes the type-only name `name`, which the current scope declares.
//
pub fn note_type_name(gpa: Allocator, parser: *Parser, name: []const u8) ParseError!void {
    assert(name.len > 0);
    const state = &parser.elision;
    const kept = try keep_name(gpa, state, name);
    const depth: u32 = @intCast(parser.scope_state.scopes.items.len);
    try state.type_names.append(gpa, .{ .name = kept, .depth = depth });
}

//
// Returns the depth of the innermost open scope that declares `name` as a type alone, or null.
//
pub fn type_name_depth(state: *const ElisionState, name: []const u8) ?u32 {
    var found: ?u32 = null;
    for (state.type_names.items) |type_name| {
        if (!type_name.is_live or !std.mem.eql(u8, kept_bytes(state, type_name.name), name)) {
            continue;
        }
        if (found == null or type_name.depth > found.?) {
            found = type_name.depth;
        }
    }
    return found;
}

//
// Returns whether a target whose first name is `root`, resolved to `resolution`, and whose second
// name, if any, is `member`, stands for a value, as TypeScript's isAliasResolvedToValue finds it
// when it compiles one file: not when `root` is a namespace of types alone that no deeper scope
// declares as a value, nor when `root` is a namespace of this file and `member` none of the
// values it exports. An alias of one that stands for a value stands for one. Every other name
// counts as a value, an interface or a type alias too, which TypeScript's compiler resolves as
// an unknown symbol when it looks for a value.
//
pub fn is_value_target(
    parser: *const Parser,
    root: []const u8,
    resolution: Resolution,
    member: ?[]const u8,
) bool {
    assert(root.len > 0);
    const state = &parser.elision;

    const type_depth = type_name_depth(state, root);
    switch (resolution) {
        .alias => |index| return state.aliases.items[index].target_is_value,
        .import_binding => return true,
        .other => {
            const value_depth = parse_scopes.innermost_declaring_depth(parser, root);
            if (type_depth != null and type_depth.? > value_depth) {
                return false;
            }
            const name = member orelse return true;
            return parse_scopes.is_remembered_member_or_unknown(parser, value_depth, root, name);
        },
        .unresolved => return type_depth == null,
    }
}

//
// Starts reading an alias's target, whose references are not noted.
//
pub fn begin_alias_target(parser: *Parser) void {
    parser.elision.suppressed += 1;
}

//
// Ends what begin_alias_target started.
//
pub fn end_alias_target(parser: *Parser) void {
    assert(parser.elision.suppressed > 0);
    parser.elision.suppressed -= 1;
}

//
// Notes the alias `name`, which the current scope declares, whose target's first name is
// `root`, resolved before the alias's own name was declared, and whose second name, if any, is
// `member`. Returns its index. An exported alias
// that stands for a value is referenced at once, as TypeScript's checker marks it through
// markExportAsReferenced.
//
pub fn note_alias(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    root: []const u8,
    root_resolution: Resolution,
    member: ?[]const u8,
    is_exported: bool,
) ParseError!u32 {
    assert(name.len > 0);
    assert(root.len > 0);

    const target_is_value = is_value_target(parser, root, root_resolution, member);
    const state = &parser.elision;
    const kept = try keep_name(gpa, state, name);
    const index: u32 = @intCast(state.aliases.items.len);
    try state.aliases.append(gpa, .{
        .name = kept,
        .depth = @intCast(parser.scope_state.scopes.items.len),
        .is_exported = is_exported,
        .target = root_resolution,
        .target_is_value = target_is_value,
    });
    if (is_exported and target_is_value) {
        mark_referenced(parser, .{ .alias = index });
    }
    return index;
}

//
// Gives the alias of index `index` the statement TypeScript emits for it, which finish_elision
// empties when the alias is left out.
//
pub fn set_alias_statement(parser: *Parser, index: u32, statement: NodeIndex) void {
    assert(index < parser.elision.aliases.items.len);
    parser.elision.aliases.items[index].statement = statement;
}

//
// Ends the aliases and type-only names of the scope at `depth`, which ends, so no later
// reference resolves to them.
//
pub fn end_scope(parser: *Parser, depth: u32) void {
    assert(depth >= 1);
    const state = &parser.elision;
    for (state.aliases.items) |*alias| {
        if (alias.depth == depth) {
            alias.is_live = false;
        }
    }
    for (state.type_names.items) |*type_name| {
        if (type_name.depth == depth) {
            type_name.is_live = false;
        }
    }
}

//
// Returns whether the compiler emits the alias `alias`: when it is referenced, or exported or at
// the top level of a file that is no module and stands for a value, as TypeScript's
// shouldEmitImportEqualsDeclaration decides.
//
pub fn is_alias_emitted(state: *const ElisionState, alias: AliasRecord) bool {
    if (alias.is_referenced) {
        return true;
    }
    if (!alias.target_is_value) {
        return false;
    }
    return alias.is_exported or (alias.depth == 0 and !state.has_module_syntax);
}

//
// Finishes the module once it is read: resolves the references no scope declared when they were
// read against the module's names, empties the statement of each alias the compiler leaves out,
// and returns the import declarations none of whose bindings is read as a value, owned by the
// parser. The tree must still hold every item of the module.
//
pub fn finish_elision(gpa: Allocator, parser: *Parser) ParseError![]const ErasableImport {
    const state = &parser.elision;
    assert(parser.scope_state.scopes.items.len == 0);

    for (state.pending_references.items) |pending| {
        const name = kept_bytes(state, pending);
        mark_referenced(parser, resolve_name(parser, name));
    }
    state.pending_references.clearRetainingCapacity();
    for (state.aliases.items) |alias| {
        if (is_alias_emitted(state, alias)) {
            continue;
        }
        const statement = alias.statement orelse continue;
        assert(statement < parser.tree.nodes.items.len);
        parser_module.node_pointer(parser, statement).data = .empty_statement;
    }
    state.erasable_imports.clearRetainingCapacity();
    for (state.import_declarations.items) |declaration| {
        const bindings = state.import_bindings.items[declaration.bindings_start..declaration.bindings_end];
        var is_read = false;
        for (bindings) |binding| {
            is_read = is_read or binding.is_referenced;
        }
        if (is_read) {
            continue;
        }
        try state.erasable_imports.append(gpa, .{
            .node = declaration.node,
            .specifier_location = declaration.specifier_location,
        });
    }
    return state.erasable_imports.items;
}

test {
    _ = @import("ts-parse-elision.test.zig");
}

//
// Checks the early errors that depend on scopes while the parser reads the module: a name declared
// twice where the grammar forbids it, an export of a name the module does not declare and an export
// name used twice. The other parse files call it where a scope starts or ends and where a name is
// declared or exported. The names of the module scope stay until the parser is done, because the
// module streams one top-level item at a time and a later item can clash with an earlier one. The
// names of the scopes inside an item go once the item's last scope ends, so their memory stays at
// the size of the largest item. It is part of the TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const parse_elision = @import("ts-parse-elision.zig");
const parser_module = @import("ts-parser.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const StringReference = syntax_tree.StringReference;
const SourceLocation = @import("diagnostic.zig").SourceLocation;
const SyntaxError = @import("diagnostic.zig").SyntaxError;

//
// How a name is declared, which decides what it may share its scope with.
//
pub const BindingKind = enum {
    //
    // `var`, which belongs to the nearest function, static block or module scope, and clashes with
    // a lexical name in every scope it passes through on the way.
    //
    var_binding,

    //
    // `let`, `const`, a class declaration, or a name in the pattern of a catch clause's parameter.
    //
    lexical,

    //
    // A function declaration, lexical in a block and at the top of a module, var-like at the top of
    // a function body or a class static block.
    //
    function_declaration,

    //
    // A function parameter, declared in the function's scope before its body.
    //
    parameter,

    //
    // The parameter of a catch clause when it is a single name, which a `var` in the clause's
    // block may declare again. The names of a pattern parameter are `lexical` instead.
    //
    catch_parameter,

    //
    // An imported name.
    //
    import,

    //
    // The name of an import alias, `import a = A.B;`. TypeScript's checker reports a clash of an
    // alias with another declaration of its name, and its compiler leaves an alias nothing reads
    // out, so an alias clashes with nothing here.
    //
    alias,
};

//
// What kind of scope starts. The module scope is always there, below every other.
//
pub const ScopeKind = enum {
    //
    // The top level of the module.
    //
    module,

    //
    // A function's parameters and the top level of its body.
    //
    function,

    //
    // A block, a `switch`'s cases, or the head and body of a `for` statement.
    //
    block,

    //
    // A catch clause's parameter and the top level of its block.
    //
    catch_clause,

    //
    // A class static block.
    //
    static_block,
};

//
// How one name is declared in one scope, as a set of flags, because a name can be declared more
// than once in a scope when the grammar allows it, such as two `var`s.
//
pub const NameFlags = packed struct(u8) {
    //
    // Declared by `let`, `const`, a class, an import, a pattern catch parameter, or a function
    // declaration in a scope where functions are lexical.
    //
    is_lexical: bool,

    //
    // Declared by a function declaration at the top of a function body or static block.
    //
    is_function: bool,

    //
    // Declared by a `var` in this scope or one inside it that the `var` passes through.
    //
    is_var: bool,

    //
    // Declared as a parameter of the function.
    //
    is_parameter: bool,

    //
    // Declared as the single-name parameter of the catch clause.
    //
    is_catch_parameter: bool,

    //
    // Declared by an import alias, which clashes with nothing.
    //
    is_alias: bool,

    //
    // Declared by an import declaration, together with is_lexical.
    //
    is_import: bool,

    //
    // Unused bit, always zero.
    //
    padding: u1,
};

//
// The flags of a name with no declaration yet.
//
pub const no_flags: NameFlags = .{
    .is_lexical = false,
    .is_function = false,
    .is_var = false,
    .is_parameter = false,
    .is_catch_parameter = false,
    .is_alias = false,
    .is_import = false,
    .padding = 0,
};

//
// The value of ScopeEntry.next and of a name's head in ScopeState.item_names when there is no
// entry, because entry indexes count from 0.
//
pub const no_entry: u32 = std.math.maxInt(u32);

//
// A scope inside the module scope.
//
pub const Scope = struct {
    //
    // What kind of scope it is.
    //
    kind: ScopeKind,

    //
    // The length of ScopeState.item_entry_log when the scope started, so exit_scope finds the
    // entries made since.
    //
    log_start: u32,
};

//
// How one name is declared in one scope inside the module scope. The entries of a name form a
// chain from the innermost scope out, so a check walks only the scopes that declare that name.
//
pub const ScopeEntry = struct {
    //
    // The depth of the scope: 1 for a scope directly inside the module scope, and one more for
    // each scope inside that.
    //
    depth: u32,

    //
    // How the name is declared there.
    //
    flags: NameFlags,

    //
    // The name, as its offset in ScopeState.item_name_bytes.
    //
    name: u32,

    //
    // The entry of the same name in the next scope out that declares it, or no_entry.
    //
    next: u32,
};

//
// A name that `export { name }` exports from the module without `from`, which the module had not
// declared yet when the export was read, so check_module_end can check it at the end.
//
pub const PendingExport = struct {
    //
    // The name, as its offset in ScopeState.pending_export_bytes.
    //
    name: u32,

    //
    // Where the export names it, where the error points.
    //
    location: SourceLocation,
};

//
// Hashes and compares names kept in a list of bytes as a 4-byte length and the bytes, so a hash
// map can key them by their offset and the list can grow without moving the keys. Names may hold
// any byte, because an export name can be any string.
//
pub const NameContext = struct {
    //
    // The bytes the offsets point into.
    //
    bytes: *const std.ArrayList(u8),

    //
    // Returns whether two offsets are the same name. Each name is kept once, so the offsets are
    // equal exactly when the names are.
    //
    pub fn eql(context: NameContext, left: u32, right: u32) bool {
        assert(left < context.bytes.items.len);
        assert(right < context.bytes.items.len);
        return left == right;
    }

    //
    // Returns the hash of the name at `offset`.
    //
    pub fn hash(context: NameContext, offset: u32) u64 {
        return std.hash.Wyhash.hash(0, name_at(context.bytes, offset));
    }
};

//
// Looks up a name given as bytes in a hash map keyed by NameContext offsets.
//
pub const NameAdapter = struct {
    //
    // The bytes the offsets point into.
    //
    bytes: *const std.ArrayList(u8),

    //
    // Returns whether `name` is the name at `offset`.
    //
    pub fn eql(adapter: NameAdapter, name: []const u8, offset: u32) bool {
        return std.mem.eql(u8, name, name_at(adapter.bytes, offset));
    }

    //
    // Returns the hash of `name`, the same as NameContext.hash gives for the same name.
    //
    pub fn hash(adapter: NameAdapter, name: []const u8) u64 {
        assert(adapter.bytes.items.len <= std.math.maxInt(u32));
        return std.hash.Wyhash.hash(0, name);
    }
};

//
// A set of names keyed by their offset in a list of bytes.
//
pub const NameSet = std.HashMapUnmanaged(u32, void, NameContext, 80);

//
// The flags of each name in the module scope, keyed by its offset in a list of bytes.
//
pub const NameFlagsMap = std.HashMapUnmanaged(u32, NameFlags, NameContext, 80);

//
// The head of each name's chain of ScopeEntry, keyed by its offset in a list of bytes.
//
pub const NameChainMap = std.HashMapUnmanaged(u32, u32, NameContext, 80);

//
// What the scope checks keep while the parser reads the module. init_scope_state sets it up and
// deinit_scope_state frees it.
//
pub const ScopeState = struct {
    //
    // The scopes inside the module scope, outermost first.
    //
    scopes: std.ArrayList(Scope),

    //
    // How each name of the module scope is declared.
    //
    module_names: NameFlagsMap,

    //
    // The bytes of the keys of module_names.
    //
    module_name_bytes: std.ArrayList(u8),

    //
    // The first entry of each name declared in a scope inside the module scope in the current
    // item, emptied when the item's last scope ends.
    //
    item_names: NameChainMap,

    //
    // The bytes of the keys of item_names.
    //
    item_name_bytes: std.ArrayList(u8),

    //
    // The entries the chains of item_names link, in the order they were made.
    //
    item_entries: std.ArrayList(ScopeEntry),

    //
    // The indexes in item_entries of the entries of the open scopes, in the order they were made,
    // so exit_scope can unlink those of the scope that ends.
    //
    item_entry_log: std.ArrayList(u32),

    //
    // The names the module exports so far.
    //
    export_names: NameSet,

    //
    // The bytes of the keys of export_names.
    //
    export_name_bytes: std.ArrayList(u8),

    //
    // The names `export { name }` exports that the module had not declared yet when it was read.
    //
    pending_exports: std.ArrayList(PendingExport),

    //
    // The bytes of the names of pending_exports.
    //
    pending_export_bytes: std.ArrayList(u8),

    //
    // Whether the parser is in the declaration of `export var`, `export let`, `export const`,
    // `export function` or `export class`, so each name declared in the module scope is exported
    // too.
    //
    is_exporting: bool,

    //
    // The members each enum and namespace declaration has given its object so far, so a later
    // declaration of the same name in the same scope, which merges with it, can read them as
    // properties of the object. Ordered by depth, as an entry deeper than the scope being read is
    // dropped when its scope ends.
    //
    remembered_members: std.ArrayList(RememberedMember) = .empty,

    //
    // The namespaces whose bodies are being read, innermost last, each watching for a
    // declaration of its own name inside its body, which makes its object's parameter need
    // another name, as watch_namespace_name says.
    //
    namespace_watches: std.ArrayList(NamespaceWatch) = .empty,

    //
    // The bytes of the names of remembered_members.
    //
    remembered_bytes: std.ArrayList(u8) = .empty,

    //
    // The number of open scopes while the parser reads an exported variable or import alias in a
    // namespace's body, whose names declare goes on to declare in no scope at that depth: the
    // TypeScript compiler turns such a declaration into properties of the namespace's object,
    // `N.x = 1;`, which declare no variable, so a class or function of the same name in the body
    // does not clash with it. Null at any other time.
    //
    skips_declarations_at: ?usize = null,
};

//
// The kind of declaration that gives a RememberedMember.
//
pub const MemberOwnerKind = enum {
    enum_declaration,
    namespace_declaration,
};

//
// A member an enum or a namespace declaration gave its object, for remember_members.
//
pub const RememberedMember = struct {
    //
    // The depth of the scope that holds the declaration.
    //
    depth: u32,

    //
    // Whether an enum or a namespace declaration gave the member, as a namespace's body cannot
    // name an enum's members, nor an enum's initializers a namespace's exports.
    //
    owner_kind: MemberOwnerKind,

    //
    // Where the name of the enum or namespace starts in remembered_bytes.
    //
    owner_offset: u32,

    //
    // The length of that name.
    //
    owner_length: u32,

    //
    // Where the member's name starts in remembered_bytes.
    //
    member_offset: u32,

    //
    // The length of the member's name.
    //
    member_length: u32,
};

//
// Sets up `state` with only the module scope and no names.
//
pub fn init_scope_state(state: *ScopeState) void {
    state.* = .{
        .scopes = .empty,
        .module_names = .empty,
        .module_name_bytes = .empty,
        .item_names = .empty,
        .item_name_bytes = .empty,
        .item_entries = .empty,
        .item_entry_log = .empty,
        .export_names = .empty,
        .export_name_bytes = .empty,
        .pending_exports = .empty,
        .pending_export_bytes = .empty,
        .is_exporting = false,
    };
    assert(state.scopes.items.len == 0);
    assert(state.module_names.count() == 0);
}

//
// One namespace body watch_namespace_name watches.
//
pub const NamespaceWatch = struct {
    //
    // The namespace's name, owned by the parser's allocator.
    //
    name: []u8,

    //
    // How many scopes were open when its body's scope opened: a declaration made with at least
    // this many open is inside the body.
    //
    depth: usize,

    //
    // Whether the body declared the name.
    //
    is_declared: bool,
};

//
// Starts watching for a declaration of `name` in the body of the namespace whose scope was just
// opened. TypeScript names the parameter of a namespace's function after the namespace unless a
// scope inside its body declares that name as a value, and then it takes a new name, such as
// `N_1`, so the body's own `N` stays the body's. end_namespace_watch says whether one did.
//
pub fn watch_namespace_name(gpa: Allocator, parser: *Parser, name: []const u8) ParseError!void {
    assert(name.len > 0);
    const state = &parser.scope_state;
    const owned = try gpa.dupe(u8, name);
    errdefer gpa.free(owned);
    try state.namespace_watches.append(gpa, .{
        .name = owned,
        .depth = state.scopes.items.len,
        .is_declared = false,
    });
}

//
// Stops the innermost watch watch_namespace_name started and returns whether the body declared
// the name.
//
pub fn end_namespace_watch(gpa: Allocator, parser: *Parser) bool {
    const state = &parser.scope_state;
    assert(state.namespace_watches.items.len > 0);
    const watch = state.namespace_watches.pop().?;
    gpa.free(watch.name);
    return watch.is_declared;
}

//
// Marks each watched namespace body that holds the current scope and is named `name` as
// declaring its name, for declare.
//
pub fn note_namespace_name(parser: *Parser, name: []const u8) void {
    const state = &parser.scope_state;
    for (state.namespace_watches.items) |*watch| {
        if (state.scopes.items.len >= watch.depth and std.mem.eql(u8, watch.name, name)) {
            watch.is_declared = true;
        }
    }
}

//
// Frees the memory of `state`.
//
pub fn deinit_scope_state(gpa: Allocator, state: *ScopeState) void {
    assert(state.item_entry_log.items.len <= state.item_entries.items.len);

    state.scopes.deinit(gpa);
    state.module_names.deinit(gpa);
    state.module_name_bytes.deinit(gpa);
    state.item_names.deinit(gpa);
    state.item_name_bytes.deinit(gpa);
    state.item_entries.deinit(gpa);
    state.item_entry_log.deinit(gpa);
    state.export_names.deinit(gpa);
    state.export_name_bytes.deinit(gpa);
    state.pending_exports.deinit(gpa);
    state.pending_export_bytes.deinit(gpa);
    state.remembered_members.deinit(gpa);
    state.remembered_bytes.deinit(gpa);
    for (state.namespace_watches.items) |watch| {
        gpa.free(watch.name);
    }
    state.namespace_watches.deinit(gpa);
}

//
// Returns the name kept at `offset` of `bytes` as a 4-byte length and the bytes, borrowed from
// `bytes` until it next grows.
//
pub fn name_at(bytes: *const std.ArrayList(u8), offset: u32) []const u8 {
    assert(@as(u64, offset) + 4 <= bytes.items.len);

    const length = std.mem.readInt(u32, bytes.items[offset..][0..4], .little);
    const name = bytes.items[offset + 4 ..][0..length];
    assert(name.len == length);
    return name;
}

//
// Adds `name` to the end of `bytes` as a 4-byte length and the bytes and returns its offset, so a
// hash map can key it. Returns error.OutOfMemory past 4 GiB of names, which an offset cannot count.
//
pub fn add_name(gpa: Allocator, bytes: *std.ArrayList(u8), name: []const u8) Allocator.Error!u32 {
    const end = @as(u64, bytes.items.len) + 4 + name.len;
    _ = std.math.cast(u32, end) orelse return error.OutOfMemory;
    const offset: u32 = @intCast(bytes.items.len);
    const length: u32 = @intCast(name.len);
    try bytes.ensureUnusedCapacity(gpa, 4 + name.len);
    var length_bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &length_bytes, length, .little);
    bytes.appendSliceAssumeCapacity(&length_bytes);
    bytes.appendSliceAssumeCapacity(name);
    assert(std.mem.eql(u8, name_at(bytes, offset), name));
    return offset;
}

//
// Starts a scope of `kind` inside the current one. The module scope is always there, so `kind` is
// never `module`.
//
pub fn enter_scope(gpa: Allocator, parser: *Parser, kind: ScopeKind) ParseError!void {
    assert(kind != .module);

    const state = &parser.scope_state;
    const log_start: u32 = @intCast(state.item_entry_log.items.len);
    try state.scopes.append(gpa, .{
        .kind = kind,
        .log_start = log_start,
    });
    assert(state.scopes.items.len >= 1);
}

//
// Ends the innermost scope, which is not the module scope, and forgets its names. Once the last
// scope inside the module scope ends, it empties the names of the item, keeping their memory for
// the next.
//
pub fn exit_scope(gpa: Allocator, parser: *Parser) ParseError!void {
    _ = gpa;
    const state = &parser.scope_state;
    assert(state.scopes.items.len >= 1);

    const depth: u32 = @intCast(state.scopes.items.len);
    const scope = state.scopes.pop().?;
    forget_members(state, depth - 1);
    parse_elision.end_scope(parser, depth);
    const context: NameContext = .{
        .bytes = &state.item_name_bytes,
    };
    const log = state.item_entry_log.items;
    var kept: u32 = scope.log_start;
    for (log[scope.log_start..]) |entry_index| {
        const entry = state.item_entries.items[entry_index];
        if (entry.depth == depth) {
            //
            // No scope deeper than this one is open, so the entry is first in its chain.
            //
            const head = state.item_names.getPtrContext(entry.name, context).?;
            assert(head.* == entry_index);
            head.* = entry.next;
        } else {
            assert(entry.depth < depth);
            log[kept] = entry_index;
            kept += 1;
        }
    }
    state.item_entry_log.shrinkRetainingCapacity(kept);
    if (state.scopes.items.len == 0) {
        assert(state.item_entry_log.items.len == 0);
        state.item_names.clearRetainingCapacity();
        state.item_name_bytes.clearRetainingCapacity();
        state.item_entries.clearRetainingCapacity();
    }
}

//
// Returns the kind of the innermost scope.
//
pub fn current_scope_kind(parser: *const Parser) ScopeKind {
    const scopes = parser.scope_state.scopes.items;
    if (scopes.len == 0) {
        return .module;
    }
    const kind = scopes[scopes.len - 1].kind;
    assert(kind != .module);
    return kind;
}

//
// Declares `name`, found at `location`, as `kind` in the innermost scope, or in the scopes up to
// the nearest function, static block or module scope for a `var`, and reports a syntax error at
// `location` when the grammar forbids the name there twice. Inside the declaration of an exported
// `var`, `let`, `const`, function or class, a name declared in the module scope is exported too.
//
pub fn declare(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    kind: BindingKind,
    location: SourceLocation,
) ParseError!void {
    assert(name.len > 0);
    assert(location.line >= 1);

    // A `let` or `const` declaration cannot bind `let`, which non-strict code can otherwise use
    // as a name.
    if (kind == .lexical and std.mem.eql(u8, name, "let")) {
        return parser_module.fail(
            parser,
            location,
            "A `let` or `const` declaration cannot bind the name `let`.",
        );
    }
    const skipped_depth = parser.scope_state.skips_declarations_at;
    if (skipped_depth != null and skipped_depth.? == parser.scope_state.scopes.items.len) {
        note_namespace_name(parser, name);
        return;
    }
    if (kind == .var_binding) {
        try __declare_var(gpa, parser, name, location);
    } else {
        try __declare_in_current_scope(gpa, parser, name, kind, location);
    }
    note_namespace_name(parser, name);
    const state = &parser.scope_state;
    if (state.is_exporting and state.scopes.items.len == 0) {
        try add_export_name(gpa, parser, name, location);
    }
}

//
// Declares `name` as `kind`, anything but a `var`, in the innermost scope, for declare.
//
pub fn __declare_in_current_scope(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    kind: BindingKind,
    location: SourceLocation,
) ParseError!void {
    assert(kind != .var_binding);

    const scope_kind = current_scope_kind(parser);
    const depth: u32 = @intCast(parser.scope_state.scopes.items.len);
    const flags = try __declare_flags_pointer(gpa, parser, name, depth);
    // An alias clashes with nothing, so a name only an alias declares counts as undeclared.
    var others = flags.*;
    others.is_alias = false;
    const is_declared = @as(u8, @bitCast(others)) != 0;
    switch (kind) {
        .function_declaration => {
            if (scope_kind == .function or scope_kind == .static_block) {
                //
                // At the top of a function body or static block a function declaration is
                // var-like: it may share its name with a parameter, a `var` or another function.
                //
                if (flags.is_lexical) {
                    return parser_module.fail(
                        parser,
                        location,
                        "This name is already declared in this scope.",
                    );
                }
                flags.is_function = true;
            } else {
                if (is_declared) {
                    return parser_module.fail(
                        parser,
                        location,
                        "This name is already declared in this scope.",
                    );
                }
                flags.is_lexical = true;
            }
        },
        .parameter => {
            assert(scope_kind == .function);
            if (is_declared and parser.context.allows_duplicate_parameters) {
                if (parser.duplicate_parameter_location == null) {
                    parser.duplicate_parameter_location = location;
                }
                return;
            }
            if (is_declared) {
                return parser_module.fail(
                    parser,
                    location,
                    "A function cannot have two parameters of the same name.",
                );
            }
            flags.is_parameter = true;
        },
        .catch_parameter => {
            assert(scope_kind == .catch_clause);
            assert(!is_declared);
            flags.is_catch_parameter = true;
        },
        .alias => {
            flags.is_alias = true;
        },
        else => {
            assert(kind == .lexical or kind == .import);
            if (is_declared) {
                return parser_module.fail(
                    parser,
                    location,
                    "This name is already declared in this scope.",
                );
            }
            flags.is_lexical = true;
            if (kind == .import) {
                flags.is_import = true;
            }
        },
    }
}

//
// Declares `name` as a `var` in each scope from the innermost one out to the nearest function,
// static block or module scope, for declare. It clashes with a lexical name in any of them.
//
pub fn __declare_var(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    location: SourceLocation,
) ParseError!void {
    const scopes = parser.scope_state.scopes.items;
    var depth: u32 = @intCast(scopes.len);
    while (true) {
        const flags = try __declare_flags_pointer(gpa, parser, name, depth);
        if (flags.is_lexical) {
            return parser_module.fail(
                parser,
                location,
                "This name is already declared with `let`, `const`, `class`, `function` " ++
                    "or `import`.",
            );
        }
        flags.is_var = true;
        if (depth == 0) {
            return;
        }
        const kind = parser.scope_state.scopes.items[depth - 1].kind;
        if (kind == .function or kind == .static_block) {
            return;
        }
        depth -= 1;
    }
}

//
// Returns the flags of `name` in the scope at `depth`, 0 being the module scope, making them, with
// none set, when the scope has no declaration of the name yet. The pointer is valid until the next
// declaration.
//
pub fn __declare_flags_pointer(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    depth: u32,
) ParseError!*NameFlags {
    const state = &parser.scope_state;
    assert(depth <= state.scopes.items.len);

    if (depth == 0) {
        const result = try state.module_names.getOrPutContextAdapted(gpa, name, NameAdapter{
            .bytes = &state.module_name_bytes,
        }, NameContext{
            .bytes = &state.module_name_bytes,
        });
        if (!result.found_existing) {
            errdefer state.module_names.removeByPtr(result.key_ptr);
            result.key_ptr.* = try add_name(gpa, &state.module_name_bytes, name);
            result.value_ptr.* = no_flags;
        }
        return result.value_ptr;
    }
    const result = try state.item_names.getOrPutContextAdapted(gpa, name, NameAdapter{
        .bytes = &state.item_name_bytes,
    }, NameContext{
        .bytes = &state.item_name_bytes,
    });
    if (!result.found_existing) {
        errdefer state.item_names.removeByPtr(result.key_ptr);
        result.key_ptr.* = try add_name(gpa, &state.item_name_bytes, name);
        result.value_ptr.* = no_entry;
    }
    //
    // The chain runs from the deepest scope out, so the entry for `depth`, if there is one, comes
    // after every deeper one.
    //
    var previous: u32 = no_entry;
    var current = result.value_ptr.*;
    while (current != no_entry) {
        const entry = &state.item_entries.items[current];
        if (entry.depth == depth) {
            return &entry.flags;
        }
        if (entry.depth < depth) {
            break;
        }
        previous = current;
        current = entry.next;
    }
    const new_index = std.math.cast(u32, state.item_entries.items.len) orelse {
        return error.OutOfMemory;
    };
    try state.item_entries.ensureUnusedCapacity(gpa, 1);
    try state.item_entry_log.ensureUnusedCapacity(gpa, 1);
    state.item_entries.appendAssumeCapacity(.{
        .depth = depth,
        .flags = no_flags,
        .name = result.key_ptr.*,
        .next = current,
    });
    state.item_entry_log.appendAssumeCapacity(new_index);
    if (previous == no_entry) {
        result.value_ptr.* = new_index;
    } else {
        state.item_entries.items[previous].next = new_index;
    }
    return &state.item_entries.items[new_index].flags;
}

//
// Returns whether the module scope declares `name`, in any way.
//
pub fn is_module_name(parser: *const Parser, name: []const u8) bool {
    const state = &parser.scope_state;
    const flags = state.module_names.getAdapted(name, NameAdapter{
        .bytes = &state.module_name_bytes,
    }) orelse return false;
    assert(@as(u8, @bitCast(flags)) != 0);
    return true;
}

//
// Returns the depth of the innermost scope that declares `name` now, or 0, the module scope's
// depth, when only the module scope declares it or none does. A rule that records references uses
// it to tell a name a nested function or block declares from the one it rewrites.
//
pub fn innermost_declaring_depth(parser: *const Parser, name: []const u8) u32 {
    assert(name.len > 0);

    const state = &parser.scope_state;
    var current = state.item_names.getAdapted(name, NameAdapter{
        .bytes = &state.item_name_bytes,
    }) orelse return 0;
    while (current != no_entry) {
        const entry = &state.item_entries.items[current];
        assert(entry.depth >= 1);
        if (@as(u8, @bitCast(entry.flags)) != 0) {
            return entry.depth;
        }
        current = entry.next;
    }
    return 0;
}

//
// Returns the flags of `name` in the innermost scope inside the module scope that declares it
// now, or null when none does.
//
pub fn innermost_flags(parser: *const Parser, name: []const u8) ?NameFlags {
    assert(name.len > 0);

    const state = &parser.scope_state;
    var current = state.item_names.getAdapted(name, NameAdapter{
        .bytes = &state.item_name_bytes,
    }) orelse return null;
    while (current != no_entry) {
        const entry = &state.item_entries.items[current];
        if (@as(u8, @bitCast(entry.flags)) != 0) {
            return entry.flags;
        }
        current = entry.next;
    }
    return null;
}

//
// Returns the flags of `name` in the module scope, or null when the module scope does not
// declare it.
//
pub fn module_flags(parser: *const Parser, name: []const u8) ?NameFlags {
    const state = &parser.scope_state;
    return state.module_names.getAdapted(name, NameAdapter{
        .bytes = &state.module_name_bytes,
    });
}

//
// Remembers that the declaration of `owner_kind` of the current scope named `owner` gives its
// object each of `members`, so a later declaration of that kind that merges with it can read them
// with add_remembered_members. The names are copied, as the tree goes when the item ends.
//
pub fn remember_members(
    gpa: Allocator,
    parser: *Parser,
    owner_kind: MemberOwnerKind,
    owner: StringReference,
    members: []const StringReference,
) ParseError!void {
    assert(owner.length > 0);
    const state = &parser.scope_state;
    const count_before = state.remembered_members.items.len;

    const depth: u32 = @intCast(state.scopes.items.len);
    for (members) |member| {
        const owner_offset: u32 = @intCast(state.remembered_bytes.items.len);
        try state.remembered_bytes.appendSlice(gpa, syntax_tree.string_bytes(parser.tree, owner));
        const member_offset: u32 = @intCast(state.remembered_bytes.items.len);
        try state.remembered_bytes.appendSlice(gpa, syntax_tree.string_bytes(parser.tree, member));
        try state.remembered_members.append(gpa, .{
            .depth = depth,
            .owner_kind = owner_kind,
            .owner_offset = owner_offset,
            .owner_length = @intCast(owner.length),
            .member_offset = member_offset,
            .member_length = @intCast(member.length),
        });
    }
    assert(state.remembered_members.items.len == count_before + members.len);
}

//
// Appends to `names` each member that earlier declarations of `owner_kind` of the current scope
// named `owner` gave their object, as strings of the current tree.
//
pub fn add_remembered_members(
    gpa: Allocator,
    parser: *Parser,
    owner_kind: MemberOwnerKind,
    owner: StringReference,
    names: *std.ArrayList(StringReference),
) ParseError!void {
    assert(owner.length > 0);
    const state = &parser.scope_state;

    const depth: u32 = @intCast(state.scopes.items.len);
    // A copy, because add_string below can move the tree's strings and leave a slice of them
    // pointing at freed memory.
    const owner_bytes = try gpa.dupe(u8, syntax_tree.string_bytes(parser.tree, owner));
    defer gpa.free(owner_bytes);
    var index: usize = 0;
    while (index < state.remembered_members.items.len) : (index += 1) {
        const member = state.remembered_members.items[index];
        if (member.depth != depth or member.owner_kind != owner_kind) {
            continue;
        }
        const bytes = state.remembered_bytes.items;
        const owner_name = bytes[member.owner_offset..][0..member.owner_length];
        if (!std.mem.eql(u8, owner_name, owner_bytes)) {
            continue;
        }
        const member_name = bytes[member.member_offset..][0..member.member_length];
        const name = try syntax_tree.add_string(gpa, parser.tree, member_name);
        try names.append(gpa, name);
    }
    assert(index == state.remembered_members.items.len);
}

//
// Returns whether a namespace named `owner` that the scope at `depth` declares gave its object
// a member named `member`, or whether no namespace of that name remembered any member there, so
// nothing is known of its members. ts-parse-elision.zig asks it whether `owner.member` is a value.
//
pub fn is_remembered_member_or_unknown(
    parser: *const Parser,
    depth: u32,
    owner: []const u8,
    member: []const u8,
) bool {
    const state = &parser.scope_state;
    var is_known = false;
    for (state.remembered_members.items) |remembered| {
        if (remembered.depth != depth or remembered.owner_kind != .namespace_declaration) {
            continue;
        }
        const bytes = state.remembered_bytes.items;
        const owner_name = bytes[remembered.owner_offset..][0..remembered.owner_length];
        if (!std.mem.eql(u8, owner_name, owner)) {
            continue;
        }
        is_known = true;
        const member_name = bytes[remembered.member_offset..][0..remembered.member_length];
        if (std.mem.eql(u8, member_name, member)) {
            return true;
        }
    }
    return !is_known;
}

//
// Drops the remembered members of the scopes deeper than `depth`, which end, for exit_scope.
//
pub fn forget_members(state: *ScopeState, depth: u32) void {
    const members = &state.remembered_members;
    var kept = members.items.len;
    while (kept > 0 and members.items[kept - 1].depth > depth) {
        kept -= 1;
    }
    if (kept < members.items.len) {
        state.remembered_bytes.shrinkRetainingCapacity(members.items[kept].owner_offset);
    }
    members.shrinkRetainingCapacity(kept);
    assert(kept == 0 or members.items[kept - 1].depth <= depth);
}

//
// Returns whether the innermost scope already declares `name`, in any way, so an enum or a
// namespace of that name adds to what is there rather than declaring it again.
//
pub fn is_declared_in_current_scope(parser: *const Parser, name: []const u8) bool {
    assert(name.len > 0);

    const state = &parser.scope_state;
    const depth: u32 = @intCast(state.scopes.items.len);
    if (depth == 0) {
        return is_module_name(parser, name);
    }
    var current = state.item_names.getAdapted(name, NameAdapter{
        .bytes = &state.item_name_bytes,
    }) orelse return false;
    while (current != no_entry) {
        const entry = &state.item_entries.items[current];
        if (entry.depth == depth) {
            return @as(u8, @bitCast(entry.flags)) != 0;
        }
        if (entry.depth < depth) {
            return false;
        }
        current = entry.next;
    }
    return false;
}

//
// Adds `name`, found at `location`, to the names the module exports, and reports a syntax error
// there when the module already exports it, because each export name names one binding.
//
pub fn add_export_name(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    location: SourceLocation,
) ParseError!void {
    assert(location.line >= 1);

    const state = &parser.scope_state;
    const result = try state.export_names.getOrPutContextAdapted(gpa, name, NameAdapter{
        .bytes = &state.export_name_bytes,
    }, NameContext{
        .bytes = &state.export_name_bytes,
    });
    if (result.found_existing) {
        return parser_module.fail(parser, location, "The module already exports this name.");
    }
    errdefer state.export_names.removeByPtr(result.key_ptr);
    result.key_ptr.* = try add_name(gpa, &state.export_name_bytes, name);
    assert(state.export_names.count() >= 1);
}

//
// Notes that `export { name }`, at `location`, exports the module's own binding `name`, so
// check_module_end can report it when the module never declares it. A name the module already
// declares needs no note.
//
pub fn add_local_export(
    gpa: Allocator,
    parser: *Parser,
    name: []const u8,
    location: SourceLocation,
) ParseError!void {
    assert(location.line >= 1);

    if (is_module_name(parser, name)) {
        return;
    }
    const state = &parser.scope_state;
    try state.pending_exports.ensureUnusedCapacity(gpa, 1);
    const offset = try add_name(gpa, &state.pending_export_bytes, name);
    state.pending_exports.appendAssumeCapacity(.{
        .name = offset,
        .location = location,
    });
}

//
// Runs the checks that need the whole module, once the parser has reached its end: reports a
// syntax error at the first `export { name }` of a name the module never declares.
//
pub fn check_module_end(parser: *Parser) SyntaxError!void {
    const state = &parser.scope_state;
    assert(state.scopes.items.len == 0);

    for (state.pending_exports.items) |pending| {
        const name = name_at(&state.pending_export_bytes, pending.name);
        if (!is_module_name(parser, name)) {
            return parser_module.fail(
                parser,
                pending.location,
                "The module exports a name it never declares.",
            );
        }
    }
    state.pending_exports.clearRetainingCapacity();
    state.pending_export_bytes.clearRetainingCapacity();
}

test {
    _ = @import("ts-parse-scopes.test.zig");
}

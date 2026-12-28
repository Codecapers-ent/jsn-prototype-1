//
// Compiles a CommonJS module as an ES module, ahead of time, with no code made at run time. The
// compiler parses the module's source inside the function Node.js wraps every CommonJS module in,
// which checks its syntax and gives the tree this file reads two things from: the names the module
// exports, found the way Node.js's cjs-module-lexer finds them, so an ES module can import them by
// name, and the specifiers of its `require("...")` calls with a string literal, so the files they
// name are compiled in. It then writes the module's source again as an ES module that imports the
// CommonJS loader (node:internal/commonjs), runs the module's code inside that same function, and
// exports `module.exports` as its default export, as "module.exports" and under each name found.
// Each `require("...")` with a string literal turns into `import.require("...")`, the index of the
// module the specifier names, which the loader evaluates when the module calls `require`. See
// docs/module-formats.md.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const node_modules = @import("node-modules.zig");
const syntax_tree = @import("syntax-tree.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const SourceLocation = diagnostic_module.SourceLocation;
const Tree = syntax_tree.Tree;

//
// The specifier of the CommonJS loader every wrapped module imports. Only a wrapped module and
// the built-in modules can import it.
//
pub const loader_specifier = "node:internal/commonjs";

//
// The start of the source the compiler parses to check a CommonJS module and find its exports
// and requires: the function Node.js wraps every CommonJS module in. It is on the module's first
// line, so every line keeps its number.
//
pub const check_prefix = "(function (exports, require, module, __filename, __dirname) {";

//
// The end of the source the compiler parses to check a CommonJS module. It starts on a new line,
// so a line comment on the module's last line ends before it.
//
pub const check_suffix = "\n});\n";

//
// The start of the function the wrapped module hands the CommonJS loader, which holds the
// module's code and which the loader runs, and runs again when the code threw the last time the
// module was required.
//
pub const factory_prefix = "function (exports, require, module, __filename, __dirname) {";

//
// The start of the loader's import at the start of a wrapped CommonJS module.
//
pub const wrapper_import = "import __jsn_loader from ";

//
// The start of the loader's import at the start of an ES module with a require table.
//
pub const esm_require_import = "import { registerRequires as __jsn_register_requires, registerWorkers as __jsn_register_workers } from ";

//
// Returns whether a module specifier at `location`, in a module the compiler wrote source
// around, is the loader's in one of the two imports above, which start every such module. The
// module's own code comes later on the first line, so its specifiers never stand there.
//
pub fn is_loader_import(location: SourceLocation) bool {
    return location.line == 1 and
        (location.column == wrapper_import.len + 1 or location.column == esm_require_import.len + 1);
}

//
// What the compiler found in a CommonJS module's tree.
//
pub const Analysis = struct {
    //
    // The names the module exports, in the order found, each once, without "default" and
    // "module.exports", which every wrapped module exports anyway. Owned.
    //
    export_names: std.ArrayList([]u8),

    //
    // The specifier of each `require("...")` call with a string literal, in the order found, each
    // once. Owned.
    //
    require_specifiers: std.ArrayList([]u8),

    //
    // The specifier of each Worker the module starts with a filename the compiler can read,
    // as worker_specifiers finds them, in the order found, each once. Owned.
    //
    worker_specifiers: std.ArrayList([]u8),

    //
    // Where the module first names `import.meta`, which a CommonJS module may not, or null.
    //
    import_meta_location: ?SourceLocation,

    //
    // Nothing found yet.
    //
    pub const empty: Analysis = .{
        .export_names = .empty,
        .require_specifiers = .empty,
        .worker_specifiers = .empty,
        .import_meta_location = null,
    };
};

//
// Frees everything `analysis` owns.
//
pub fn free_analysis(gpa: Allocator, analysis: *Analysis) void {
    for (analysis.export_names.items) |name| {
        gpa.free(name);
    }
    analysis.export_names.deinit(gpa);
    for (analysis.require_specifiers.items) |specifier| {
        gpa.free(specifier);
    }
    analysis.require_specifiers.deinit(gpa);
    for (analysis.worker_specifiers.items) |specifier| {
        gpa.free(specifier);
    }
    analysis.worker_specifiers.deinit(gpa);
    analysis.* = undefined;
}

//
// Returns the source to parse to check the CommonJS module `source`: its text inside
// check_prefix and check_suffix, with a `#!` line at its start turned into a line comment.
// The caller owns the result.
//
pub fn check_source(gpa: Allocator, source: []const u8) Allocator.Error![]u8 {
    const result = try gpa.alloc(u8, check_prefix.len + source.len + check_suffix.len);
    @memcpy(result[0..check_prefix.len], check_prefix);
    __copy_body(result[check_prefix.len..][0..source.len], source);
    @memcpy(result[check_prefix.len + source.len ..], check_suffix);
    return result;
}

//
// Copies `source` into `destination`, turning a `#!` at its start into `//`, so the line stays a
// comment once the source is no longer at the start of a file.
//
pub fn __copy_body(destination: []u8, source: []const u8) void {
    assert(destination.len == source.len);

    @memcpy(destination, source);
    if (std.mem.startsWith(u8, source, "#!")) {
        destination[0] = '/';
        destination[1] = '/';
    }
}

//
// Returns the column a syntax error at `line` and `column` in the checked source has in the
// module itself: the first line holds check_prefix before the module's text.
//
pub fn module_column(line: u64, column: u64) u64 {
    assert(line >= 1);
    assert(column >= 1);

    if (line == 1 and column > check_prefix.len) {
        return column - check_prefix.len;
    }
    return column;
}

//
// Returns whether `tree` has syntax only an ES module may have: an import or export declaration,
// or `import.meta`. Node.js reads a `.js` file with no "type" in its package.json as an ES module
// when it has any of them.
//
pub fn has_module_syntax(tree: *const Tree) bool {
    for (tree.nodes.items) |node| {
        switch (node.data) {
            .import_declaration,
            .export_named_declaration,
            .export_default_declaration,
            .export_all_declaration,
            => return true,
            .meta_property => |meta| {
                if (__is_identifier(tree, meta.meta, "import")) {
                    return true;
                }
            },
            else => {},
        }
    }
    return false;
}

//
// Fills `analysis` from `tree`, the tree of a checked CommonJS module: its exports and the
// specifiers it requires. It reads every node in the tree in order.
//
pub fn analyse_tree(gpa: Allocator, tree: *const Tree, analysis: *Analysis) Allocator.Error!void {
    assert(analysis.export_names.items.len == 0);
    assert(analysis.require_specifiers.items.len == 0);

    for (tree.nodes.items) |node| {
        switch (node.data) {
            .assignment_expression => |assignment| {
                if (assignment.operator == .@"=") {
                    try __analyse_assignment(gpa, tree, assignment.left, assignment.right, analysis);
                }
            },
            .call_expression => |call| {
                try __analyse_call(gpa, tree, call, analysis);
            },
            .meta_property => |meta| {
                if (__is_identifier(tree, meta.meta, "import") and
                    analysis.import_meta_location == null)
                {
                    analysis.import_meta_location = node.location;
                }
            },
            else => {},
        }
    }
}

//
// Adds to `specifiers` the string literal of every `require("...")` call in `tree`, once each.
// An ES module that makes a require with node:module's createRequire finds at run time only the
// modules compiled into the program, so the compiler compiles in what these name.
//
pub fn required_specifiers(
    gpa: Allocator,
    tree: *const Tree,
    specifiers: *std.ArrayList([]u8),
) Allocator.Error!void {
    for (tree.nodes.items) |node| {
        if (node.data != .call_expression) {
            continue;
        }
        const call = node.data.call_expression;
        if (builtin_module_literal(tree, call)) |specifier| {
            try __add_unique(gpa, specifiers, specifier);
            continue;
        }
        if (__is_computed_module_call(tree, call)) {
            try __add_every_builtin_module(gpa, specifiers);
            continue;
        }
        if (!__is_identifier(tree, call.callee, "require")) {
            continue;
        }
        const arguments = syntax_tree.node_list_items(tree, call.arguments);
        if (arguments.len == 0) {
            continue;
        }
        const argument = syntax_tree.node_at(tree, arguments[0]);
        if (argument.data == .string_literal) {
            const specifier = syntax_tree.string_bytes(tree, argument.data.string_literal);
            try __add_unique(gpa, specifiers, specifier);
        }
    }
}

//
// Adds to `specifiers` the module each `new Worker(...)` in `tree` names with a filename the
// compiler can read, once each, as a require specifier: a string literal that starts with
// `./`, `../` or `/`, as node's Worker accepts a path, or `new URL("...", import.meta.url)`,
// whose literal is relative to the module, with `./` put before a bare name. A compiled
// program runs its workers from the modules compiled into it, so the compiler compiles in
// what these name, as it does for a `require("...")` call. docs/worker-threads.md explains.
//
pub fn worker_specifiers(
    gpa: Allocator,
    tree: *const Tree,
    specifiers: *std.ArrayList([]u8),
) Allocator.Error!void {
    for (tree.nodes.items) |node| {
        if (node.data != .new_expression) {
            continue;
        }
        const construction = node.data.new_expression;
        const callee = syntax_tree.node_at(tree, construction.callee);
        const is_worker = switch (callee.data) {
            .identifier => |text| std.mem.eql(u8, syntax_tree.string_bytes(tree, text), "Worker"),
            .member_expression => |member| if (__member_name(tree, member)) |name|
                std.mem.eql(u8, name, "Worker")
            else
                false,
            else => false,
        };
        if (!is_worker) {
            continue;
        }
        const arguments = syntax_tree.node_list_items(tree, construction.arguments);
        if (arguments.len == 0) {
            continue;
        }
        const first = syntax_tree.node_at(tree, arguments[0]);
        switch (first.data) {
            .string_literal => |literal| {
                const text = syntax_tree.string_bytes(tree, literal);
                if (__is_path_specifier(text)) {
                    try __add_unique(gpa, specifiers, text);
                }
            },
            .new_expression => |url| {
                const text = __module_url_literal(tree, url) orelse continue;
                if (__is_path_specifier(text)) {
                    try __add_unique(gpa, specifiers, text);
                } else if (text.len > 0 and std.mem.indexOfScalar(u8, text, ':') == null) {
                    const prefixed = try std.mem.concat(gpa, u8, &.{ "./", text });
                    defer gpa.free(prefixed);
                    try __add_unique(gpa, specifiers, prefixed);
                }
            },
            else => {},
        }
    }
}

//
// Returns whether `text` is a path a require resolves as a file: it starts with `./`, `../` or
// `/`.
//
pub fn __is_path_specifier(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "./") or std.mem.startsWith(u8, text, "../") or
        std.mem.startsWith(u8, text, "/");
}

//
// Returns the string literal of `new URL("...", import.meta.url)`, or null for any other
// construction.
//
pub fn __module_url_literal(tree: *const Tree, url: syntax_tree.New) ?[]const u8 {
    if (!__is_identifier(tree, url.callee, "URL")) {
        return null;
    }
    const arguments = syntax_tree.node_list_items(tree, url.arguments);
    if (arguments.len != 2) {
        return null;
    }
    const literal = syntax_tree.node_at(tree, arguments[0]);
    if (literal.data != .string_literal) {
        return null;
    }
    const base = syntax_tree.node_at(tree, arguments[1]);
    if (base.data != .member_expression) {
        return null;
    }
    const member = base.data.member_expression;
    const name = __member_name(tree, member) orelse return null;
    if (!std.mem.eql(u8, name, "url")) {
        return null;
    }
    const meta = syntax_tree.node_at(tree, member.object);
    if (meta.data != .meta_property or !__is_identifier(tree, meta.data.meta_property.meta, "import")) {
        return null;
    }
    return syntax_tree.string_bytes(tree, literal.data.string_literal);
}

//
// Adds to `specifiers` every built-in module jsn gives, each as `node:` and its name, once each:
// what `require(name)` and `getBuiltinModule(name)` with a name worked out as the program runs can
// load, as node's do, since jsn finds at run time only the modules compiled into the program.
//
pub fn __add_every_builtin_module(gpa: Allocator, specifiers: *std.ArrayList([]u8)) Allocator.Error!void {
    for (node_modules.modules, node_modules.paths) |node_module, path| {
        if (node_module.is_internal) continue;
        try __add_unique(gpa, specifiers, path);
    }
}

//
// Returns whether `call` is a `getBuiltinModule(...)` or `require(...)` call whose first argument
// is not a string literal, a name the program works out as it runs.
//
pub fn __is_computed_module_call(tree: *const Tree, call: syntax_tree.Call) bool {
    const arguments = syntax_tree.node_list_items(tree, call.arguments);
    if (arguments.len == 0) return false;
    if (syntax_tree.node_at(tree, arguments[0]).data == .string_literal) return false;
    if (__is_identifier(tree, call.callee, "require")) return true;
    const callee = syntax_tree.node_at(tree, call.callee);
    return switch (callee.data) {
        .identifier => |text| std.mem.eql(u8, syntax_tree.string_bytes(tree, text), "getBuiltinModule"),
        .member_expression => |member| if (__member_name(tree, member)) |name|
            std.mem.eql(u8, name, "getBuiltinModule")
        else
            false,
        else => false,
    };
}

//
// Returns the string literal of a `getBuiltinModule("...")` call, as `process.getBuiltinModule`
// or a `getBuiltinModule` imported from node:process, when it names a built-in module jsn gives,
// with or without the `node:` scheme, or null for any other call. process.getBuiltinModule finds
// at run time only the built-in modules compiled into the program, so the compiler compiles in
// what these name, as it does for a `require("...")` call; a literal that names a file or no
// module brings nothing in, since getBuiltinModule gives only built-in modules.
//
pub fn builtin_module_literal(tree: *const Tree, call: syntax_tree.Call) ?[]const u8 {
    const callee = syntax_tree.node_at(tree, call.callee);
    const is_named = switch (callee.data) {
        .identifier => |text| std.mem.eql(u8, syntax_tree.string_bytes(tree, text),
            "getBuiltinModule"),
        .member_expression => |member| if (__member_name(tree, member)) |name|
            std.mem.eql(u8, name, "getBuiltinModule")
        else
            false,
        else => false,
    };
    if (!is_named) {
        return null;
    }
    const arguments = syntax_tree.node_list_items(tree, call.arguments);
    if (arguments.len == 0) {
        return null;
    }
    const argument = syntax_tree.node_at(tree, arguments[0]);
    if (argument.data != .string_literal) {
        return null;
    }
    const specifier = syntax_tree.string_bytes(tree, argument.data.string_literal);
    if (node_modules.module_path(specifier) == null) {
        return null;
    }
    return specifier;
}

//
// Reads one `left = right` assignment: `exports.name = ...` and `module.exports.name = ...` export
// the name, and `module.exports = { ... }` exports the names of the object literal.
//
pub fn __analyse_assignment(
    gpa: Allocator,
    tree: *const Tree,
    left: NodeIndex,
    right: NodeIndex,
    analysis: *Analysis,
) Allocator.Error!void {
    const target = syntax_tree.node_at(tree, left);
    if (target.data != .member_expression) {
        return;
    }
    const member = target.data.member_expression;
    if (__is_exports_object(tree, member.object)) {
        if (__member_name(tree, member)) |name| {
            try __add_export(gpa, analysis, name);
        }
        return;
    }
    if (__is_module_exports(tree, left)) {
        const value = syntax_tree.node_at(tree, right);
        if (value.data == .object_expression) {
            try __analyse_object_literal(gpa, tree, value.data.object_expression, analysis);
        }
    }
}

//
// Reads the entries of the object literal of `module.exports = { ... }` as cjs-module-lexer
// does: `name` and `name: identifier` export the name and go on, `name: expression` and a method
// export the name and stop, `...identifier` is passed over, and any other entry stops.
//
pub fn __analyse_object_literal(
    gpa: Allocator,
    tree: *const Tree,
    entries: syntax_tree.NodeList,
    analysis: *Analysis,
) Allocator.Error!void {
    for (syntax_tree.node_list_items(tree, entries)) |entry| {
        const entry_node = syntax_tree.node_at(tree, entry);
        switch (entry_node.data) {
            .spread_element => |argument| {
                if (syntax_tree.node_at(tree, argument).data != .identifier) {
                    return;
                }
            },
            .property => |property| {
                if (property.is_computed or property.kind != .init) {
                    return;
                }
                const key = syntax_tree.node_at(tree, property.key);
                const name = switch (key.data) {
                    .identifier => |text| syntax_tree.string_bytes(tree, text),
                    .string_literal => |text| syntax_tree.string_bytes(tree, text),
                    else => return,
                };
                if (property.is_shorthand) {
                    try __add_export(gpa, analysis, name);
                    continue;
                }
                const value = syntax_tree.node_at(tree, property.value);
                switch (value.data) {
                    .identifier => {
                        try __add_export(gpa, analysis, name);
                        continue;
                    },
                    .member_expression, .call_expression, .function_expression => {
                        try __add_export(gpa, analysis, name);
                        return;
                    },
                    else => return,
                }
            },
            else => return,
        }
    }
}

//
// Reads one call: `require("...")` with a string literal records the specifier, and
// `Object.defineProperty(exports, "name", { ... })` exports the name when the descriptor has a
// `value`, or a getter that returns a name or a member of one.
//
pub fn __analyse_call(
    gpa: Allocator,
    tree: *const Tree,
    call: syntax_tree.Call,
    analysis: *Analysis,
) Allocator.Error!void {
    const arguments = syntax_tree.node_list_items(tree, call.arguments);
    if (builtin_module_literal(tree, call)) |specifier| {
        try __add_unique(gpa, &analysis.require_specifiers, specifier);
        return;
    }
    if (__is_computed_module_call(tree, call)) {
        try __add_every_builtin_module(gpa, &analysis.require_specifiers);
        return;
    }
    if (__is_identifier(tree, call.callee, "require")) {
        if (arguments.len >= 1) {
            const argument = syntax_tree.node_at(tree, arguments[0]);
            if (argument.data == .string_literal) {
                const specifier = syntax_tree.string_bytes(tree, argument.data.string_literal);
                try __add_unique(gpa, &analysis.require_specifiers, specifier);
            }
        }
        return;
    }
    const callee = syntax_tree.node_at(tree, call.callee);
    if (callee.data != .member_expression or arguments.len < 3) {
        return;
    }
    const member = callee.data.member_expression;
    const method = __member_name(tree, member) orelse return;
    if (!__is_identifier(tree, member.object, "Object") or
        !std.mem.eql(u8, method, "defineProperty"))
    {
        return;
    }
    if (!__is_exports_object(tree, arguments[0])) {
        return;
    }
    const key = syntax_tree.node_at(tree, arguments[1]);
    if (key.data != .string_literal) {
        return;
    }
    const descriptor = syntax_tree.node_at(tree, arguments[2]);
    if (descriptor.data != .object_expression) {
        return;
    }
    if (__descriptor_exports(tree, descriptor.data.object_expression)) {
        try __add_export(gpa, analysis, syntax_tree.string_bytes(tree, key.data.string_literal));
    }
}

//
// Returns whether the property descriptor with `entries` makes an export cjs-module-lexer finds:
// one with a `value`, or with a getter whose body returns a name or a member of one.
//
pub fn __descriptor_exports(tree: *const Tree, entries: syntax_tree.NodeList) bool {
    for (syntax_tree.node_list_items(tree, entries)) |entry| {
        const entry_node = syntax_tree.node_at(tree, entry);
        if (entry_node.data != .property) {
            continue;
        }
        const property = entry_node.data.property;
        if (property.is_computed) {
            continue;
        }
        if (__is_identifier(tree, property.key, "value")) {
            return true;
        }
        if (__is_identifier(tree, property.key, "get")) {
            return __getter_returns_name(tree, property.value);
        }
    }
    return false;
}

//
// Returns whether the function `getter` has a body of one `return` of a name or a member of one.
//
pub fn __getter_returns_name(tree: *const Tree, getter: NodeIndex) bool {
    const function_node = syntax_tree.node_at(tree, getter);
    if (function_node.data != .function_expression) {
        return false;
    }
    const body = syntax_tree.node_at(tree, function_node.data.function_expression.body);
    if (body.data != .block_statement) {
        return false;
    }
    const statements = syntax_tree.node_list_items(tree, body.data.block_statement);
    if (statements.len != 1) {
        return false;
    }
    const statement = syntax_tree.node_at(tree, statements[0]);
    if (statement.data != .return_statement) {
        return false;
    }
    const argument = statement.data.return_statement orelse return false;
    var value = syntax_tree.node_at(tree, argument);
    while (value.data == .member_expression) {
        const member = value.data.member_expression;
        if (member.is_computed) {
            return false;
        }
        value = syntax_tree.node_at(tree, member.object);
    }
    return value.data == .identifier;
}

//
// Returns whether `node` is `exports` or `module.exports`.
//
pub fn __is_exports_object(tree: *const Tree, node: NodeIndex) bool {
    return __is_identifier(tree, node, "exports") or __is_module_exports(tree, node);
}

//
// Returns whether `node` is `module.exports`.
//
pub fn __is_module_exports(tree: *const Tree, node: NodeIndex) bool {
    const member_node = syntax_tree.node_at(tree, node);
    if (member_node.data != .member_expression) {
        return false;
    }
    const member = member_node.data.member_expression;
    if (member.is_computed or !__is_identifier(tree, member.object, "module")) {
        return false;
    }
    return __is_identifier(tree, member.property, "exports");
}

//
// Returns the name a member expression reads: the name after the `.`, or the string literal in
// the brackets, or null for any other computed member.
//
pub fn __member_name(tree: *const Tree, member: syntax_tree.Member) ?[]const u8 {
    const property = syntax_tree.node_at(tree, member.property);
    if (!member.is_computed) {
        return switch (property.data) {
            .identifier => |text| syntax_tree.string_bytes(tree, text),
            else => null,
        };
    }
    return switch (property.data) {
        .string_literal => |text| syntax_tree.string_bytes(tree, text),
        else => null,
    };
}

//
// Returns whether `node` is the identifier `name`.
//
pub fn __is_identifier(tree: *const Tree, node: NodeIndex, name: []const u8) bool {
    const identifier = syntax_tree.node_at(tree, node);
    if (identifier.data != .identifier) {
        return false;
    }
    return std.mem.eql(u8, syntax_tree.string_bytes(tree, identifier.data.identifier), name);
}

//
// Adds `name` to the exports of `analysis`, unless it is "default" or "module.exports", which
// every wrapped module exports already.
//
pub fn __add_export(gpa: Allocator, analysis: *Analysis, name: []const u8) Allocator.Error!void {
    if (std.mem.eql(u8, name, "default") or std.mem.eql(u8, name, "module.exports")) {
        return;
    }
    try __add_unique(gpa, &analysis.export_names, name);
}

//
// Adds a copy of `text` to `list` unless it holds it already.
//
pub fn __add_unique(gpa: Allocator, list: *std.ArrayList([]u8), text: []const u8) Allocator.Error!void {
    for (list.items) |item| {
        if (std.mem.eql(u8, item, text)) {
            return;
        }
    }
    try list.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupe(u8, text);
    list.appendAssumeCapacity(copy);
}

//
// Returns the ES module the compiler compiles for the CommonJS module `source`, with what
// `analysis` found in it. Its first line holds the loader's setup and the start of the function,
// then the module's text, so every line of the module keeps its number. The caller owns it.
//
pub fn wrapper_source(
    gpa: Allocator,
    source: []const u8,
    analysis: *const Analysis,
) Allocator.Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    errdefer output.deinit();
    __write_wrapper(&output.writer, source, analysis) catch return error.OutOfMemory;
    return output.toOwnedSlice();
}

//
// Writes the wrapped module wrapper_source returns to `writer`.
//
pub fn __write_wrapper(
    writer: *std.Io.Writer,
    source: []const u8,
    analysis: *const Analysis,
) std.Io.Writer.Error!void {
    try __write_wrapper_head(writer, analysis);
    try __write_body(writer, source);
    try __write_wrapper_tail(writer, analysis);
}

//
// Returns the text the wrapped module of wrapper_source has before the module's own text, for a
// FramedReader, which streams the module's text from its file between this and wrapper_tail.
// The caller owns it.
//
pub fn wrapper_head(gpa: Allocator, analysis: *const Analysis) Allocator.Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    errdefer output.deinit();
    __write_wrapper_head(&output.writer, analysis) catch return error.OutOfMemory;
    return output.toOwnedSlice();
}

//
// Returns the text the wrapped module of wrapper_source has after the module's own text. The
// caller owns it.
//
pub fn wrapper_tail(gpa: Allocator, analysis: *const Analysis) Allocator.Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    errdefer output.deinit();
    __write_wrapper_tail(&output.writer, analysis) catch return error.OutOfMemory;
    return output.toOwnedSlice();
}

//
// Writes the loader's import, the require table and the start of the module's function.
//
pub fn __write_wrapper_head(writer: *std.Io.Writer, analysis: *const Analysis) std.Io.Writer.Error!void {
    try writer.writeAll(wrapper_import);
    try write_string_literal(writer, loader_specifier);
    if (analysis.worker_specifiers.items.len > 0) {
        try writer.writeAll("; __jsn_loader.registerWorkers(import.meta, ");
        try __write_worker_table(writer, analysis.worker_specifiers.items);
        try writer.writeAll(")");
    }
    try writer.writeAll("; const __jsn_module = __jsn_loader(import.meta, ");
    try __write_require_table(writer, analysis.require_specifiers.items);
    try writer.writeAll(", " ++ factory_prefix);
}

//
// Writes the end of the module's function and the module's exports.
//
pub fn __write_wrapper_tail(writer: *std.Io.Writer, analysis: *const Analysis) std.Io.Writer.Error!void {
    try writer.writeAll("\n});\n");
    try writer.writeAll("const __jsn_exports = __jsn_loader.finish(__jsn_module);\n");
    try writer.writeAll("export { __jsn_exports as default, __jsn_exports as \"module.exports\" };\n");
    for (analysis.export_names.items, 0..) |name, index| {
        try writer.print("const __jsn_export_{d} = __jsn_loader.named(__jsn_exports, ", .{index});
        try write_string_literal(writer, name);
        try writer.print("); export {{ __jsn_export_{d} as ", .{index});
        try write_string_literal(writer, name);
        try writer.writeAll(" };\n");
    }
}

//
// Returns the source the compiler compiles for the ES module `source`, which makes requires of
// `specifiers` with node:module's createRequire: on its first line, before its own text, it
// gives the CommonJS loader the module index of each specifier, resolved as a require, so a
// require made for this module's file finds them. Every line keeps its number. A `#!` line at
// its start becomes a line comment. The caller owns the result.
//
pub fn esm_require_source(
    gpa: Allocator,
    source: []const u8,
    specifiers: []const []u8,
    workers: []const []u8,
) Allocator.Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    errdefer output.deinit();
    __write_esm_require_source(&output.writer, source, specifiers, workers) catch return error.OutOfMemory;
    return output.toOwnedSlice();
}

//
// Writes the source esm_require_source returns to `writer`.
//
pub fn __write_esm_require_source(
    writer: *std.Io.Writer,
    source: []const u8,
    specifiers: []const []u8,
    workers: []const []u8,
) std.Io.Writer.Error!void {
    try __write_esm_require_head(writer, specifiers, workers);
    try __write_body(writer, source);
}

//
// Returns the text esm_require_source puts before the module's own text, for a FramedReader,
// which streams the module's text from its file after it. The caller owns it.
//
pub fn esm_require_head(
    gpa: Allocator,
    specifiers: []const []u8,
    workers: []const []u8,
) Allocator.Error![]u8 {
    var output: std.Io.Writer.Allocating = .init(gpa);
    errdefer output.deinit();
    __write_esm_require_head(&output.writer, specifiers, workers) catch return error.OutOfMemory;
    return output.toOwnedSlice();
}

//
// Writes the loader's import, the require table of an ES module and, when it starts
// workers, its worker table.
//
pub fn __write_esm_require_head(
    writer: *std.Io.Writer,
    specifiers: []const []u8,
    workers: []const []u8,
) std.Io.Writer.Error!void {
    try writer.writeAll(esm_require_import);
    try write_string_literal(writer, loader_specifier);
    try writer.writeAll("; __jsn_register_requires(import.meta, ");
    try __write_require_table(writer, specifiers);
    try writer.writeAll("); ");
    if (workers.len > 0) {
        try writer.writeAll("__jsn_register_workers(import.meta, ");
        try __write_worker_table(writer, workers);
        try writer.writeAll("); ");
    }
}

//
// Writes the worker table: an array holding each specifier and then the module index it
// names, resolved as a require, which the runtime's Worker looks the filename up in.
//
pub fn __write_worker_table(writer: *std.Io.Writer, workers: []const []u8) std.Io.Writer.Error!void {
    try writer.writeAll("[");
    for (workers, 0..) |specifier, position| {
        if (position > 0) {
            try writer.writeAll(", ");
        }
        try write_string_literal(writer, specifier);
        try writer.writeAll(", import.require(");
        try write_string_literal(writer, specifier);
        try writer.writeAll(")");
    }
    try writer.writeAll("]");
}

//
// Writes the function that gives the module index of each of `specifiers`, and -2 for any other
// specifier, which the loader then resolves when the require runs.
//
pub fn __write_require_table(writer: *std.Io.Writer, specifiers: []const []u8) std.Io.Writer.Error!void {
    try writer.writeAll("(__jsn_specifier) => {");
    if (specifiers.len > 0) {
        try writer.writeAll(" switch (__jsn_specifier) {");
        for (specifiers) |specifier| {
            try writer.writeAll(" case ");
            try write_string_literal(writer, specifier);
            try writer.writeAll(": return import.require(");
            try write_string_literal(writer, specifier);
            try writer.writeAll(");");
        }
        try writer.writeAll(" }");
    }
    try writer.writeAll(" return -2; }");
}

//
// Writes the module's own text, with a `#!` at its start turned into `//`, since the line is no
// longer at the start of the file.
//
pub fn __write_body(writer: *std.Io.Writer, source: []const u8) std.Io.Writer.Error!void {
    if (std.mem.startsWith(u8, source, "#!")) {
        try writer.writeAll("//");
        try writer.writeAll(source[2..]);
    } else {
        try writer.writeAll(source);
    }
}

//
// Writes `text` as a JavaScript string literal in double quotes, escaping what a string literal
// cannot hold as is.
//
pub fn write_string_literal(writer: *std.Io.Writer, text: []const u8) std.Io.Writer.Error!void {
    try writer.writeByte('"');
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        const byte = text[index];
        switch (byte) {
            '"' => try writer.writeAll("\\\""),
            '\\' => try writer.writeAll("\\\\"),
            '\n' => try writer.writeAll("\\n"),
            '\r' => try writer.writeAll("\\r"),
            0...9, 11, 12, 14...0x1f, 0x7f => try writer.print("\\x{x:0>2}", .{byte}),
            0xe2 => {
                // U+2028 and U+2029 end a line, so they are escaped too.
                if (index + 2 < text.len and text[index + 1] == 0x80 and
                    (text[index + 2] == 0xa8 or text[index + 2] == 0xa9))
                {
                    try writer.print("\\u{s}", .{if (text[index + 2] == 0xa8) "2028" else "2029"});
                    index += 2;
                } else {
                    try writer.writeByte(byte);
                }
            },
            else => try writer.writeByte(byte),
        }
    }
    try writer.writeByte('"');
}

test {
    _ = @import("commonjs.test.zig");
}

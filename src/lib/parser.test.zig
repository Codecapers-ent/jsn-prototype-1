//
// Tests the parser: that it builds the right tree for good modules of both kinds, that it passes
// each import to the listener as soon as it is read, that each parse function reads the tokens
// its grammar rule names, and that each kind of bad module gives a Diagnostic at the right line
// and column. Each test reads its source through a ChunkedReader and the real tokenizer.
//

const std = @import("std");
const ast = @import("ast.zig");
const chunked_reader_module = @import("chunked-reader.zig");
const diagnostic_module = @import("diagnostic.zig");
const parser_module = @import("parser.zig");
const tokenizer_module = @import("tokenizer.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectError = std.testing.expectError;
const Allocator = std.mem.Allocator;
const ChunkedReader = chunked_reader_module.ChunkedReader;
const Diagnostic = diagnostic_module.Diagnostic;
const ImportListener = parser_module.ImportListener;
const ModuleKind = parser_module.ModuleKind;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;
const Tokenizer = tokenizer_module.Tokenizer;

//
// The example program from examples/hello.js.
//
const hello_source =
    \\function main() {
    \\  console.log("Hello, world!")
    \\}
    \\
    \\main()
    \\
;

//
// An entry module with an import before its function and another after the entry call, so the
// tests cover imports wherever they stand.
//
const imports_anywhere_source =
    "import { b } from \"./b.js\"\n" ++
    "function main() { console.log(\"a\") b() }\n" ++
    "main()\n" ++
    "import { c, d } from \"../c.js\"\n";

//
// A parser reading a source in memory, with the stream and tokenizer it reads through, so a test
// that calls a parse function directly can set one up in two lines.
//
const TestParser = struct {
    buffer: [4]u8,
    chunked_reader: ChunkedReader,
    tokenizer: Tokenizer,
    parser: Parser,
};

//
// Sets up `test_parser` to read `source` two bytes at a time, at its first token. The caller
// frees it with deinit_test_parser.
//
fn init_test_parser(gpa: Allocator, test_parser: *TestParser, source: []const u8) !void {
    chunked_reader_module.init_chunked_reader(
        &test_parser.chunked_reader,
        source,
        &test_parser.buffer,
        .{
            .chunk_size = 2,
        },
    );
    tokenizer_module.init_tokenizer(&test_parser.tokenizer, &test_parser.chunked_reader.interface);
    errdefer tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);

    var diagnostic: Diagnostic = undefined;
    test_parser.parser = .{
        .tokenizer = &test_parser.tokenizer,
        .current = try tokenizer_module.next_token(gpa, &test_parser.tokenizer, &diagnostic),
        .peeked = null,
    };
}

//
// Frees what init_test_parser set up.
//
fn deinit_test_parser(gpa: Allocator, test_parser: *TestParser) void {
    tokenizer_module.deinit_tokenizer(gpa, &test_parser.tokenizer);
}

//
// The location of every import the listener heard about, in order.
//
const RecordedImports = struct {
    locations: std.ArrayList(SourceLocation),
};

//
// Notes the location of `import` in the RecordedImports `context` points at, as the ImportListener
// of the tests.
//
fn record_import(
    context: *anyopaque,
    gpa: Allocator,
    import: *const ast.ImportDeclaration,
) Allocator.Error!void {
    const recorded_imports: *RecordedImports = @ptrCast(@alignCast(context));
    try recorded_imports.locations.append(gpa, import.module_path_location);
}

//
// Returns an ImportListener that notes each import in `recorded_imports`.
//
fn recording_listener(recorded_imports: *RecordedImports) ImportListener {
    return .{
        .context = recorded_imports,
        .on_import = record_import,
    };
}

//
// An ImportListener that runs out of memory on every import.
//
fn failing_import(
    context: *anyopaque,
    gpa: Allocator,
    import: *const ast.ImportDeclaration,
) Allocator.Error!void {
    _ = context;
    _ = gpa;
    _ = import;
    return error.OutOfMemory;
}

//
// What parse_source found: the Module on success, or the Diagnostic on a syntax error.
//
const ParseResult = union(enum) {
    module: ast.Module,
    syntax_error: Diagnostic,
};

//
// Parses `source` as a module of kind `module_kind` with `gpa`, reading it three bytes at a time,
// and notes each import in `recorded_imports`. The caller frees a returned Module with
// ast.free_module.
//
fn parse_source(
    gpa: Allocator,
    source: []const u8,
    module_kind: ModuleKind,
    recorded_imports: *RecordedImports,
) (Allocator.Error || error{ReadFailed})!ParseResult {
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, source, &buffer, .{
        .chunk_size = 3,
    });
    var tokenizer: Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, &chunked_reader.interface);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var diagnostic: Diagnostic = undefined;
    const module = parser_module.parse(
        gpa,
        &tokenizer,
        module_kind,
        &diagnostic,
        recording_listener(recorded_imports),
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ReadFailed => return error.ReadFailed,
        error.InvalidSyntax => return .{
            .syntax_error = diagnostic,
        },
    };
    return .{
        .module = module,
    };
}

//
// Parses `source` as a module of kind `module_kind`, expecting a module, which the caller frees
// with ast.free_module.
//
fn expect_module(
    source: []const u8,
    module_kind: ModuleKind,
    recorded_imports: *RecordedImports,
) !ast.Module {
    const result = try parse_source(std.testing.allocator, source, module_kind, recorded_imports);
    switch (result) {
        .module => |module| {
            return module;
        },
        .syntax_error => {
            return error.TestExpectedModule;
        },
    }
}

//
// Parses `source` as a module of kind `module_kind`, expecting a syntax error, and checks it
// points at `expected_line` and `expected_column` with `expected_message`.
//
fn expect_syntax_error(
    source: []const u8,
    module_kind: ModuleKind,
    expected_line: u64,
    expected_column: u64,
    expected_message: []const u8,
) !void {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const result = try parse_source(gpa, source, module_kind, &recorded_imports);
    switch (result) {
        .module => |module| {
            ast.free_module(gpa, &module);
            return error.TestExpectedSyntaxError;
        },
        .syntax_error => |diagnostic| {
            try expectEqual(expected_line, diagnostic.location.line);
            try expectEqual(expected_column, diagnostic.location.column);
            try expectEqualStrings(expected_message, diagnostic.message);
        },
    }
}

//
// Checks parse builds the tree of the example program as an entry module, with the line and
// column of each name.
//
test "parse builds the example program" {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const module = try expect_module(hello_source, .entry, &recorded_imports);
    defer ast.free_module(gpa, &module);

    try expectEqual(0, module.imports.len);
    try expectEqual(1, module.functions.len);
    try expectEqualStrings("main", module.functions[0].name);
    try expectEqual(1, module.functions[0].location.line);
    try expectEqual(10, module.functions[0].location.column);
    try expect(!module.functions[0].is_exported);
    try expectEqual(1, module.functions[0].body.len);
    const log_call = module.functions[0].body[0].log_call;
    try expectEqualStrings("Hello, world!", log_call.message);
    try expectEqual(2, log_call.location.line);
    try expectEqual(3, log_call.location.column);
    try expectEqualStrings("main", module.entry_call.?.function_name);
    try expectEqual(5, module.entry_call.?.location.line);
    try expectEqual(1, module.entry_call.?.location.column);
    try expectEqual(0, recorded_imports.locations.items.len);
}

//
// Checks parse collects the imports before the functions and after the entry call into one list
// in source order, passes each to the listener, and keeps log calls and function calls in the
// body in order.
//
test "parse collects imports wherever they stand" {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const module = try expect_module(imports_anywhere_source, .entry, &recorded_imports);
    defer ast.free_module(gpa, &module);

    try expectEqual(2, module.imports.len);
    try expectEqual(1, module.imports[0].names.len);
    try expectEqualStrings("b", module.imports[0].names[0].name);
    try expectEqual(10, module.imports[0].names[0].location.column);
    try expectEqualStrings("./b.js", module.imports[0].module_path);
    try expectEqual(1, module.imports[0].module_path_location.line);
    try expectEqual(19, module.imports[0].module_path_location.column);
    try expectEqual(2, module.imports[1].names.len);
    try expectEqualStrings("c", module.imports[1].names[0].name);
    try expectEqualStrings("d", module.imports[1].names[1].name);
    try expectEqual(4, module.imports[1].names[1].location.line);
    try expectEqual(13, module.imports[1].names[1].location.column);
    try expectEqualStrings("../c.js", module.imports[1].module_path);
    try expectEqual(4, module.imports[1].module_path_location.line);
    try expectEqual(22, module.imports[1].module_path_location.column);

    try expectEqual(1, module.functions.len);
    const body = module.functions[0].body;
    try expectEqual(2, body.len);
    try expectEqualStrings("a", body[0].log_call.message);
    try expectEqualStrings("b", body[1].function_call.function_name);
    try expectEqual(2, body[1].function_call.location.line);
    try expectEqual(36, body[1].function_call.location.column);
    try expectEqualStrings("main", module.entry_call.?.function_name);

    try expectEqual(2, recorded_imports.locations.items.len);
    try expectEqual(1, recorded_imports.locations.items[0].line);
    try expectEqual(4, recorded_imports.locations.items[1].line);
}

//
// Checks parse reads an imported module, which has no entry call, and an empty imported module.
//
test "parse builds an imported module" {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const source = "import { a } from \"./a.js\"\nexport function f() { a() }";
    const module = try expect_module(source, .imported, &recorded_imports);
    defer ast.free_module(gpa, &module);

    try expectEqual(1, module.imports.len);
    try expectEqual(1, module.functions.len);
    try expectEqualStrings("f", module.functions[0].name);
    try expectEqual(2, module.functions[0].location.line);
    try expectEqual(17, module.functions[0].location.column);
    try expect(module.functions[0].is_exported);
    try expectEqualStrings("a", module.functions[0].body[0].function_call.function_name);
    try expectEqual(null, module.entry_call);

    const empty_module = try expect_module("", .imported, &recorded_imports);
    defer ast.free_module(gpa, &empty_module);
    try expectEqual(0, empty_module.imports.len);
    try expectEqual(0, empty_module.functions.len);
    try expectEqual(null, empty_module.entry_call);
}

//
// Checks parse accepts an entry module that is only the entry call, as the grammar allows.
//
test "parse reads an entry module with no items" {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const module = try expect_module("start()", .entry, &recorded_imports);
    defer ast.free_module(gpa, &module);
    try expectEqual(0, module.imports.len);
    try expectEqual(0, module.functions.len);
    try expectEqualStrings("start", module.entry_call.?.function_name);
}

//
// Checks parse reports an entry module with no entry call, and tokens other than imports after
// the entry call.
//
test "parse reports what is wrong around the entry call" {
    try expect_syntax_error(
        "function f() {}",
        .entry,
        1,
        16,
        "Expected an import, a function or the call that starts the program.",
    );
    try expect_syntax_error(
        "",
        .entry,
        1,
        1,
        "Expected an import, a function or the call that starts the program.",
    );
    try expect_syntax_error(
        "function f() {} f() f()",
        .entry,
        1,
        21,
        "Expected an import or the end of the file after the call that starts the program.",
    );
    try expect_syntax_error(
        "f()\nfunction g() {}",
        .entry,
        2,
        1,
        "Expected an import or the end of the file after the call that starts the program.",
    );
}

//
// Checks parse reports a call outside a function in an imported module.
//
test "parse reports a call outside a function in an imported module" {
    try expect_syntax_error(
        "export function f() {} f()",
        .imported,
        1,
        24,
        "Expected an import or a function. Only the entry module has a call outside a function.",
    );
}

//
// Checks parse frees the imports, functions and entry call it built when a later token is wrong.
// The testing allocator fails the test on a leak.
//
test "parse frees what it built when the module ends badly" {
    try expect_syntax_error(
        "import { a } from \"./a.js\" function f() { console.log(\"a\") } g(",
        .entry,
        1,
        64,
        "Expected ')'. The call passes no arguments.",
    );
    try expect_syntax_error(
        "function f() {} f() import { a } from a",
        .entry,
        1,
        39,
        "Expected the module path as a string literal after 'from'.",
    );
}

//
// Checks parse passes on every import before a syntax error, even when the error is in the very
// next token, and none after it.
//
test "parse passes on the imports before a syntax error" {
    const gpa = std.testing.allocator;
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const source = "import { a } from \"./a.js\"@ import { b } from \"./b.js\"";
    const result = try parse_source(gpa, source, .imported, &recorded_imports);
    try expectEqual(27, result.syntax_error.location.column);
    try expectEqualStrings(
        "This character starts no token of the language.",
        result.syntax_error.message,
    );
    try expectEqual(1, recorded_imports.locations.items.len);
    try expectEqual(19, recorded_imports.locations.items[0].column);
}

//
// Checks parse reports the first error in the file when a token that starts nothing comes after a
// token the grammar does not allow, because it reads no further than the token it rejects.
//
test "parse reports the error that comes first in the file" {
    try expect_syntax_error(
        "function f x @",
        .imported,
        1,
        12,
        "Expected '(' after the function name.",
    );
}

//
// Checks parse returns error.ReadFailed when the stream fails, and frees what it built.
//
test "parse reports a stream that fails" {
    const gpa = std.testing.allocator;
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(&chunked_reader, hello_source, &buffer, .{
        .chunk_size = 3,
        .failure_position = 30,
    });
    var tokenizer: Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, &chunked_reader.interface);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    var diagnostic: Diagnostic = undefined;
    try expectError(error.ReadFailed, parser_module.parse(
        gpa,
        &tokenizer,
        .entry,
        &diagnostic,
        recording_listener(&recorded_imports),
    ));
}

//
// Checks parse passes on the error of an import listener that runs out of memory, and frees what
// it built.
//
test "parse passes on an error of the import listener" {
    const gpa = std.testing.allocator;
    var buffer: [4]u8 = undefined;
    var chunked_reader: ChunkedReader = undefined;
    chunked_reader_module.init_chunked_reader(
        &chunked_reader,
        imports_anywhere_source,
        &buffer,
        .{
            .chunk_size = 3,
        },
    );
    var tokenizer: Tokenizer = undefined;
    tokenizer_module.init_tokenizer(&tokenizer, &chunked_reader.interface);
    defer tokenizer_module.deinit_tokenizer(gpa, &tokenizer);

    var context: u8 = 0;
    var diagnostic: Diagnostic = undefined;
    try expectError(error.OutOfMemory, parser_module.parse(gpa, &tokenizer, .entry, &diagnostic, .{
        .context = &context,
        .on_import = failing_import,
    }));
}

//
// Parses the module with imports anywhere with `gpa`, freeing what it returns.
//
fn parse_example(gpa: Allocator) !void {
    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);

    const result = try parse_source(gpa, imports_anywhere_source, .entry, &recorded_imports);
    ast.free_module(gpa, &result.module);
}

//
// Checks parse leaks no memory when any of its allocations fails.
//
test "parse frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_example, .{});
}

//
// Checks __parse_module_item parses an import and a function onto their lists, then returns false
// without reading a token that starts neither.
//
test "__parse_module_item parses imports and functions until neither is next" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import {a} from \"./a.js\" export function f() {} x");
    defer deinit_test_parser(gpa, &test_parser);

    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);
    var diagnostic: Diagnostic = undefined;
    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    defer {
        for (imports.items) |*import| {
            ast.free_import_declaration(gpa, import);
        }
        imports.deinit(gpa);
    }
    var functions: std.ArrayList(ast.FunctionDeclaration) = .empty;
    defer {
        for (functions.items) |*function| {
            ast.free_function_declaration(gpa, function);
        }
        functions.deinit(gpa);
    }

    const parser = &test_parser.parser;
    const listener = recording_listener(&recorded_imports);
    try expect(try parser_module.__parse_module_item(
        gpa,
        parser,
        &imports,
        &functions,
        &diagnostic,
        listener,
    ));
    try expectEqual(1, imports.items.len);
    try expectEqual(1, recorded_imports.locations.items.len);
    try expectEqual(.keyword_export, parser.current.kind);

    try expect(try parser_module.__parse_module_item(
        gpa,
        parser,
        &imports,
        &functions,
        &diagnostic,
        listener,
    ));
    try expectEqual(1, functions.items.len);
    try expect(functions.items[0].is_exported);
    try expectEqualStrings("x", parser.current.text);

    try expect(!try parser_module.__parse_module_item(
        gpa,
        parser,
        &imports,
        &functions,
        &diagnostic,
        listener,
    ));
    try expectEqualStrings("x", parser.current.text);
}

//
// Checks __parse_import_declaration_append parses the import, appends it to the list, passes it
// to the listener and reads the token after it.
//
test "__parse_import_declaration_append appends the import" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import { a, b } from \"./a.js\" next");
    defer deinit_test_parser(gpa, &test_parser);

    var recorded_imports: RecordedImports = .{
        .locations = .empty,
    };
    defer recorded_imports.locations.deinit(gpa);
    var diagnostic: Diagnostic = undefined;
    var imports: std.ArrayList(ast.ImportDeclaration) = .empty;
    defer {
        for (imports.items) |*import| {
            ast.free_import_declaration(gpa, import);
        }
        imports.deinit(gpa);
    }

    try parser_module.__parse_import_declaration_append(
        gpa,
        &test_parser.parser,
        &imports,
        &diagnostic,
        recording_listener(&recorded_imports),
    );
    try expectEqual(1, imports.items.len);
    try expectEqual(2, imports.items[0].names.len);
    try expectEqualStrings("./a.js", imports.items[0].module_path);
    try expectEqual(1, recorded_imports.locations.items.len);
    try expectEqual(22, recorded_imports.locations.items[0].column);
    try expectEqualStrings("next", test_parser.parser.current.text);
}

//
// Checks __parse_import_declaration reads every name and the path with their locations, and stops
// with the path as the current token.
//
test "__parse_import_declaration reads the names and the path" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import { a, b , c } from \"../x/y.js\"");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const import = try parser_module.__parse_import_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    );
    defer ast.free_import_declaration(gpa, &import);
    try expectEqual(3, import.names.len);
    try expectEqualStrings("a", import.names[0].name);
    try expectEqual(10, import.names[0].location.column);
    try expectEqualStrings("b", import.names[1].name);
    try expectEqual(13, import.names[1].location.column);
    try expectEqualStrings("c", import.names[2].name);
    try expectEqual(17, import.names[2].location.column);
    try expectEqualStrings("../x/y.js", import.module_path);
    try expectEqual(26, import.module_path_location.column);
    try expectEqual(.string_literal, test_parser.parser.current.kind);
}

//
// Checks __parse_import_declaration reports each token of the import that is wrong or missing,
// and a module path of the wrong form.
//
test "__parse_import_declaration reports each wrong token" {
    try expect_syntax_error(
        "import a from \"./a.js\"",
        .imported,
        1,
        8,
        "Expected '{' after 'import'. An import names the functions it imports in braces.",
    );
    try expect_syntax_error(
        "import {} from \"./a.js\"",
        .imported,
        1,
        9,
        "Expected the name of a function to import.",
    );
    try expect_syntax_error(
        "import { a, } from \"./a.js\"",
        .imported,
        1,
        13,
        "Expected the name of a function to import.",
    );
    try expect_syntax_error(
        "import { a b } from \"./a.js\"",
        .imported,
        1,
        12,
        "Expected ',' or '}' after the imported name.",
    );
    try expect_syntax_error(
        "import { a } \"./a.js\"",
        .imported,
        1,
        14,
        "Expected 'from' after the imported names.",
    );
    try expect_syntax_error(
        "import { a } form \"./a.js\"",
        .imported,
        1,
        14,
        "Expected 'from' after the imported names.",
    );
    try expect_syntax_error(
        "import { a } from a",
        .imported,
        1,
        19,
        "Expected the module path as a string literal after 'from'.",
    );
    try expect_syntax_error(
        "import { a } from \"a.js\"",
        .imported,
        1,
        19,
        "A module path starts with './' or '../' and ends with '.js'.",
    );
    try expect_syntax_error(
        "import { a } from \"./a.ts\"",
        .imported,
        1,
        19,
        "A module path starts with './' or '../' and ends with '.js'.",
    );
}

//
// Parses an import whose path is wrong with `gpa`, and passes on only error.OutOfMemory.
//
fn parse_bad_import(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import { a, b } from \"b.js\"");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const import = parser_module.__parse_import_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return,
    };
    ast.free_import_declaration(gpa, &import);
    return error.TestExpectedSyntaxError;
}

//
// Checks __parse_import_declaration leaks no memory when an allocation fails or the path is
// wrong.
//
test "__parse_import_declaration frees the names on every error" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_bad_import, .{});
}

//
// Parses a good import with `gpa`, so every allocation of __parse_import_declaration can fail.
//
fn parse_good_import(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "import { a, b } from \"./b.js\"");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const import = try parser_module.__parse_import_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    );
    ast.free_import_declaration(gpa, &import);
}

//
// Checks __parse_import_declaration leaks no memory when any allocation of a good import fails.
//
test "__parse_import_declaration frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parse_good_import, .{});
}

//
// Checks __parse_import_declaration_is_module_path accepts paths that start with `./` or `../`
// and end with `.js`, and nothing else.
//
test "__parse_import_declaration_is_module_path checks the start and the end" {
    try expect(parser_module.__parse_import_declaration_is_module_path("./a.js"));
    try expect(parser_module.__parse_import_declaration_is_module_path("../a.js"));
    try expect(parser_module.__parse_import_declaration_is_module_path("../../a/b.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("/a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path(".../a.js"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("./a"));
    try expect(!parser_module.__parse_import_declaration_is_module_path("./a.jsx"));
    try expect(!parser_module.__parse_import_declaration_is_module_path(""));
}

//
// Checks __parse_function_declaration reports each missing token of the declaration.
//
test "__parse_function_declaration reports each missing token" {
    try expect_syntax_error(
        "export f() {}",
        .imported,
        1,
        8,
        "Expected 'function'. Only a function can be exported.",
    );
    try expect_syntax_error(
        "function () {}",
        .imported,
        1,
        10,
        "Expected the function name after 'function'.",
    );
    try expect_syntax_error(
        "function f {}",
        .imported,
        1,
        12,
        "Expected '(' after the function name.",
    );
    try expect_syntax_error(
        "function f(x) {}",
        .imported,
        1,
        12,
        "Expected ')'. The function takes no parameters.",
    );
    try expect_syntax_error(
        "function f() f()",
        .imported,
        1,
        14,
        "Expected '{' to start the function body.",
    );
    try expect_syntax_error(
        "function f() {",
        .imported,
        1,
        15,
        "Expected 'console.log', a function call or '}'.",
    );
    try expect_syntax_error(
        "function f() { g() console.log(\"a\") h(",
        .imported,
        1,
        39,
        "Expected ')'. The call passes no arguments.",
    );
}

//
// Checks __parse_function_declaration reads `export`, the name and a body of both kinds of
// statement, and stops after the closing brace.
//
test "__parse_function_declaration reads the declaration" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "export function go() { console.log(\"x\") helper() } go()",
    );
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const function = try parser_module.__parse_function_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    );
    defer ast.free_function_declaration(gpa, &function);
    try expectEqualStrings("go", function.name);
    try expectEqual(17, function.location.column);
    try expect(function.is_exported);
    try expectEqual(2, function.body.len);
    try expectEqualStrings("x", function.body[0].log_call.message);
    try expectEqual(24, function.body[0].log_call.location.column);
    try expectEqualStrings("helper", function.body[1].function_call.function_name);
    try expectEqual(41, function.body[1].function_call.location.column);
    try expectEqualStrings("go", test_parser.parser.current.text);
}

//
// Checks __parse_function_declaration reads a declaration without `export` and an empty body.
//
test "__parse_function_declaration reads an empty private function" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "function idle() {}");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const function = try parser_module.__parse_function_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    );
    defer ast.free_function_declaration(gpa, &function);
    try expect(!function.is_exported);
    try expectEqual(0, function.body.len);
    try expectEqual(.end_of_file, test_parser.parser.current.kind);
}

//
// Parses a function with both kinds of statement with `gpa`.
//
fn parse_function_example(gpa: Allocator) !void {
    var test_parser: TestParser = undefined;
    try init_test_parser(
        gpa,
        &test_parser,
        "function go() { console.log(\"x\") helper() console.log(\"y\") }",
    );
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const function = try parser_module.__parse_function_declaration(
        gpa,
        &test_parser.parser,
        &diagnostic,
    );
    ast.free_function_declaration(gpa, &function);
}

//
// Checks __parse_function_declaration leaks no memory when any of its allocations fails.
//
test "__parse_function_declaration frees everything when an allocation fails" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        parse_function_example,
        .{},
    );
}

//
// Parses one statement of `source` with __parse_statement.
//
fn parse_statement_source(gpa: Allocator, source: []const u8) !ast.Statement {
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, source);
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    return parser_module.__parse_statement(gpa, &test_parser.parser, &diagnostic);
}

//
// Checks __parse_statement reads console.log as a log call, and any other name, `console` without
// a period included, as a function call.
//
test "__parse_statement tells log calls from function calls" {
    const gpa = std.testing.allocator;

    const log_statement = try parse_statement_source(gpa, "console.log(\"a\")");
    defer ast.free_statement(gpa, &log_statement);
    try expectEqualStrings("a", log_statement.log_call.message);

    const console_statement = try parse_statement_source(gpa, "console()");
    defer ast.free_statement(gpa, &console_statement);
    try expectEqualStrings("console", console_statement.function_call.function_name);

    const call_statement = try parse_statement_source(gpa, "greet()");
    defer ast.free_statement(gpa, &call_statement);
    try expectEqualStrings("greet", call_statement.function_call.function_name);
}

//
// Checks __parse_statement reports a token that starts no statement, `console` at the end of the
// file, which it reads as a call, and a byte after `console` that starts no token.
//
test "__parse_statement reports a token that starts no statement" {
    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;
    const cases = [_]struct { source: []const u8, column: u64, message: []const u8 }{
        .{
            .source = "{",
            .column = 1,
            .message = "Expected 'console.log', a function call or '}'.",
        },
        .{
            .source = "console",
            .column = 8,
            .message = "Expected '(' after the function name.",
        },
        .{
            .source = "console @",
            .column = 9,
            .message = "This character starts no token of the language.",
        },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        try expectError(
            error.InvalidSyntax,
            parser_module.__parse_statement(gpa, &test_parser.parser, &diagnostic),
        );
        try expectEqual(case.column, diagnostic.location.column);
        try expectEqualStrings(case.message, diagnostic.message);
    }
}

//
// Checks __parse_log_call reports each token of the call that is wrong or missing.
//
test "__parse_log_call reports each wrong token" {
    try expect_syntax_error(
        "function f() { console.error(\"a\") } f()",
        .entry,
        1,
        24,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console. } f()",
        .entry,
        1,
        25,
        "Expected 'log' after 'console.'.",
    );
    try expect_syntax_error(
        "function f() { console.log \"a\" } f()",
        .entry,
        1,
        28,
        "Expected '(' after 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log() } f()",
        .entry,
        1,
        28,
        "Expected a string literal as the argument of 'console.log'.",
    );
    try expect_syntax_error(
        "function f() { console.log(\"a\" } f()",
        .entry,
        1,
        32,
        "Expected ')' to end the call to 'console.log'.",
    );

    const gpa = std.testing.allocator;
    var diagnostic: Diagnostic = undefined;
    const cases = [_]struct { source: []const u8, column: u64, message: []const u8 }{
        .{
            .source = "print(\"a\")",
            .column = 1,
            .message = "Expected 'console.log' or '}'.",
        },
        .{
            .source = "console(\"a\")",
            .column = 8,
            .message = "Expected '.' after 'console'.",
        },
    };
    for (cases) |case| {
        var test_parser: TestParser = undefined;
        try init_test_parser(gpa, &test_parser, case.source);
        defer deinit_test_parser(gpa, &test_parser);
        try expectError(
            error.InvalidSyntax,
            parser_module.__parse_log_call(gpa, &test_parser.parser, &diagnostic),
        );
        try expectEqual(case.column, diagnostic.location.column);
        try expectEqualStrings(case.message, diagnostic.message);
    }
}

//
// Checks __parse_log_call takes the message from between the quotes and the location of
// `console`.
//
test "__parse_log_call reads the message" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "\n  console.log(\"hi there\")");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const log_call = try parser_module.__parse_log_call(gpa, &test_parser.parser, &diagnostic);
    defer gpa.free(log_call.message);
    try expectEqualStrings("hi there", log_call.message);
    try expectEqual(2, log_call.location.line);
    try expectEqual(3, log_call.location.column);
    try expectEqual(.end_of_file, test_parser.parser.current.kind);
}

//
// Checks __parse_function_call reads the name and its location, and stops after the parentheses.
//
test "__parse_function_call reads the call" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "  run()");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;

    const call = try parser_module.__parse_function_call(
        gpa,
        &test_parser.parser,
        "name",
        &diagnostic,
    );
    defer gpa.free(call.function_name);
    try expectEqualStrings("run", call.function_name);
    try expectEqual(3, call.location.column);
    try expectEqual(.end_of_file, test_parser.parser.current.kind);
}

//
// Checks __parse_function_call reports each token of the call that is wrong or missing, with the
// caller's message for a missing name.
//
test "__parse_function_call reports each wrong token" {
    try expect_syntax_error(
        "function f() { print(\"a\") } f()",
        .entry,
        1,
        22,
        "Expected ')'. The call passes no arguments.",
    );
    try expect_syntax_error(
        "function f() {} f",
        .entry,
        1,
        18,
        "Expected '(' after the function name.",
    );

    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "(");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    try expectError(
        error.InvalidSyntax,
        parser_module.__parse_function_call(gpa, &test_parser.parser, "caller", &diagnostic),
    );
    try expectEqual(1, diagnostic.location.column);
    try expectEqualStrings("caller", diagnostic.message);
}

//
// Checks __expect_identifier accepts the identifier with the given text and moves on, and
// reports another identifier or another kind of token without moving on.
//
test "__expect_identifier matches the text of the identifier" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "console log (");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    const parser = &test_parser.parser;

    try parser_module.__expect_identifier(gpa, parser, "console", "first", &diagnostic);
    try expectEqualStrings("log", parser.current.text);

    try expectError(
        error.InvalidSyntax,
        parser_module.__expect_identifier(gpa, parser, "console", "second", &diagnostic),
    );
    try expectEqual(9, diagnostic.location.column);
    try expectEqualStrings("second", diagnostic.message);
    try expectEqualStrings("log", parser.current.text);

    try parser_module.__expect_identifier(gpa, parser, "log", "third", &diagnostic);
    try expectError(
        error.InvalidSyntax,
        parser_module.__expect_identifier(gpa, parser, "log", "fourth", &diagnostic),
    );
    try expectEqual(13, diagnostic.location.column);
    try expectEqual(.left_parenthesis, parser.current.kind);
}

//
// Checks __expect_token returns a token of the expected kind and moves on, reports another kind
// without moving on, and stays at end_of_file.
//
test "__expect_token checks the kind of the next token" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "( )");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    const parser = &test_parser.parser;

    const token = try parser_module.__expect_token(
        gpa,
        parser,
        .left_parenthesis,
        "a",
        &diagnostic,
    );
    try expectEqual(1, token.location.column);
    try expectEqual(.right_parenthesis, parser.current.kind);

    try expectError(
        error.InvalidSyntax,
        parser_module.__expect_token(gpa, parser, .left_brace, "b", &diagnostic),
    );
    try expectEqual(3, diagnostic.location.column);
    try expectEqualStrings("b", diagnostic.message);
    try expectEqual(.right_parenthesis, parser.current.kind);

    _ = try parser_module.__expect_token(gpa, parser, .right_parenthesis, "c", &diagnostic);
    const end = try parser_module.__expect_token(gpa, parser, .end_of_file, "d", &diagnostic);
    try expectEqual(4, end.location.column);
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Checks __advance_parser reads a new token, or takes the one __peek_token already read.
//
test "__advance_parser moves to the next token" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "a b c");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    const parser = &test_parser.parser;

    try parser_module.__advance_parser(gpa, parser, &diagnostic);
    try expectEqualStrings("b", parser.current.text);
    _ = try parser_module.__peek_token(gpa, parser, &diagnostic);
    try parser_module.__advance_parser(gpa, parser, &diagnostic);
    try expectEqualStrings("c", parser.current.text);
    try expectEqual(null, parser.peeked);
    try parser_module.__advance_parser(gpa, parser, &diagnostic);
    try expectEqual(.end_of_file, parser.current.kind);
}

//
// Checks __peek_token reads the token after the current one once, and leaves the current one in
// place with its text.
//
test "__peek_token looks one token ahead" {
    const gpa = std.testing.allocator;
    var test_parser: TestParser = undefined;
    try init_test_parser(gpa, &test_parser, "console.log");
    defer deinit_test_parser(gpa, &test_parser);
    var diagnostic: Diagnostic = undefined;
    const parser = &test_parser.parser;

    const first = try parser_module.__peek_token(gpa, parser, &diagnostic);
    const second = try parser_module.__peek_token(gpa, parser, &diagnostic);
    try expectEqual(.period, first.kind);
    try expectEqual(8, second.location.column);
    try expectEqualStrings("console", parser.current.text);
    try expect(parser.peeked != null);
}

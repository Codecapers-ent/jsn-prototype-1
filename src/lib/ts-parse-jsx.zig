//
// Reads the JSX elements of a .tsx file and builds the JavaScript that TypeScript emits for them
// with its React emit: each element becomes a call of the factory, `React.createElement` or the
// name a `/** @jsx name */` comment gives, with the tag, an object of the attributes or `null`,
// and the children. `<ul id="list"><li>{count}</li></ul>` becomes
// `h("ul", { id: "list" }, h("li", null, count))`. The parser enters at a `<` that starts a unary
// expression. Inside an element it reads the source a byte at a time with the tokenizer's jsx
// functions, and it reads the tokens of an expression in `{ }` with the parser, so the tokenizer
// must stand just after the `<` and the parser must hold no token it peeked. It is part of the
// TypeScript parser that ts-parser.zig describes.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const stack_guard = @import("stack-guard.zig");
const parse_elision = @import("ts-parse-elision.zig");
const parser_module = @import("ts-parser.zig");
const parse_operators = @import("ts-parse-operators.zig");
const syntax_tree = @import("syntax-tree.zig");
const tokenizer_module = @import("tokenizer.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const NodeIndex = syntax_tree.NodeIndex;
const ParseError = parser_module.ParseError;
const Parser = parser_module.Parser;
const SourceLocation = diagnostic_module.SourceLocation;

//
// The factory an element calls when no `@jsx` comment names one.
//
pub const default_factory = "React.createElement";

//
// Returns whether the current `<` starts a JSX element: it does in a .tsx file, where it cannot
// start a type assertion.
//
pub fn is_jsx_start(parser: *const Parser) bool {
    const result = parser.current.kind == .less and parser.tokenizer.reads_jsx;
    assert(!result or parser.current.location.line >= 1);
    return result;
}

//
// Whether the `<` the parser is at, in a .tsx file, starts the type parameters of an arrow
// function and no JSX element, as TypeScript's isParenthesizedArrowFunctionExpression tells the
// two apart: by what comes after the first name. The parser must have read no token past the `<`.
//
pub fn is_arrow_type_parameters(parser: *Parser) ParseError!bool {
    assert(is_jsx_start(parser));
    return parser.peeked == null and try tokenizer_module.is_jsx_type_parameters(parser.tokenizer);
}

//
// Parses the JSX element at the current `<` into a call of the factory, and reads the token after
// its last `>`.
//
pub fn parse_jsx_element(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    assert(is_jsx_start(parser));

    const location = parser.current.location;
    if (parser.peeked != null) {
        return parser_module.fail(parser, location, "A JSX element cannot start here.");
    }
    const element = try __parse_jsx_element_after_less(gpa, parser, location);
    try parser_module.advance(gpa, parser);
    assert(element < parser.tree.nodes.items.len);
    return element;
}

//
// Parses the rest of an element after its `<`, which is at `location`, up to and including its
// last `>`: the tag, the attributes and, unless it closes itself with `/>`, the children and the
// closing tag.
//
pub fn __parse_jsx_element_after_less(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    try stack_guard.check(parser.current.location);
    const tokenizer = parser.tokenizer;
    const name_text = try tokenizer_module.read_jsx_name(gpa, tokenizer, parser.diagnostic);
    const name = try syntax_tree.add_string(gpa, parser.tree, name_text);
    const tag = try __parse_jsx_element_tag(gpa, parser, location, name);
    const props = try __parse_jsx_element_attributes(gpa, parser, location);
    const factory = try __parse_jsx_element_factory(gpa, parser, location);
    const start = parser_module.begin_list(parser);
    try parser_module.push_list_item(gpa, parser, tag);
    try parser_module.push_list_item(gpa, parser, props);
    if (try tokenizer_module.peek_jsx_byte(tokenizer) == '/') {
        try tokenizer_module.take_jsx_byte(tokenizer, '/', parser.diagnostic, "Expected `/`.");
        try tokenizer_module.take_jsx_byte(
            tokenizer,
            '>',
            parser.diagnostic,
            "Expected `>` after `/` to close this JSX element.",
        );
    } else {
        try tokenizer_module.take_jsx_byte(
            tokenizer,
            '>',
            parser.diagnostic,
            "Expected `>` or `/>` after the JSX attributes.",
        );
        try __parse_jsx_element_children(gpa, parser, name);
    }
    const arguments = try parser_module.finish_list(gpa, parser, start);
    assert(arguments.count >= 2);
    return parser_module.add_node(gpa, parser, location, .{
        .call_expression = .{
            .callee = factory,
            .arguments = arguments,
            .is_optional = false,
        },
    });
}

//
// Builds the tag argument of an element named `name`: a string for an intrinsic element, whose
// name starts with a lower case letter or holds `-`, as `"div"`, otherwise the component the name
// refers to, as `List` or `ui.List`.
//
pub fn __parse_jsx_element_tag(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    name: syntax_tree.StringReference,
) ParseError!NodeIndex {
    assert(name.length > 0);

    const bytes = syntax_tree.string_bytes(parser.tree, name);
    const is_intrinsic = std.mem.indexOfScalar(u8, bytes, '.') == null and
        (std.ascii.isLower(bytes[0]) or std.mem.indexOfScalar(u8, bytes, '-') != null);
    if (is_intrinsic) {
        return parser_module.add_node(gpa, parser, location, .{ .string_literal = name });
    }
    if (std.mem.indexOfScalar(u8, bytes, ':') != null) {
        return parser_module.fail(parser, location, "This JSX name cannot name a component.");
    }
    var copy: [256]u8 = undefined;
    if (bytes.len > copy.len) {
        return parser_module.fail(parser, location, "This JSX name is too long.");
    }
    @memcpy(copy[0..bytes.len], bytes);
    return build_dotted_reference(gpa, parser, location, copy[0..bytes.len]);
}

//
// Builds the factory an element calls: the name the `@jsx` comment gave, or React.createElement.
//
pub fn __parse_jsx_element_factory(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    const tokenizer = parser.tokenizer;
    assert(tokenizer.jsx_factory_length <= tokenizer_module.jsx_factory_capacity);

    if (tokenizer.jsx_factory_length == 0) {
        return build_dotted_reference(gpa, parser, location, default_factory);
    }
    return build_dotted_reference(
        gpa,
        parser,
        location,
        tokenizer.jsx_factory[0..tokenizer.jsx_factory_length],
    );
}

//
// Builds the reference that `dotted`, names joined by dots such as `React.createElement`, spells:
// the first name as an identifier the scopes resolve, and each later one as a member of it.
// `dotted` must not be bytes of the tree's strings, which may move as they grow.
//
pub fn build_dotted_reference(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
    dotted: []const u8,
) ParseError!NodeIndex {
    assert(dotted.len > 0);

    var parts = std.mem.splitScalar(u8, dotted, '.');
    const first = parts.first();
    if (first.len == 0) {
        return parser_module.fail(parser, location, "Expected a name here.");
    }
    const first_name = try syntax_tree.add_string(gpa, parser.tree, first);
    var reference = try parser_module.add_node(gpa, parser, location, .{
        .identifier = first_name,
    });
    if (parser.records_references > 0) {
        try parser_module.record_reference(gpa, parser, reference);
    }
    try parse_elision.note_reference(gpa, parser, first);
    while (parts.next()) |part| {
        if (part.len == 0) {
            return parser_module.fail(parser, location, "Expected a name here.");
        }
        const part_name = try syntax_tree.add_string(gpa, parser.tree, part);
        const property = try parser_module.add_node(gpa, parser, location, .{
            .identifier = part_name,
        });
        reference = try parser_module.add_node(gpa, parser, location, .{
            .member_expression = .{
                .object = reference,
                .property = property,
                .is_computed = false,
                .is_optional = false,
            },
        });
    }
    assert(reference < parser.tree.nodes.items.len);
    return reference;
}

//
// Parses an element's attributes up to its `>` or `/>`, and returns the object of them, or
// `null` when it has none. A name alone holds `true`, `name="text"` holds the string and
// `name={value}` the value; `{...value}` spreads an object into them.
//
pub fn __parse_jsx_element_attributes(
    gpa: Allocator,
    parser: *Parser,
    location: SourceLocation,
) ParseError!NodeIndex {
    const tokenizer = parser.tokenizer;
    assert(tokenizer.reads_jsx);

    const start = parser_module.begin_list(parser);
    var count: u32 = 0;
    while (true) {
        const byte = try tokenizer_module.peek_jsx_byte(tokenizer) orelse 0;
        if (byte == '/' or byte == '>' or byte == 0) {
            break;
        }
        const attribute = if (byte == '{')
            try __parse_jsx_element_attributes_spread(gpa, parser)
        else
            try __parse_jsx_element_attributes_named(gpa, parser);
        try parser_module.push_list_item(gpa, parser, attribute);
        count += 1;
    }
    const attributes = try parser_module.finish_list(gpa, parser, start);
    assert(attributes.count == count);
    if (count == 0) {
        return parser_module.add_node(gpa, parser, location, .null_literal);
    }
    return parser_module.add_node(gpa, parser, location, .{ .object_expression = attributes });
}

//
// Parses `{...value}` in an element's attributes into a spread element of the object.
//
pub fn __parse_jsx_element_attributes_spread(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const location = parser.tokenizer.location;
    try tokenizer_module.take_jsx_byte(parser.tokenizer, '{', parser.diagnostic, "Expected `{`.");
    try parser_module.advance(gpa, parser);
    _ = try parser_module.expect(gpa, parser, .ellipsis, "Expected `...` to spread attributes.");
    const argument = try parse_jsx_expression_end(gpa, parser);
    assert(argument < parser.tree.nodes.items.len);
    return parser_module.add_node(gpa, parser, location, .{ .spread_element = argument });
}

//
// Parses `name`, `name="text"` or `name={value}` in an element's attributes into a property.
//
pub fn __parse_jsx_element_attributes_named(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const tokenizer = parser.tokenizer;
    const location = tokenizer.location;
    const name_text = try tokenizer_module.read_jsx_name(gpa, tokenizer, parser.diagnostic);
    const is_identifier = std.mem.indexOfAny(u8, name_text, "-.:") == null;
    const name = try syntax_tree.add_string(gpa, parser.tree, name_text);
    const key = if (is_identifier)
        try parser_module.add_node(gpa, parser, location, .{ .identifier = name })
    else
        try parser_module.add_node(gpa, parser, location, .{ .string_literal = name });
    var value: NodeIndex = undefined;
    if (try tokenizer_module.peek_jsx_byte(tokenizer) == '=') {
        try tokenizer_module.take_jsx_byte(tokenizer, '=', parser.diagnostic, "Expected `=`.");
        value = try __parse_jsx_element_attributes_value(gpa, parser);
    } else {
        value = try parser_module.add_node(gpa, parser, location, .{ .boolean_literal = true });
    }
    assert(key < value);
    return parser_module.add_node(gpa, parser, location, .{
        .property = .{
            .key = key,
            .value = value,
            .kind = .init,
            .is_method = false,
            .is_shorthand = false,
            .is_computed = false,
        },
    });
}

//
// Parses the value after an attribute's `=`: a string in quotes or an expression in `{ }`.
//
pub fn __parse_jsx_element_attributes_value(
    gpa: Allocator,
    parser: *Parser,
) ParseError!NodeIndex {
    const tokenizer = parser.tokenizer;
    const byte = try tokenizer_module.peek_jsx_byte(tokenizer) orelse 0;
    const location = tokenizer.location;
    if (byte == '"' or byte == '\'') {
        const text = try tokenizer_module.read_jsx_string(gpa, tokenizer, parser.diagnostic);
        const value = try syntax_tree.add_string(gpa, parser.tree, text);
        return parser_module.add_node(gpa, parser, location, .{ .string_literal = value });
    }
    if (byte != '{') {
        return parser_module.fail(parser, location, "Expected a string or `{` after `=`.");
    }
    try tokenizer_module.take_jsx_byte(tokenizer, '{', parser.diagnostic, "Expected `{`.");
    try parser_module.advance(gpa, parser);
    if (parser.current.kind == .right_brace) {
        return parser_module.fail(parser, location, "An attribute's `{ }` cannot be empty.");
    }
    return parse_jsx_expression_end(gpa, parser);
}

//
// Parses the expression in a JSX `{ }`, from its first token, which is the current token, up to
// the `}`, after which the tokenizer stands, so the element can go on a byte at a time.
//
pub fn parse_jsx_expression_end(gpa: Allocator, parser: *Parser) ParseError!NodeIndex {
    assert(parser.tokenizer.reads_jsx);

    const expression = try parse_operators.parse_assignment_expression(gpa, parser, true);
    if (parser.current.kind != .right_brace or parser.peeked != null) {
        return parser_module.fail(
            parser,
            parser.current.location,
            "Expected `}` after the JSX expression.",
        );
    }
    assert(expression < parser.tree.nodes.items.len);
    return expression;
}

//
// Parses the children of the element named `name` after its `>`, pushing each onto the list of
// arguments, up to and including its closing tag, whose name must be the same: text, expressions
// in `{ }`, of which an empty one is no child, and elements.
//
pub fn __parse_jsx_element_children(
    gpa: Allocator,
    parser: *Parser,
    name: syntax_tree.StringReference,
) ParseError!void {
    const tokenizer = parser.tokenizer;
    assert(name.length > 0);

    while (true) {
        const location = tokenizer.location;
        const raw = try tokenizer_module.read_jsx_text(gpa, tokenizer, parser.diagnostic);
        var trimmed: std.ArrayList(u8) = .empty;
        defer trimmed.deinit(gpa);
        if (try trim_jsx_text(gpa, raw, &trimmed)) {
            const text = try syntax_tree.add_string(gpa, parser.tree, trimmed.items);
            const child = try parser_module.add_node(gpa, parser, location, .{
                .string_literal = text,
            });
            try parser_module.push_list_item(gpa, parser, child);
        }
        const child_location = tokenizer.location;
        if (try tokenizer_module.peek_jsx_byte(tokenizer) == '{') {
            try tokenizer_module.take_jsx_byte(tokenizer, '{', parser.diagnostic, "Expected `{`.");
            try parser_module.advance(gpa, parser);
            if (parser.current.kind != .right_brace) {
                const child = try parse_jsx_expression_end(gpa, parser);
                try parser_module.push_list_item(gpa, parser, child);
            }
            continue;
        }
        try tokenizer_module.take_jsx_byte(tokenizer, '<', parser.diagnostic, "Expected `<`.");
        if (try tokenizer_module.peek_jsx_byte(tokenizer) == '/') {
            break;
        }
        const child = try __parse_jsx_element_after_less(gpa, parser, child_location);
        try parser_module.push_list_item(gpa, parser, child);
    }
    try __parse_jsx_element_children_closing(gpa, parser, name);
}

//
// Parses the closing tag `</name>` of the element named `name`, after its `<`.
//
pub fn __parse_jsx_element_children_closing(
    gpa: Allocator,
    parser: *Parser,
    name: syntax_tree.StringReference,
) ParseError!void {
    const tokenizer = parser.tokenizer;
    assert(name.length > 0);

    try tokenizer_module.take_jsx_byte(tokenizer, '/', parser.diagnostic, "Expected `/`.");
    const location = tokenizer.location;
    const closing = try tokenizer_module.read_jsx_name(gpa, tokenizer, parser.diagnostic);
    if (!std.mem.eql(u8, closing, syntax_tree.string_bytes(parser.tree, name))) {
        return parser_module.fail(
            parser,
            location,
            "This closing tag does not match the element's opening tag.",
        );
    }
    try tokenizer_module.take_jsx_byte(
        tokenizer,
        '>',
        parser.diagnostic,
        "Expected `>` to end the closing tag.",
    );
}

//
// Writes to `output` the text child TypeScript makes of the JSX text `raw`, and returns whether
// there is one. Each line loses its whitespace at the ends, except the start of the first line
// and the end of the last, lines left empty are dropped and the rest are joined by one space, so
// text that is only whitespace with a line break makes no child.
//
pub fn trim_jsx_text(gpa: Allocator, raw: []const u8, output: *std.ArrayList(u8)) !bool {
    assert(output.items.len == 0);

    if (raw.len == 0) {
        return false;
    }
    var has_text = false;
    var first: ?usize = 0;
    var last: ?usize = null;
    for (raw, 0..) |byte, index| {
        if (byte == '\n') {
            if (first != null and last != null) {
                try __trim_jsx_text_add_line(gpa, output, &has_text, raw[first.?..(last.? + 1)]);
            }
            first = null;
        } else if (byte != ' ' and byte != '\t' and byte != '\r') {
            last = index;
            if (first == null) {
                first = index;
            }
        }
    }
    if (first) |start| {
        try __trim_jsx_text_add_line(gpa, output, &has_text, raw[start..]);
    }
    assert(has_text or output.items.len == 0);
    return has_text;
}

//
// Adds `line` to the text trim_jsx_text builds, after a space when it holds text already.
//
pub fn __trim_jsx_text_add_line(
    gpa: Allocator,
    output: *std.ArrayList(u8),
    has_text: *bool,
    line: []const u8,
) Allocator.Error!void {
    if (has_text.*) {
        try output.append(gpa, ' ');
    }
    try output.appendSlice(gpa, line);
    has_text.* = true;
    assert(output.items.len >= line.len);
}

test {
    _ = @import("ts-parse-jsx.test.zig");
}

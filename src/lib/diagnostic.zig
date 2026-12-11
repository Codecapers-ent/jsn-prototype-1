//
// Describes a compile error in the source: what is wrong and where, so the compiler can tell the
// person which line and column to fix.
//

const std = @import("std");

const assert = std.debug.assert;

//
// The error the tokenizer and the parser return when the source breaks the grammar in
// docs/language.md. They fill in a Diagnostic before returning it.
//
pub const SyntaxError = error{InvalidSyntax};

//
// A compile error the tokenizer or the parser found, so main.zig can print the message with the
// line and column of the offset.
//
pub const Diagnostic = struct {
    //
    // The byte in the source where the error is, counted from 0.
    //
    offset: u32,

    //
    // What is wrong, as a sentence for the person who wrote the source.
    //
    message: []const u8,
};

//
// A place in the source as an editor shows it, so a person can find the error.
//
pub const SourceLocation = struct {
    //
    // The line, counted from 1.
    //
    line: u32,

    //
    // The byte within the line, counted from 1.
    //
    column: u32,
};

//
// Works out the line and column of the byte at `offset` in `source`, so main.zig can print where a
// Diagnostic points. An offset equal to the source length points just past the last byte, where
// an error about a missing token at the end of the file is.
//
pub fn source_location(source: []const u8, offset: u32) SourceLocation {
    assert(offset <= source.len);

    var location: SourceLocation = .{
        .line = 1,
        .column = 1,
    };
    for (source[0..offset]) |byte| {
        if (byte == '\n') {
            location.line += 1;
            location.column = 1;
        } else {
            location.column += 1;
        }
    }
    assert(location.line <= offset + 1);
    assert(location.column <= offset + 1);
    return location;
}

test {
    _ = @import("diagnostic.test.zig");
}

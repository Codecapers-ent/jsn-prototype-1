//
// Stops the compiler before a source file nested too deeply overflows the stack of the thread that
// compiles it. The parsers, the scope analysis and the lowering call themselves for each level of
// nesting, so the depth they reach is the source's to choose. Each function on such a cycle calls
// check first, which returns error.OutOfMemory once little of the stack is left and keeps the
// place in the source. The error unwinds the compile as running out of the heap does, and the
// compiler takes the place with take_exhausted and reports it as an error in the source, as node
// throws `RangeError: Maximum call stack size exceeded` for a file its parser runs out of stack
// on.
//

const std = @import("std");

const diagnostic_module = @import("diagnostic.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const SourceLocation = diagnostic_module.SourceLocation;

//
// The stack kept free below the limit, for the functions that run between two checks and for
// everything they call.
//
pub const reserve: usize = 1024 * 1024;

//
// The stack of the compiler's main thread, which build.zig gives the executable, and of each of
// its workers, in bytes. The system gives a stack its memory only as it is used. With this size
// the debug build of the compiler takes everything node's parser takes on node's own stack: of
// the ways to nest, node goes deepest in unary operators, about 15,000 levels, which take the
// compiler about 36 MiB.
//
pub const compiler_stack_size: usize = 64 * 1024 * 1024;

//
// What the compiler says of a source file nested too deeply.
//
pub const message = "The code is nested too deeply here.";

//
// The lowest address the stack of this thread may reach before check refuses, or 0 on a thread
// that never called begin, where check always passes.
//
threadlocal var limit: usize = 0;

//
// The place in the source of the check that ran last and had one, for a check without one.
//
threadlocal var last_location: SourceLocation = .{ .line = 1, .column = 1 };

//
// The place in the source where a check refused, until take_exhausted takes it.
//
threadlocal var exhausted: ?SourceLocation = null;

//
// Sets the limit of the calling thread, whose stack is `stack_size` bytes, from the address of the
// caller's frame, which is near the top of the stack.
//
pub fn begin(stack_size: usize) void {
    assert(stack_size > reserve);

    limit = @frameAddress() -| (stack_size - reserve);
    exhausted = null;
}

//
// Takes the limit off the calling thread, for a thread that goes on to other work.
//
pub fn end() void {
    limit = 0;
    exhausted = null;
}

//
// Returns error.OutOfMemory when the calling thread's stack is past its limit, keeping
// `location`, the place in the source that is being compiled.
//
pub fn check(location: SourceLocation) Allocator.Error!void {
    last_location = location;
    return check_here();
}

//
// The same as check, for code that has no place in the source at hand: it keeps the place the
// last check had.
//
pub fn check_here() Allocator.Error!void {
    if (@frameAddress() < limit) {
        exhausted = last_location;
        return error.OutOfMemory;
    }
}

//
// Returns the place in the source where a check refused since the last call, or null when none
// did, so error.OutOfMemory means the heap ran out.
//
pub fn take_exhausted() ?SourceLocation {
    defer exhausted = null;
    return exhausted;
}

test {
    _ = @import("stack-guard.test.zig");
}

//
// Tests the linker: compiling a module's IR into machine code with its relocations, laying the
// executable out and patching every reference.
//

const std = @import("std");
const linker = @import("linker.zig");

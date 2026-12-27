//
// The runtime library of each processor, built into the compiler: the position-independent ELF
// image build.zig compiles from src/runtime for x86_64 and for aarch64, embedded here so jsn is
// one self-contained file that compiles for every target with nothing beside it, as CLAUDE.md
// states. build.zig gives this module the two images as the imports jsn-runtime-x86_64 and
// jsn-runtime-aarch64. The compiler links only the target processor's image into a generated
// binary, and the runtime itself is still compiled on its own, apart from the compiler.
//

//
// The x86_64 runtime library, for x86_64-linux, x86_64-macos and x86_64-windows.
//
pub const x86_64: []const u8 = @embedFile("jsn-runtime-x86_64");

//
// The aarch64 runtime library, for aarch64-linux and aarch64-macos.
//
pub const aarch64: []const u8 = @embedFile("jsn-runtime-aarch64");

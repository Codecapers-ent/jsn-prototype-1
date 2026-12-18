//
// Builds the jsn compiler, the runtime library files it links into every executable, the measure
// command the performance tests time compiles with, and their unit tests.
//
//   zig build          builds the compiler into zig-out/bin/jsn, measure beside it and the
//                      runtime library files into zig-out/lib/jsn-runtime-x86_64 and
//                      zig-out/lib/jsn-runtime-aarch64
//   zig build test     runs every unit test
//
// The runtime is its own library file per processor, installed in the lib folder beside the bin
// folder the compiler is in. The compiler reads the target processor's library file from there
// when it compiles a program and links it into the generated binary; no runtime is built into
// the compiler itself (see CLAUDE.md).
//
// Every binary is built with the LLVM backend, because kcov reads the line tables LLVM writes;
// the line tables of Zig's own backend give kcov no lines to count. scripts/test-coverage.sh runs
// each binary under kcov.
//

const std = @import("std");

//
// Returns whether a module for `cpu_arch` is built with stack checking, which makes a
// function whose frame is a page or more touch each page of the frame in order as it
// reserves it. Windows commits the main thread's stack one guard page at a time, so a
// frame that is reserved in one subtraction and first touched near its bottom jumps
// over the guard page and faults instead of growing the stack; the runtime has such
// frames, among them the 64 KiB copy buffers of node:fs and node:zlib and the wide
// path buffers of the Windows platform layer. Zig gives stack checking on x86_64
// alone, refuses it on aarch64, which has no Windows target here, and refuses it for
// a Windows host module, whose own toolchain probes the stack, so only the
// freestanding runtime image asks for it.
//
pub fn stack_check_of(cpu_arch: std.Target.Cpu.Arch) bool {
    return cpu_arch == .x86_64;
}

//
// Registers the install steps for the compiler and measure and the test step for their unit tests.
//
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const runtime_images = add_runtime_images(b);
    install_runtime_images(b, runtime_images);

    const compiler = b.addExecutable(.{
        .name = "jsn",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(compiler);

    const measure = b.addExecutable(.{
        .name = "measure",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/measure.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(measure);

    const unit_tests = b.addTest(.{
        .name = "jsn-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    add_runtime_library_paths(b, unit_tests.root_module, runtime_images);
    b.installArtifact(unit_tests);
    // The runtime's own tests, built for the host from src/runtime/runtime.zig with the LLVM
    // backend, as `zig test -fllvm src/runtime/runtime.zig` does. scripts/test-unit.sh and
    // scripts/test-coverage.sh run the installed zig-out/bin/jsn-runtime-tests beside jsn-tests.
    const runtime_tests = b.addTest(.{
        .name = "jsn-runtime-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runtime/runtime.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    b.installArtifact(runtime_tests);
    const test_step = b.step("test", "Run every unit test of the compiler and the runtime.");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);
}

//
// Gives `module`, the unit tests' root module, the paths of the two runtime library files as
// the build options runtime_library_x86_64_path and runtime_library_aarch64_path, so the tests
// read the library files from disk as the compiler does. The compiler itself gets no path here:
// it finds the library file beside its own executable when it runs, so no runtime is built
// into it.
//
pub fn add_runtime_library_paths(
    b: *std.Build,
    module: *std.Build.Module,
    runtime_images: RuntimeImages,
) void {
    const options = b.addOptions();
    options.addOptionPath("runtime_library_x86_64_path", runtime_images.x86_64);
    options.addOptionPath("runtime_library_aarch64_path", runtime_images.aarch64);
    module.addOptions("build_options", options);
}

//
// The two runtime library files, one for x86_64 targets and one for aarch64 targets. The
// compiler reads the target processor's file and places its segments in every executable it
// writes for that processor.
//
pub const RuntimeImages = struct {
    //
    // The x86_64 library file, for x86_64-linux, x86_64-macos and x86_64-windows.
    //
    x86_64: std.Build.LazyPath,

    //
    // The aarch64 library file, for aarch64-linux and aarch64-macos.
    //
    aarch64: std.Build.LazyPath,
};

//
// Compiles the runtime in src/runtime/ into the two runtime images and returns their paths. Each
// image is a freestanding, position-independent static ELF executable with every jsn_ function
// exported in its dynamic symbol table (.dynsym) and debug info and .symtab stripped, so jsn's linker can place it in an executable for any
// operating system and find the functions by name. The images are always optimized, whatever
// -Doptimize says, because every compiled program runs them. The options keep the code free of
// anything an operating system would have to supply: no thread-local storage (single-threaded),
// no stack protector (it reads a canary from thread-local storage), stack checking on
// x86_64, so a large frame touches each of its pages in order and the guard page of a
// Windows stack grows it instead of being jumped over (see stack_check_of), no red zone
// (the runtime switches stacks), x18 left alone on aarch64 (macOS owns it) and the
// baseline x86_64 processor.
// The image's entry address is jsn_runtime_start, the function the executable's startup code
// calls.
//
pub fn add_runtime_images(b: *std.Build) RuntimeImages {
    return .{
        .x86_64 = __add_runtime_images_image(b, .x86_64),
        .aarch64 = __add_runtime_images_image(b, .aarch64),
    };
}

//
// Compiles the runtime image for one processor and returns the path of the emitted file.
//
pub fn __add_runtime_images_image(b: *std.Build, cpu_arch: std.Target.Cpu.Arch) std.Build.LazyPath {
    var query: std.Target.Query = .{
        .cpu_arch = cpu_arch,
        .os_tag = .freestanding,
        .abi = .none,
    };
    switch (cpu_arch) {
        .x86_64 => {
            query.cpu_model = .baseline;
        },
        .aarch64 => {
            query.cpu_model = .{ .explicit = &std.Target.aarch64.cpu.generic };
            query.cpu_features_add = std.Target.aarch64.featureSet(&.{.reserve_x18});
        },
        else => {
            @panic("The runtime images are built for x86_64 and aarch64.");
        },
    }
    const image = b.addExecutable(.{
        .name = b.fmt("jsn-runtime-{s}", .{@tagName(cpu_arch)}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runtime/runtime.zig"),
            .target = b.resolveTargetQuery(query),
            .optimize = .ReleaseFast,
            .single_threaded = true,
            .stack_protector = false,
            .stack_check = stack_check_of(cpu_arch),
            .red_zone = false,
            .strip = true,
            .pic = true,
            .unwind_tables = .none,
        }),
        .linkage = .static,
        .use_llvm = true,
    });
    image.pie = true;
    image.entry = .{ .symbol_name = "jsn_runtime_start" };
    image.rdynamic = true;
    return image.getEmittedBin();
}

//
// Installs the runtime library files as zig-out/lib/jsn-runtime-x86_64 and
// zig-out/lib/jsn-runtime-aarch64, in the lib folder beside the bin folder the compiler is
// installed in, where the compiler reads the target processor's file from when it compiles a
// program.
//

pub fn install_runtime_images(b: *std.Build, runtime_images: RuntimeImages) void {
    const install_x86_64 = b.addInstallFile(runtime_images.x86_64, "lib/jsn-runtime-x86_64");
    const install_aarch64 = b.addInstallFile(runtime_images.aarch64, "lib/jsn-runtime-aarch64");
    b.getInstallStep().dependOn(&install_x86_64.step);
    b.getInstallStep().dependOn(&install_aarch64.step);
}

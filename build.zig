//
// Builds the jsn compiler, the runtime images it links into every executable, the measure command
// the performance tests time compiles with, and their unit tests.
//
//   zig build          builds the compiler into zig-out/bin/jsn and measure beside it
//   zig build test     runs every unit test
//
// Every binary is built with the LLVM backend, because kcov reads the line tables LLVM writes;
// the line tables of Zig's own backend give kcov no lines to count. scripts/test-coverage.sh runs
// each binary under kcov.
//

const std = @import("std");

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
    embed_runtime_images(compiler.root_module, runtime_images);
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
    embed_runtime_images(unit_tests.root_module, runtime_images);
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
// Makes the runtime images importable in `module` as "jsn-runtime-x86_64" and
// "jsn-runtime-aarch64", so src/main.zig builds them into jsn with @embedFile.
//
pub fn embed_runtime_images(module: *std.Build.Module, runtime_images: RuntimeImages) void {
    module.addAnonymousImport("jsn-runtime-x86_64", .{
        .root_source_file = runtime_images.x86_64,
    });
    module.addAnonymousImport("jsn-runtime-aarch64", .{
        .root_source_file = runtime_images.aarch64,
    });
}

//
// The two runtime images jsn embeds and places in every executable it writes: one for x86_64
// targets and one for aarch64 targets.
//
pub const RuntimeImages = struct {
    //
    // The x86_64 image, for x86_64-linux, x86_64-macos and x86_64-windows.
    //
    x86_64: std.Build.LazyPath,

    //
    // The aarch64 image, for aarch64-linux and aarch64-macos.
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
// no stack protector (it reads a canary from thread-local storage), no red zone (the runtime
// switches stacks), x18 left alone on aarch64 (macOS owns it) and the baseline x86_64 processor.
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
// Installs the runtime images as zig-out/lib/jsn-runtime-x86_64 and jsn-runtime-aarch64, so
// `zig build` builds them and they can be inspected with readelf.
//
pub fn install_runtime_images(b: *std.Build, runtime_images: RuntimeImages) void {
    const install_x86_64 = b.addInstallFile(runtime_images.x86_64, "lib/jsn-runtime-x86_64");
    const install_aarch64 = b.addInstallFile(runtime_images.aarch64, "lib/jsn-runtime-aarch64");
    b.getInstallStep().dependOn(&install_x86_64.step);
    b.getInstallStep().dependOn(&install_aarch64.step);
}

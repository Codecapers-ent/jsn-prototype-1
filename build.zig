//
// Builds the jsn compiler, the runtime library files it links into every executable, the measure
// command the performance tests time compiles with, and their unit tests.
//
//   zig build          builds the compiler into zig-out/bin/jsn, measure beside it and the
//                      runtime library files into zig-out/lib/jsn-runtime-x86_64 and
//                      zig-out/lib/jsn-runtime-aarch64
//   zig build test     runs every unit test
//   zig build test-file -Dtest-files=<path>.test.zig,...
//                      runs the unit tests of the test files named, in one
//                      test binary, with -Dtest-filter=<text> to run only
//                      the tests whose names hold the text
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
// Puts each function and each data item of `artifact` in a section of its own and drops the
// sections no kept section refers to, so code and data the artifact never reaches take no
// room in its file. The compiler and measure hold less to page in when they start, and the
// runtime image the compiler reads and holds through every compile, and links into every
// generated binary, is smaller. The unit test binaries keep every section, because kcov
// reads their line tables to count the lines the tests run.
//
pub fn discard_unused_sections(artifact: *std.Build.Step.Compile) void {
    artifact.link_function_sections = true;
    artifact.link_data_sections = true;
    artifact.link_gc_sections = true;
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
    compiler.stack_size = 16 * 1024 * 1024;
    discard_unused_sections(compiler);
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
    measure.stack_size = 16 * 1024 * 1024;
    discard_unused_sections(measure);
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
    unit_tests.stack_size = 16 * 1024 * 1024;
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
    runtime_tests.stack_size = 16 * 1024 * 1024;
    link_zlib(b, runtime_tests, false);
    b.installArtifact(runtime_tests);
    const test_step = b.step("test", "Run every unit test of the compiler and the runtime.");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);
    add_test_file_step(b, target, optimize, runtime_images);
}

//
// Registers the test-file step, which builds and runs the unit tests of the
// test files -Dtest-files names, comma separated, or the one test file
// -Dtest-file names, in one test binary, so fixing a handful of files' tests
// compiles those files and what they import instead of every test in the
// compiler and the runtime. -Dtest-filter narrows the run to the tests whose
// names hold the text. A file that imports the build options gets the runtime
// library paths in them, as the full unit tests do, because compiler tests
// read the library files from disk; a build whose files import no build
// options does not wait for the runtime images.
//
pub fn add_test_file_step(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    runtime_images: RuntimeImages,
) void {
    const step = b.step(
        "test-file",
        "Run the unit tests of the test files -Dtest-files names.",
    );
    const test_files = b.option(
        []const u8,
        "test-files",
        "Comma-separated test files to build and run in one binary",
    );
    const test_file = b.option(
        []const u8,
        "test-file",
        "The test file to build and run, such as src/runtime/builtins/node-stream.test.zig",
    );
    const listed = test_files orelse test_file orelse {
        step.dependOn(&b.addFail(
            "zig build test-file needs -Dtest-files=<path>.test.zig,...",
        ).step);
        return;
    };
    var paths: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, listed, ',');
    while (split.next()) |path| {
        const trimmed = std.mem.trim(u8, path, " ");
        if (!std.mem.endsWith(u8, trimmed, ".test.zig")) {
            step.dependOn(&b.addFail(
                "every -Dtest-files entry must end in .test.zig",
            ).step);
            return;
        }
        paths.append(b.allocator, trimmed) catch {
            return;
        };
    }
    if (paths.items.len == 0) {
        step.dependOn(&b.addFail(
            "zig build test-file needs -Dtest-files=<path>.test.zig,...",
        ).step);
        return;
    }
    const test_filter = b.option(
        []const u8,
        "test-filter",
        "Run only the tests whose names hold this text",
    );
    var filter_list: std.ArrayList([]const u8) = .empty;
    if (test_filter) |filter| {
        filter_list.append(b.allocator, filter) catch {
            return;
        };
    } else {
        for (paths.items) |path| {
            const dotted = b.allocator.dupe(u8, path) catch {
                return;
            };
            std.mem.replaceScalar(u8, dotted, '/', '.');
            filter_list.append(
                b.allocator,
                b.fmt("{s}.test.", .{dotted[0 .. dotted.len - ".zig".len]}),
            ) catch {
                return;
            };
        }
    }
    const filters = filter_list.items;
    const options = b.addOptions();
    options.addOptionPath("runtime_library_x86_64_path", runtime_images.x86_64);
    options.addOptionPath("runtime_library_aarch64_path", runtime_images.aarch64);
    var root_source: std.ArrayList(u8) = .empty;
    root_source.appendSlice(b.allocator,
        \\//
        \\// Generated by `zig build test-file` in build.zig, which writes this
        \\// file at the repository root so the test files named are one module
        \\// with everything they import, and their tests are the tests built.
        \\// It is in .gitignore; do not edit or commit it.
        \\//
        \\
        \\comptime {
        \\
    ) catch {
        return;
    };
    for (paths.items) |path| {
        root_source.appendSlice(
            b.allocator,
            b.fmt("    _ = @import(\"{s}\");\n", .{path}),
        ) catch {
            return;
        };
    }
    root_source.appendSlice(b.allocator, "}\n") catch {
        return;
    };
    b.build_root.handle.writeFile(b.graph.io, .{
        .sub_path = "test-files-root.zig",
        .data = root_source.items,
    }) catch {
        step.dependOn(&b.addFail(
            "test-files-root.zig could not be written",
        ).step);
        return;
    };
    const root_module = b.createModule(.{
        .root_source_file = b.path("test-files-root.zig"),
        .target = target,
        .optimize = optimize,
    });
    var seen = std.StringHashMap(void).init(b.allocator);
    for (paths.items) |path| {
        if (imports_build_options(b, &seen, path)) {
            root_module.addOptions("build_options", options);
            break;
        }
    }
    var name: []const u8 = "test-files-tests";
    if (paths.items.len == 1) {
        const base_name = std.fs.path.basename(paths.items[0]);
        name = b.fmt("{s}-tests", .{
            base_name[0 .. base_name.len - ".test.zig".len],
        });
    }
    const file_tests = b.addTest(.{
        .name = name,
        .root_module = root_module,
        .filters = filters,
        .use_llvm = true,
    });
    file_tests.stack_size = 16 * 1024 * 1024;
    link_zlib(b, file_tests, false);
    step.dependOn(&b.addRunArtifact(file_tests).step);
}

//
// Returns whether the file `path` names, or a file it imports by a relative
// path, imports the build options, for the test-file step: only then does
// the test binary get the runtime library paths in its build options, so a
// build whose files import no build options does not wait for the runtime
// images. Files seen are not read again, so import cycles end.
//
pub fn imports_build_options(
    b: *std.Build,
    seen: *std.StringHashMap(void),
    path: []const u8,
) bool {
    if (seen.contains(path)) {
        return false;
    }
    seen.put(path, {}) catch {
        return false;
    };
    const source = b.build_root.handle.readFileAlloc(
        b.graph.io,
        path,
        b.allocator,
        .limited(64 * 1024 * 1024),
    ) catch {
        return false;
    };
    if (std.mem.indexOf(u8, source, "@import(\"build_options\")") != null) {
        return true;
    }
    var rest = source;
    while (std.mem.indexOf(u8, rest, "@import(\"")) |at| {
        rest = rest[at + "@import(\"".len ..];
        const end = std.mem.indexOfScalar(u8, rest, '"') orelse {
            break;
        };
        const import_path = rest[0..end];
        rest = rest[end..];
        if (!std.mem.endsWith(u8, import_path, ".zig")) {
            continue;
        }
        const joined = std.fs.path.join(b.allocator, &.{
            std.fs.path.dirname(path) orelse ".",
            import_path,
        }) catch {
            continue;
        };
        const resolved = normalised_path(b, joined) orelse {
            continue;
        };
        if (imports_build_options(b, seen, resolved)) {
            return true;
        }
    }
    return false;
}

//
// Returns `path` with its "." and ".." parts folded away, so the same file
// reached by different relative imports is one module in the test-file step.
// Gives null when the path climbs above the repository root.
//
pub fn normalised_path(b: *std.Build, path: []const u8) ?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, path, '/');
    while (split.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) {
            continue;
        }
        if (std.mem.eql(u8, part, "..")) {
            if (parts.items.len == 0) {
                return null;
            }
            _ = parts.pop();
            continue;
        }
        parts.append(b.allocator, part) catch {
            return null;
        };
    }
    return std.mem.join(b.allocator, "/", parts.items) catch {
        return null;
    };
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
// zlib's C files, as the zlib 1.3.1 release that build.zig.zon fetches has them.
//
pub const zlib_sources = [_][]const u8{
    "adler32.c",
    "crc32.c",
    "deflate.c",
    "inffast.c",
    "inflate.c",
    "inftrees.c",
    "trees.c",
    "zutil.c",
};

//
// Links zlib, built unmodified from the release build.zig.zon fetches, into `artifact` as a
// static library, for node:zlib's native handle (docs/zlib.md). It is built with Z_SOLO, which
// leaves out zlib's file functions and its default allocator, so it calls nothing from a C
// library but memcpy, memset and memcmp, which compiler-rt gives the freestanding runtime image;
// node-zlib-binding.zig gives it its allocator, as node's CompressionStream does. For a runtime
// image (`image` true) it is compiled for the image's freestanding target with the image's
// settings; for a unit test binary for the host. zlib is always optimized, whatever -Doptimize
// says: its C is not built for the undefined-behaviour checks a debug build adds.
//
pub fn link_zlib(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) void {
    const resolved = artifact.root_module.resolved_target.?;
    const target = resolved.result;
    const module = b.createModule(.{
        .target = resolved,
        .optimize = .ReleaseFast,
        .pic = true,
        .single_threaded = true,
        .stack_protector = false,
        .red_zone = if (image) false else null,
        .strip = true,
        .unwind_tables = if (image) .none else null,
        .sanitize_c = .off,
    });
    const release = b.dependency("zlib", .{}).path("");
    module.addIncludePath(release);
    module.addCMacro("Z_SOLO", "1");
    // Stack probes on x86_64 images, for the reason stack_check_of gives.
    const flags: []const []const u8 = if (image and stack_check_of(target.cpu.arch))
        &.{ "-std=c11", "-fstack-clash-protection" }
    else
        &.{"-std=c11"};
    module.addCSourceFiles(.{
        .root = release,
        .files = &zlib_sources,
        .flags = flags,
    });
    const library = b.addLibrary(.{
        .name = b.fmt("zlib-{s}-{s}", .{ @tagName(target.cpu.arch), if (image) "image" else "host" }),
        .linkage = .static,
        .root_module = module,
    });
    artifact.root_module.linkLibrary(library);
    artifact.root_module.addIncludePath(release);
}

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
    link_zlib(b, image, true);
    discard_unused_sections(image);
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

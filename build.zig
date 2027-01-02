//
// Builds the jsn compiler, the runtime library files it links into every executable, the measure
// command the performance tests time compiles with, and their unit tests.
//
//   zig build          builds the compiler, with the runtime library of each processor
//                      inside it, into zig-out/bin/jsn, and measure beside it
//   zig build test     runs every unit test
//   zig build test-file -Dtest-files=<path>.test.zig,...
//                      runs the unit tests of the test files named, in one
//                      test binary, with -Dtest-filter=<text> to run only
//                      the tests whose names hold the text
//
// The runtime is compiled on its own, into one library image per processor, and both images are
// built into the compiler, so jsn is one self-contained file that compiles for every target
// with nothing beside it. The compiler links the target processor's image into the generated
// binary (see CLAUDE.md).
//
// Every binary is built with the LLVM backend, because kcov reads the line tables LLVM writes;
// the line tables of Zig's own backend give kcov no lines to count. scripts/test-coverage.sh runs
// each binary under kcov.
//

const std = @import("std");

const stack_guard = @import("src/lib/stack-guard.zig");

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

    const runtime_images = add_runtime_images(b, optimize);

    const compiler = b.addExecutable(.{
        .name = "jsn",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    compiler.stack_size = stack_guard.compiler_stack_size;
    add_runtime_libraries(b, compiler.root_module, runtime_images);
    add_url_syntax(b, compiler.root_module);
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
    add_runtime_libraries(b, unit_tests.root_module, runtime_images);
    add_url_syntax(b, unit_tests.root_module);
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
    _ = link_zlib(b, runtime_tests, false);
    _ = link_brotli(b, runtime_tests, false);
    _ = link_zstd(b, runtime_tests, false);
    _ = link_hdr_histogram(b, runtime_tests, false);
    _ = link_md4c(b, runtime_tests, false);
    _ = link_tomlc17(b, runtime_tests, false);
    _ = link_libyaml(b, runtime_tests, false);
    _ = link_expat(b, runtime_tests, false);
    b.installArtifact(runtime_tests);
    const test_step = b.step("test", "Run every unit test of the compiler and the runtime.");
    test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);
    add_test_file_step(b, target, optimize, runtime_images);
    // `zig build runtime-packages` installs only the two runtime packages, in lib/, for CI's job
    // that builds them for every other job.
    const packages_step = b.step("runtime-packages", "Build only the two runtime packages, into lib/.");
    packages_step.dependOn(&b.addInstallFile(runtime_images.x86_64, "lib/jsn-runtime-x86_64").step);
    packages_step.dependOn(&b.addInstallFile(runtime_images.aarch64, "lib/jsn-runtime-aarch64").step);
    add_runtime_graph_check(b, runtime_images);
}

//
// Makes `zig build`, in a debug build, compare src/runtime/graph.zon, the listing of what each
// part of the runtime needs, with the x86_64 runtime package's real references, and fail naming
// both ends of each link the two disagree on (src/check-runtime-graph.zig,
// docs/runtime-graph.md). The check changes nothing. `zig build runtime-graph` prints the graph
// the package holds, which is how the file was made and how a person sees what to write.
//
pub fn add_runtime_graph_check(b: *std.Build, runtime_images: RuntimeImages) void {
    const checker = b.addExecutable(.{
        .name = "check-runtime-graph",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/check-runtime-graph.zig"),
            .target = b.graph.host,
            .optimize = .Debug,
        }),
        .use_llvm = true,
    });
    const print = b.addRunArtifact(checker);
    print.addArg("print");
    print.addFileArg(runtime_images.x86_64);
    print.addDirectoryArg(b.path("src/runtime"));
    const print_step = b.step("runtime-graph", "Print the graph of the runtime's parts that the x86_64 runtime package holds.");
    print_step.dependOn(&print.step);
    if (!runtime_images.describes_graph) return;
    const check = b.addRunArtifact(checker);
    check.addArg("check");
    check.addFileArg(runtime_images.x86_64);
    check.addDirectoryArg(b.path("src/runtime"));
    check.addFileArg(b.path("src/runtime/graph.zon"));
    check.expectExitCode(0);
    b.getInstallStep().dependOn(&check.step);
    const check_step = b.step("check-runtime-graph", "Compare src/runtime/graph.zon with the runtime package's references.");
    check_step.dependOn(&check.step);
}

//
// Registers the test-file step, which builds and runs the unit tests of the
// test files -Dtest-files names, comma separated, or the one test file
// -Dtest-file names, in one test binary, so fixing a handful of files' tests
// compiles those files and what they import instead of every test in the
// compiler and the runtime. -Dtest-filter narrows the run to the tests whose
// names hold the text. A file that imports the runtime libraries gets them,
// as the full unit tests do, because compiler tests link them; a build
// whose files do not import them does not wait for the runtime images.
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
    if (any_file_imports(b, paths.items, "runtime_libraries")) {
        add_runtime_libraries(b, root_module, runtime_images);
    }
    if (any_file_imports(b, paths.items, "url_syntax")) {
        add_url_syntax(b, root_module);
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
    _ = link_zlib(b, file_tests, false);
    _ = link_brotli(b, file_tests, false);
    _ = link_zstd(b, file_tests, false);
    _ = link_hdr_histogram(b, file_tests, false);
    _ = link_md4c(b, file_tests, false);
    _ = link_tomlc17(b, file_tests, false);
    _ = link_libyaml(b, file_tests, false);
    _ = link_expat(b, file_tests, false);
    step.dependOn(&b.addRunArtifact(file_tests).step);
}

//
// Returns whether a file `paths` names, or a file one imports by a relative
// path, imports the module `module_name`, for the test-file step: only then
// does the test binary get it, so a build whose files do not import the
// runtime libraries does not wait for the runtime images.
//
pub fn any_file_imports(b: *std.Build, paths: []const []const u8, module_name: []const u8) bool {
    var seen = std.StringHashMap(void).init(b.allocator);
    const text = b.fmt("@import(\"{s}\")", .{module_name});
    for (paths) |path| {
        if (file_imports(b, &seen, path, text)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether the file `path` names, or a file it imports by a relative
// path, holds `text`. Files seen are not read again, so import cycles end.
//
pub fn file_imports(
    b: *std.Build,
    seen: *std.StringHashMap(void),
    path: []const u8,
    text: []const u8,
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
    if (std.mem.indexOf(u8, source, text) != null) {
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
        if (file_imports(b, seen, resolved, text)) {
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
// Gives `module`, the compiler's root module or a unit test binary's, the import
// runtime_libraries: src/runtime-libraries.zig, which embeds the two runtime library images as
// its imports jsn-runtime-x86_64 and jsn-runtime-aarch64. So the compiler carries both inside
// itself and needs no file beside it, and the tests link the same images it does.
//
pub fn add_runtime_libraries(
    b: *std.Build,
    module: *std.Build.Module,
    runtime_images: RuntimeImages,
) void {
    const libraries = b.createModule(.{
        .root_source_file = b.path("src/runtime-libraries.zig"),
        .target = module.resolved_target,
        .optimize = module.optimize,
    });
    libraries.addAnonymousImport("jsn-runtime-x86_64", .{ .root_source_file = runtime_images.x86_64 });
    libraries.addAnonymousImport("jsn-runtime-aarch64", .{ .root_source_file = runtime_images.aarch64 });
    module.addImport("runtime_libraries", libraries);
}

//
// Gives `module`, the compiler's root module or a unit test binary's, the import
// url_syntax: src/runtime/url-syntax.zig, the runtime's code for the text of
// URLs, which the module resolver reads URL specifiers with. It is a module of
// its own, so the compiler's tests do not run the runtime's.
//
pub fn add_url_syntax(b: *std.Build, module: *std.Build.Module) void {
    module.addAnonymousImport("url_syntax", .{
        .root_source_file = b.path("src/runtime/url-syntax.zig"),
        .target = module.resolved_target,
        .optimize = module.optimize,
    });
}

//
// The two runtime library images, one for x86_64 targets and one for aarch64 targets, which
// build.zig embeds in the compiler. The compiler places the target processor's segments in
// every executable it writes for that processor.
//
pub const RuntimeImages = struct {
    //
    // The x86_64 library image, for x86_64-linux, x86_64-macos and x86_64-windows.
    //
    x86_64: std.Build.LazyPath,

    //
    // The aarch64 library image, for aarch64-linux and aarch64-macos.
    //
    aarch64: std.Build.LazyPath,

    //
    // Whether these are the plain debug packages that src/runtime/graph.zon describes, which
    // the runtime graph check compares it with: not the test version of -Dcheck-left-out, not
    // an optimized build, whose inlining hides links, and not CI's handed-in packages, which the
    // job that built them checked.
    //
    describes_graph: bool = false,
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
// settings; for a unit test binary for the host. It is built with the optimization of the
// artifact it links into, so a debug build has a debug zlib (CLAUDE.md, "Debug builds for every
// test"), with Zig's undefined-behaviour checks for C left off (sanitize_c), since zlib's C is
// not built for them.
//
pub fn link_zlib(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const resolved = artifact.root_module.resolved_target.?;
    const target = resolved.result;
    const module = b.createModule(.{
        .target = resolved,
        .optimize = artifact.root_module.optimize orelse .Debug,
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
    // A runtime image gets each function and each piece of data in a section of its own, so the
    // linker keeps only those a program reaches (docs/tree-shaking.md).
    const flags: []const []const u8 = if (image and stack_check_of(target.cpu.arch))
        &.{ "-std=c11", "-ffunction-sections", "-fdata-sections", "-fstack-clash-protection" }
    else if (image)
        &.{ "-std=c11", "-ffunction-sections", "-fdata-sections" }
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
    return library;
}

//
// brotli's C files, as node's deps/brotli/brotli.gyp lists them: the common code, the decoder and
// the encoder.
//
pub const brotli_sources = [_][]const u8{
    "c/common/constants.c",
    "c/common/context.c",
    "c/common/dictionary.c",
    "c/common/platform.c",
    "c/common/shared_dictionary.c",
    "c/common/transform.c",
    "c/dec/bit_reader.c",
    "c/dec/decode.c",
    "c/dec/huffman.c",
    "c/dec/prefix.c",
    "c/dec/state.c",
    "c/dec/static_init.c",
    "c/enc/backward_references.c",
    "c/enc/backward_references_hq.c",
    "c/enc/bit_cost.c",
    "c/enc/block_splitter.c",
    "c/enc/brotli_bit_stream.c",
    "c/enc/cluster.c",
    "c/enc/command.c",
    "c/enc/compound_dictionary.c",
    "c/enc/compress_fragment.c",
    "c/enc/compress_fragment_two_pass.c",
    "c/enc/dictionary_hash.c",
    "c/enc/encode.c",
    "c/enc/encoder_dict.c",
    "c/enc/entropy_encode.c",
    "c/enc/fast_log.c",
    "c/enc/histogram.c",
    "c/enc/literal_cost.c",
    "c/enc/memory.c",
    "c/enc/metablock.c",
    "c/enc/static_dict.c",
    "c/enc/static_dict_lut.c",
    "c/enc/static_init.c",
    "c/enc/utf8_util.c",
};

//
// zstd's C files, as node's deps/zstd/zstd.gyp lists them.
//
pub const zstd_sources = [_][]const u8{
    "lib/common/debug.c",
    "lib/common/entropy_common.c",
    "lib/common/fse_decompress.c",
    "lib/compress/fse_compress.c",
    "lib/compress/huf_compress.c",
    "lib/decompress/huf_decompress.c",
    "lib/common/pool.c",
    "lib/common/threading.c",
    "lib/common/xxhash.c",
    "lib/common/zstd_common.c",
    "lib/common/error_private.c",
    "lib/compress/hist.c",
    "lib/compress/zstd_compress.c",
    "lib/compress/zstd_compress_literals.c",
    "lib/compress/zstd_compress_sequences.c",
    "lib/compress/zstd_compress_superblock.c",
    "lib/compress/zstd_double_fast.c",
    "lib/compress/zstd_fast.c",
    "lib/compress/zstd_lazy.c",
    "lib/compress/zstd_ldm.c",
    "lib/compress/zstd_opt.c",
    "lib/compress/zstd_preSplit.c",
    "lib/compress/zstdmt_compress.c",
    "lib/decompress/zstd_ddict.c",
    "lib/decompress/zstd_decompress.c",
    "lib/decompress/zstd_decompress_block.c",
};

//
// Links brotli, built unmodified from the release build.zig.zon fetches, into `artifact` as a
// static library, for node:zlib's BrotliEncoder and BrotliDecoder handles (docs/zlib.md), with
// node's settings. See link_c_library for the C library brotli calls into.
//
pub fn link_brotli(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("brotli", .{}).path("");
    return link_c_library(b, artifact, image, "brotli", release, &brotli_sources, &.{release.path(b, "c/include")}, &.{}, &.{});
}

//
// Links zstd, built unmodified from the release build.zig.zon fetches, into `artifact` as a
// static library, for node:zlib's ZstdCompress and ZstdDecompress handles (docs/zlib.md), with
// node's defines but ZSTD_MULTITHREAD: the runtime is single-threaded (docs/worker-threads.md),
// so zstd is built without its worker threads, as docs/zlib.md records.
//
pub fn link_zstd(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("zstd", .{}).path("");
    return link_c_library(b, artifact, image, "zstd", release, &zstd_sources, &.{release.path(b, "lib")}, &.{
        .{ "XXH_NAMESPACE", "ZSTD_" },
        .{ "ZSTD_DISABLE_ASM", "1" },
    }, &.{});
}

//
// HdrHistogram_c's C file, as node's deps/histogram/histogram.gyp lists it.
//
pub const hdr_histogram_sources = [_][]const u8{
    "src/hdr_histogram.c",
};

//
// Links HdrHistogram_c, built unmodified from the release build.zig.zon fetches, into
// `artifact` as a static library, for the native histograms of node:internal/histogram and
// node:perf_hooks (docs/perf-hooks.md). HDR_DISABLE_AVX2, the library's own switch, leaves out
// its AVX2 scan, which picks itself at run time with __builtin_cpu_supports and so needs
// compiler-rt's processor model, which the freestanding image has no way to fill in; the
// scalar scan it falls back to gives the same values. Each function gets a section of its own,
// so the image's linker drops hdr_percentiles_print and its line formatting, which call
// fprintf and snprintf, as node never calls them. The C library functions it does call are
// calloc, free, log, ceil, sqrt and pow; node-histogram.zig supplies pow to the image.
//
pub fn link_hdr_histogram(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("hdr_histogram", .{}).path("");
    return link_c_library(b, artifact, image, "hdr-histogram", release, &hdr_histogram_sources, &.{release.path(b, "include")}, &.{
        .{ "HDR_DISABLE_AVX2", "1" },
    }, &.{ "-ffunction-sections", "-fdata-sections" });
}

//
// The source files of libyaml's parser, without its emitter, its document loader and its tests.
//
pub const libyaml_sources = [_][]const u8{
    "src/api.c",
    "src/parser.c",
    "src/reader.c",
    "src/scanner.c",
};

//
// Compiles the unmodified libyaml release into `artifact` for Bun.YAML.parse, with the version its
// own build defines, and _POSIX_C_SOURCE for string.h to declare strdup. src/runtime/libc.zig
// supplies the C library functions its parser calls. The functions that read and write files are
// dropped by the linker, as the runtime never calls them.
//
pub fn link_libyaml(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("libyaml", .{}).path("");
    return link_c_library(b, artifact, image, "libyaml", release, &libyaml_sources, &.{release.path(b, "include")}, &.{
        .{ "YAML_VERSION_MAJOR", "0" },
        .{ "YAML_VERSION_MINOR", "2" },
        .{ "YAML_VERSION_PATCH", "5" },
        .{ "YAML_VERSION_STRING", "\"0.2.5\"" },
        .{ "_POSIX_C_SOURCE", "200809L" },
    }, &.{ "-ffunction-sections", "-fdata-sections" });
}

//
// The source file of tomlc17, without its tests and its C++ header.
//
pub const tomlc17_sources = [_][]const u8{
    "src/tomlc17.c",
};

//
// Compiles the unmodified tomlc17 release into `artifact` for Bun.TOML.parse. In a runtime image
// its snprintf and vsnprintf are those of link_printf's library, under that library's names, and
// src/runtime/libc.zig supplies the other C library functions toml_parse calls. The functions
// that read files are dropped by the linker, as the runtime never calls them.
//
pub fn link_tomlc17(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("tomlc17", .{}).path("");
    const image_macros = [_][2][]const u8{
        .{ "snprintf", "snprintf_" },
        .{ "vsnprintf", "vsnprintf_" },
    };
    const host_macros = [_][2][]const u8{};
    var macros: []const [2][]const u8 = &host_macros;
    if (image) {
        macros = &image_macros;
    }
    return link_c_library(b, artifact, image, "tomlc17", release, &tomlc17_sources, &.{}, macros, &.{});
}

//
// The source file of eyalroz/printf.
//
pub const printf_sources = [_][]const u8{
    "src/printf/printf.c",
};

//
// Compiles the unmodified eyalroz/printf release into a runtime image, which has no C library,
// for tomlc17's calls of snprintf and vsnprintf. Its default configuration is used.
//
pub fn link_printf(b: *std.Build, artifact: *std.Build.Step.Compile) *std.Build.Step.Compile {
    const release = b.dependency("printf", .{}).path("");
    return link_c_library(b, artifact, true, "printf", release, &printf_sources, &.{release.path(b, "src")}, &.{}, &.{});
}

//
// The source files of expat's library that every build of it has, without its command line tool,
// its tests and its random sources.
//
pub const expat_sources = [_][]const u8{
    "lib/xmlparse.c",
    "lib/xmlrole.c",
    "lib/xmltok.c",
};

//
// Compiles the unmodified expat release into `artifact` for Bun.XML.parse. The settings expat's
// own build writes to expat_config.h are given as macros, so that header is empty: general and
// parameter entities, 1,024 bytes of context for messages and little-endian text. In a runtime
// image the hash salt comes from getentropy, which src/runtime/libc.zig supplies from the
// platform's random source, as it does the other C library functions expat calls. On Windows
// expat always takes the salt of a unit test binary from rand_s, so that binary has its source.
//
pub fn link_expat(b: *std.Build, artifact: *std.Build.Step.Compile, image: bool) *std.Build.Step.Compile {
    const release = b.dependency("expat", .{}).path("");
    const config = b.addWriteFiles();
    _ = config.add("expat_config.h", "");
    var sources: []const []const u8 = &expat_sources;
    if (image) {
        sources = &(expat_sources ++ .{"lib/random_getentropy.c"});
    } else if (artifact.rootModuleTarget().os.tag == .windows) {
        sources = &(expat_sources ++ .{"lib/random_rand_s.c"});
    }
    return link_c_library(b, artifact, image, "expat", release, sources, &.{
        release.path(b, "lib"),
        config.getDirectory(),
    }, &.{
        .{ "XML_STATIC", "1" },
        .{ "XML_GE", "1" },
        .{ "XML_DTD", "1" },
        .{ "XML_NS", "1" },
        .{ "XML_CONTEXT_BYTES", "1024" },
        .{ "BYTEORDER", "1234" },
        .{ if (image) "HAVE_GETENTROPY" else "XML_POOR_ENTROPY", "1" },
    }, &.{});
}

//
// The source files of md4c's parser and of its table of entities, without its HTML renderer.
//
pub const md4c_sources = [_][]const u8{
    "src/md4c.c",
    "src/entity.c",
};

//
// Compiles the unmodified md4c release into `artifact` for Bun.markdown (docs/bun-markdown.md).
// In a runtime image src/runtime/libc.zig supplies the C library functions it calls.
//
pub fn link_md4c(
    b: *std.Build,
    artifact: *std.Build.Step.Compile,
    image: bool,
) *std.Build.Step.Compile {
    const release = b.dependency("md4c", .{}).path("");
    return link_c_library(b, artifact, image, "md4c", release, &md4c_sources, &.{}, &.{}, &.{});
}

//
// Builds a C library from `sources` under `root` into `artifact` as a static library, with the
// optimization of `artifact`, so a debug build has debug C libraries (CLAUDE.md, "Debug builds for
// every test"), and Zig's undefined-behaviour checks for C left off (sanitize_c), with NDEBUG, as
// node's release build compiles it, and `extra_flags` added to its compiler flags. brotli and zstd call a few C library
// functions: malloc, calloc and free, which node's custom allocators keep them from calling but
// which they still name, exit, which brotli's encoder calls when an allocation fails, and log2.
// For a runtime image (`image` true) the C is compiled for the image's freestanding target with
// the image's settings and the declarations of Zig's own bundled musl headers, and
// src/runtime/libc.zig supplies those functions; for a unit test binary it is compiled for the
// host with the host's C library.
//
pub fn link_c_library(
    b: *std.Build,
    artifact: *std.Build.Step.Compile,
    image: bool,
    name: []const u8,
    root: std.Build.LazyPath,
    sources: []const []const u8,
    includes: []const std.Build.LazyPath,
    macros: []const [2][]const u8,
    extra_flags: []const []const u8,
) *std.Build.Step.Compile {
    const resolved = artifact.root_module.resolved_target.?;
    const target = resolved.result;
    const module = b.createModule(.{
        .target = resolved,
        .optimize = artifact.root_module.optimize orelse .Debug,
        .pic = true,
        .single_threaded = true,
        .stack_protector = false,
        .red_zone = if (image) false else null,
        .strip = true,
        .unwind_tables = if (image) .none else null,
        .sanitize_c = .off,
        .link_libc = if (image) null else true,
    });
    for (includes) |include| module.addIncludePath(include);
    module.addCMacro("NDEBUG", "1");
    for (macros) |macro| module.addCMacro(macro[0], macro[1]);
    var flags: std.ArrayList([]const u8) = .empty;
    flags.append(b.allocator, "-std=c11") catch @panic("out of memory");
    flags.appendSlice(b.allocator, extra_flags) catch @panic("out of memory");
    if (image) {
        // Each function and each piece of data in a section of its own, so the linker keeps only
        // those a program reaches (docs/tree-shaking.md).
        flags.appendSlice(b.allocator, &.{ "-ffunction-sections", "-fdata-sections" }) catch @panic("out of memory");
        // The image's target is freestanding, which has no C library headers, so the
        // declarations come from the musl headers Zig bundles for the processor, the processor's
        // own directory first, as Zig orders them for a musl target.
        const headers = b.graph.zig_lib_directory.join(b.allocator, &.{ "libc", "include" }) catch @panic("out of memory");
        const arch_headers = b.fmt("{s}/{s}-linux-musl", .{ headers, @tagName(target.cpu.arch) });
        const generic_headers = b.fmt("{s}/generic-musl", .{headers});
        flags.appendSlice(b.allocator, &.{ "-isystem", arch_headers, "-isystem", generic_headers }) catch @panic("out of memory");
        // Stack probes on x86_64 images, for the reason stack_check_of gives.
        if (stack_check_of(target.cpu.arch)) flags.append(b.allocator, "-fstack-clash-protection") catch @panic("out of memory");
    }
    module.addCSourceFiles(.{
        .root = root,
        .files = sources,
        .flags = flags.items,
    });
    const library = b.addLibrary(.{
        .name = b.fmt("{s}-{s}-{s}", .{ name, @tagName(target.cpu.arch), if (image) "image" else "host" }),
        .linkage = .static,
        .root_module = module,
    });
    artifact.root_module.linkLibrary(library);
    for (includes) |include| artifact.root_module.addIncludePath(include);
    return library;
}

//
// Compiles the runtime in src/runtime/ into the two runtime packages and returns their paths. Each
// package (src/lib/runtime-pack.zig) is the runtime for one processor cut into nodes, one per
// function, piece of data and string, with the links and relocations between them, so jsn's
// linker can keep only what a program reaches (docs/tree-shaking.md). It is made in three steps:
// the runtime is compiled to a static library with compiler-rt bundled in, every function and
// every piece of data in a section of its own; `zig ld.lld -r` joins it and the C libraries it
// uses into one relocatable object, taking from each C library only the files the runtime calls
// into, as a static link does; and pack-runtime (src/pack-runtime.zig) turns that object into the
// package. The runtime, its C libraries and pack-runtime are built with `optimize`, the
// optimization -Doptimize gives the compiler: debug for plain `zig build`, which every test uses,
// and ReleaseSafe for the performance tests' build (CLAUDE.md, "Debug builds for every test"). The
// options keep the code free of anything an operating system would have to
// supply: no thread-local storage (single-threaded), no stack protector (it reads a canary from
// thread-local storage), stack checking on x86_64, so a large frame touches each of its pages in
// order and the guard page of a Windows stack grows it instead of being jumped over (see
// stack_check_of), no red zone (the runtime switches stacks), x18 left alone on aarch64 (macOS
// owns it) and the baseline x86_64 processor. Its code is position-independent, as the linker
// places it at any address.
//
pub fn add_runtime_images(b: *std.Build, optimize: std.builtin.OptimizeMode) RuntimeImages {
    // -Dcheck-left-out builds the test version of the runtime, which defines in place of each
    // member the linker left out one that stops the program when it is read, so a run of the
    // tests shows a reference tree shaking missed (docs/tree-shaking.md, "Testing").
    const check_left_out = b.option(bool, "check-left-out", "Build the runtime that stops a program which reads a member the linker left out") orelse false;
    // -Dgc-stress=<n> builds the runtime that runs a whole collection before every n-th heap
    // allocation and overwrites the cells each sweep frees, so a value the collector cannot reach
    // is freed and spoiled at once and the program shows it (docs/garbage-collection.md,
    // "Testing the collector"). 1 collects at every allocation.
    const gc_stress_interval = b.option(u32, "gc-stress", "Build the runtime that collects before every n-th heap allocation and spoils freed cells") orelse 0;
    const flavor: RuntimeFlavor = .{ .check_left_out = check_left_out, .gc_stress_interval = gc_stress_interval };
    if (check_left_out or gc_stress_interval != 0) {
        return .{
            .x86_64 = __add_runtime_images_image(b, .x86_64, optimize, flavor),
            .aarch64 = __add_runtime_images_image(b, .aarch64, optimize, flavor),
        };
    }
    // CI builds the two packages once, in the job that the build of every other job waits for,
    // and hands them to the rest in the folder JSN_RUNTIME_PACKAGES names, since they are the same
    // files whatever machine builds them: the runtime is built for freestanding targets
    // (docs/testing.md, "CI").
    if (b.graph.environ_map.get("JSN_RUNTIME_PACKAGES")) |directory| {
        return .{
            .x86_64 = .{ .cwd_relative = b.pathJoin(&.{ directory, "jsn-runtime-x86_64" }) },
            .aarch64 = .{ .cwd_relative = b.pathJoin(&.{ directory, "jsn-runtime-aarch64" }) },
        };
    }
    return .{
        .x86_64 = __add_runtime_images_image(b, .x86_64, optimize, flavor),
        .aarch64 = __add_runtime_images_image(b, .aarch64, optimize, flavor),
        .describes_graph = optimize == .Debug,
    };
}

//
// The test versions a runtime image can be built as: the shipped runtime has neither.
//
pub const RuntimeFlavor = struct {
    //
    // Stop a program that reads a member the linker left out (-Dcheck-left-out).
    //
    check_left_out: bool,

    //
    // Collect before every n-th heap allocation and spoil freed cells, or 0 for never
    // (-Dgc-stress).
    //
    gc_stress_interval: u32,
};

//
// Compiles the runtime image for one processor and returns the path of the emitted file.
//
pub fn __add_runtime_images_image(b: *std.Build, cpu_arch: std.Target.Cpu.Arch, optimize: std.builtin.OptimizeMode, flavor: RuntimeFlavor) std.Build.LazyPath {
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
    const image = b.addLibrary(.{
        .name = b.fmt("jsn-runtime-{s}", .{@tagName(cpu_arch)}),
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/runtime/runtime.zig"),
            .target = b.resolveTargetQuery(query),
            .optimize = optimize,
            .single_threaded = true,
            .stack_protector = false,
            .stack_check = stack_check_of(cpu_arch),
            .red_zone = false,
            .strip = true,
            .pic = true,
            .unwind_tables = .none,
            // Frame pointers keep the chain through the runtime's frames walkable, so the
            // call sites of Error.prepareStackTrace reach the compiled frames below a runtime
            // call (docs/call-sites.md).
            .omit_frame_pointer = false,
        }),
        .linkage = .static,
        .use_llvm = true,
    });
    const options = b.addOptions();
    options.addOption(bool, "check_left_out", flavor.check_left_out);
    options.addOption(u32, "gc_stress_interval", flavor.gc_stress_interval);
    image.root_module.addOptions("jsn_options", options);
    image.bundle_compiler_rt = true;
    image.link_function_sections = true;
    image.link_data_sections = true;
    const libraries = [_]*std.Build.Step.Compile{
        link_zlib(b, image, true),
        link_brotli(b, image, true),
        link_zstd(b, image, true),
        link_hdr_histogram(b, image, true),
        link_md4c(b, image, true),
        link_tomlc17(b, image, true),
        link_libyaml(b, image, true),
        link_printf(b, image),
        link_expat(b, image, true),
    };
    const join = b.addSystemCommand(&.{ b.graph.zig_exe, "ld.lld", "-r", "-o" });
    const object = join.addOutputFileArg(b.fmt("jsn-runtime-{s}.o", .{@tagName(cpu_arch)}));
    join.addArg("--whole-archive");
    join.addArtifactArg(image);
    join.addArg("--no-whole-archive");
    for (libraries) |library| join.addArtifactArg(library);
    const pack = b.addRunArtifact(runtime_packer(b, optimize));
    pack.addFileArg(object);
    return pack.addOutputFileArg(b.fmt("jsn-runtime-{s}", .{@tagName(cpu_arch)}));
}

//
// Returns pack-runtime (src/pack-runtime.zig) built for the machine that runs the build, made once
// and shared by both processors' packages.
//
pub fn runtime_packer(b: *std.Build, optimize: std.builtin.OptimizeMode) *std.Build.Step.Compile {
    if (packer_cache) |packer| return packer;
    const packer = b.addExecutable(.{
        .name = "pack-runtime",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/pack-runtime.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
        .use_llvm = true,
    });
    packer_cache = packer;
    return packer;
}

//
// pack-runtime once runtime_packer has made it.
//
var packer_cache: ?*std.Build.Step.Compile = null;


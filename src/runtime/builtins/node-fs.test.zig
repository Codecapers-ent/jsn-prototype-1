//
// Tests node-fs.zig: glob pattern matching, the system error table, flag text
// reading, the constants of each system, path joining and parent folders, and
// watcher snapshot comparison. The file operations themselves are covered by
// the examples and smoke tests against node, and the platform layer's own
// tests cover the system calls.
//

const std = @import("std");
const node_fs = @import("node-fs.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");

const testing = std.testing;

test "glob segments match stars, questions, classes and braces" {
    try testing.expect(node_fs.glob_segment_matches("*.txt", "note.txt"));
    try testing.expect(!node_fs.glob_segment_matches("*.txt", "note.md"));
    try testing.expect(node_fs.glob_segment_matches("a?c", "abc"));
    try testing.expect(!node_fs.glob_segment_matches("a?c", "ac"));
    try testing.expect(node_fs.glob_segment_matches("[a-c]x", "bx"));
    try testing.expect(!node_fs.glob_segment_matches("[!a-c]x", "bx"));
    try testing.expect(node_fs.glob_segment_matches("[!a-c]x", "zx"));
    try testing.expect(node_fs.glob_segment_matches("*.{js,ts}", "main.ts"));
    try testing.expect(node_fs.glob_segment_matches("*.{js,ts}", "main.js"));
    try testing.expect(!node_fs.glob_segment_matches("*.{js,ts}", "main.zig"));
    try testing.expect(node_fs.glob_segment_matches("exact", "exact"));
    try testing.expect(!node_fs.glob_segment_matches("exact", "exact2"));
    try testing.expect(node_fs.glob_segment_matches("*", ""));
}

test "glob paths match double stars across segments" {
    try testing.expect(node_fs.glob_path_matches("**/*.txt", "a/b/c.txt"));
    try testing.expect(node_fs.glob_path_matches("**/*.txt", "c.txt"));
    try testing.expect(!node_fs.glob_path_matches("*.txt", "a/c.txt"));
    try testing.expect(node_fs.glob_path_matches("src/**/main.js", "src/main.js"));
    try testing.expect(node_fs.glob_path_matches("src/**/main.js", "src/a/b/main.js"));
    try testing.expect(!node_fs.glob_path_matches("src/*.js", "src/a/main.js"));
    try testing.expect(node_fs.glob_path_matches("./*.md", "readme.md"));
    try testing.expect(node_fs.glob_path_matches("a/b", "a/b"));
    try testing.expect(!node_fs.glob_path_matches("a/b", "a/c"));
}

test "error names carry each system's errno" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    try testing.expectEqual(@as(i32, 2), node_fs.errno_of(rt, "ENOENT"));
    try testing.expectEqual(@as(i32, 21), node_fs.errno_of(rt, "EISDIR"));
    const entry = node_fs.error_name_of(rt, 2);
    try testing.expect(entry != null);
    try testing.expectEqualStrings("ENOENT", entry.?.name);
    rt.platform.os = .macos;
    try testing.expectEqual(@as(i32, 63), node_fs.errno_of(rt, "ENAMETOOLONG"));
    try testing.expect(node_fs.error_name_of(rt, 9999) == null);
    rt.platform.os = .linux;
}

test "windows error codes map to node error names" {
    var errno_value: i32 = 0;
    try testing.expectEqualStrings("ENOENT", node_fs.windows_error_name(2, &errno_value));
    try testing.expectEqual(@as(i32, 2), errno_value);
    try testing.expectEqualStrings("EEXIST", node_fs.windows_error_name(183, &errno_value));
    try testing.expectEqualStrings("ENOTDIR", node_fs.windows_error_name(267, &errno_value));
    try testing.expectEqualStrings("UNKNOWN", node_fs.windows_error_name(9999, &errno_value));
}

test "flag numbers read in the running system's values" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    const read_write = node_fs.flags_of_number(rt, 2 | 64 | 512);
    try testing.expect(read_write.bits & platform_module.file_open_read != 0);
    try testing.expect(read_write.bits & platform_module.file_open_write != 0);
    try testing.expect(read_write.bits & platform_module.file_open_create != 0);
    try testing.expect(read_write.bits & platform_module.file_open_truncate != 0);
    const append = node_fs.flags_of_number(rt, 1 | 1024);
    try testing.expect(append.bits & platform_module.file_open_append != 0);
    try testing.expect(append.bits & platform_module.file_open_read == 0);
}

test "constants differ by system where the systems differ" {
    const linux = node_fs.constants_for(.linux);
    const macos = node_fs.constants_for(.macos);
    const windows = node_fs.constants_for(.windows);
    try testing.expectEqual(@as(i64, 64), linux.o_creat);
    try testing.expectEqual(@as(i64, 512), macos.o_creat);
    try testing.expectEqual(@as(i64, 256), windows.o_creat);
    try testing.expectEqual(@as(i64, 65536), linux.o_directory);
}

test "path joining and parents follow the separator" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // The system is changed only to read the values of that system; the host system
    // is put back before the runtime is given back, because giving it back unmaps
    // its memory through the platform of the system it names.
    const host_os = rt.platform.os;
    defer rt.platform.os = host_os;
    rt.platform.os = .linux;
    const gpa = runtime_state.system_allocator(rt);
    var joined = node_fs.join_path_bytes(rt, "/tmp/folder", "note.txt");
    defer joined.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder/note.txt", joined.items);
    var joined_slash = node_fs.join_path_bytes(rt, "/tmp/folder/", "note.txt");
    defer joined_slash.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder/note.txt", joined_slash.items);
    var parent = node_fs.parent_path_bytes(rt, "/tmp/folder/note.txt");
    defer parent.deinit(gpa);
    try testing.expectEqualStrings("/tmp/folder", parent.items);
    var root_parent = node_fs.parent_path_bytes(rt, "/note.txt");
    defer root_parent.deinit(gpa);
    try testing.expectEqualStrings("/", root_parent.items);
    var no_parent = node_fs.parent_path_bytes(rt, "note.txt");
    defer no_parent.deinit(gpa);
    try testing.expectEqual(@as(usize, 0), no_parent.items.len);
}

test "export names hold node order without exists" {
    try testing.expectEqualStrings("appendFile", node_fs.export_names[0]);
    try testing.expectEqualStrings("promises", node_fs.export_names[node_fs.export_names.len - 1]);
    for (node_fs.export_names) |name| {
        try testing.expect(!std.mem.eql(u8, name, "exists"));
    }
    try testing.expectEqualStrings("access", node_fs.promises_export_names[0]);
    try testing.expectEqualStrings(
        "constants",
        node_fs.promises_export_names[node_fs.promises_export_names.len - 1],
    );
}

# The runtime graph

`src/runtime/graph.zon` lists what each part of the runtime needs: the other parts its code refers to and the built-in members it names by text. `zig build` checks the file against the runtime's real references, so the file always says why each part of the runtime goes into a program, and a change that adds or cuts a link shows in the file's diff. This is stage 3 of [tree-shaking.md](tree-shaking.md). The linker does not read the file yet: it follows the runtime package's references itself (stage 4 is where the linker follows the graph).

## Reading the file

```zig
.{
    .{
        .part = "startup",
        .needs = .{
            "builtins/console",
            "runtime",
        },
    },
    .{
        .part = "builtins/json",
        .needs = .{
            "builtins/array",
        },
        .reads = .{
            "toJSON",
        },
    },
}
```

- **A part** is a source file of `src/runtime/`, named by its path without `.zig`, as `builtins/json` for `src/runtime/builtins/json.zig`. Every function and piece of data whose name starts with the file's namespace belongs to it, as `builtins.json.stringify` does. Anything else, such as a constant, a string, the standard library's code, a C library's code or a member's slot, belongs to no part: a link through it counts as a link from the part that reached it to the part it leads to.
- **`needs`** lists the parts whose code or data the part's own code refers to, directly or through code of no part. A built-in area's marker, which `runtime_state.intrinsic` refers to, counts as the file that installs the area.
- **`reads`** lists the names of built-in members that the part's code names by text, as `key_of(rt, "toJSON")` does. The linker keeps a member when a kept part reads its name, as [tree-shaking.md](tree-shaking.md) describes.
- **`startup`** lists every part that starting a program reaches, from `jsn_runtime_start`, so every program holds them. No other entry repeats one of them.
- Entries are sorted by part, and each list is sorted, one name to a line, so a diff shows exactly which link changed. A part that needs nothing outside startup and reads nothing has no entry.

The file is ZON, which the Zig standard library reads (`std.zon`), so the check needs no YAML library. The plan in [tree-shaking.md](tree-shaking.md) named YAML; ZON keeps the same layout.

## The check

`zig build`, in a debug build, runs `check-runtime-graph` (`src/check-runtime-graph.zig`, a build tool that never goes into `jsn`) on the x86_64 runtime package it has just built. The tool works out the graph from the package's nodes and relocations and compares it with the file. It changes nothing. It fails the build and names both ends of each link that differs:

- **`<part> needs <other>, which the file does not list`.** The code made a new reference. If the link is meant, add `<other>` to the part's `needs`. If it is not, take the reference out of the code: often a lookup by number or by text that could be narrowed, as [tree-shaking.md](tree-shaking.md) describes.
- **`<part> reads <name>, which the file does not list`.** The part now names a member by text. Add it to `reads`, or make the text a label (`runtime_state.label`) when it only labels output.
- **`<part> lists <other> under needs, but the runtime holds no such reference`.** A link was cut in the code. Take the line out of the file.
- **`<part> is listed twice`.** Keep one entry.

Only the debug build is checked: an optimized build inlines functions into their callers, which hides links, and the test version of `-Dcheck-left-out` and CI's handed-in packages are not the packages the file describes (`describes_graph` in `build.zig`). The aarch64 package has the same parts and links; only x86_64's is read, to keep the check to one package.

A namespace of the standard library that is also a runtime file's name, such as `heap`, counts as that file, so the file's entry also holds what that part of the standard library refers to.

## Seeing what the file should say

```sh
zig build runtime-graph
```

prints the graph the package holds, in the file's form. The file was made by writing that output to `src/runtime/graph.zon` once. After that a person edits the file, entry by entry, and nothing rewrites it: copy only the lines the check names.

## Commits

The `commit-msg` hook (`.githooks/commit-msg`, which `scripts/install-hooks.sh` links into a clone) refuses a commit that changes the file unless its message has a line

```
Graph: <part>: <what changed and why>
```

for each part whose entry the commit adds, changes or takes out. The commit that adds the file has one line `Graph: all: <why>` instead. A commit that leaves the file as it is, and a merge whose file is one of its parents', pass. [scripts/test-commit-msg-hook.sh](../scripts/test-commit-msg-hook.md), one of the smoke tests, checks the hook in a scratch repository.

## Where the code is

| Piece | Where |
| --- | --- |
| The check and `print` | `src/check-runtime-graph.zig`, with its tests in `src/check-runtime-graph.test.zig` |
| The build steps | `add_runtime_graph_check` in `build.zig` |
| The strings a node refers to | `string_text` and `is_string_node` in `src/lib/runtime-shake.zig` |
| The commit hook | `.githooks/commit-msg` |

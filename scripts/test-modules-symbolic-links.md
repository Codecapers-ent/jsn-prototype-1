# test-modules-symbolic-links.sh

A smoke test of modules reached through symbolic links. It makes a folder of modules under `tmp/`, with a link to a folder, a link to a file and an entry module that is itself a link, runs each entry with node v26 and compares it with the executable jsn makes of it, as the other smoke tests do. The links are made as the test runs, because git checks a link out as a plain file on Windows.

It checks that a module reached through a link and through its own path runs once and is named by its own path, for `import`, `import()` with a specifier worked out as the program runs, `require` and `require.resolve`, and that a package is found beside the real file. It checks that a file named by its absolute path, by a `file:` URL and by a relative path is one module as well. On Windows it asks Git Bash for the system's own links, and where the system does not allow them, node and jsn both have a module for each copy. [docs/module-formats.md](../docs/module-formats.md) explains how the compiler follows links.

```sh
zig build
scripts/test-modules-symbolic-links.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `smoke_test_compare_with_node` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each program, and exits with code 1 when any fails.

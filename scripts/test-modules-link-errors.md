# test-modules-link-errors.sh

A smoke test of link errors in modules. It checks each entry module in `examples/modules/link-errors` against node, live. Each entry imports a name that does not resolve to a binding, so the program fails to link before any module runs:

- `missing-export.js` imports a name that the module does not export.
- `ambiguous-star-export.js` imports a name that the module gets from two `export *` declarations, from two modules that each export it, so the name is ambiguous.
- `circular-re-export.js` imports a name that two modules re-export from each other, so resolving it goes round in a circle.

Three entries resolve every name and are refused for their import attributes, as [docs/import-attributes.md](../docs/import-attributes.md) explains:

- `static-json-without-type.js` imports a JSON file without `with { type: "json" }`.
- `static-other-attribute.js` imports a module with attributes other than `type`.
- `static-type-for-javascript.js` re-exports from a JavaScript module with the type `json`.

`static-unknown-extension.js` resolves its name and is refused for the extension of the file it imports, `.txt`, as [docs/module-formats.md](../docs/module-formats.md#deciding-a-files-format) explains.

node v26 runs each entry as an ES module from the folder. It finds the error when it links the modules, so it must exit with a code other than 0, print nothing on standard output, since no module runs, not even one that the entry imports, and print a `SyntaxError`, or a `TypeError` with an `ERR_IMPORT_ATTRIBUTE_` or `ERR_UNKNOWN_FILE_EXTENSION` code, on standard error. jsn finds the same errors when it compiles the program, so the given compiler must exit with a code other than 0 and write no executable. The outputs of node and jsn are not compared byte for byte, since node reports the error when the program runs and jsn when it is compiled. No stored output is read, so the folder holds only the `.js` files.

Only the `.js` files directly in the folder are entries. The modules in `lib/` are what the entries import: run alone, each either links, or fails for the same reason as the entry that imports it.

```sh
zig build
scripts/test-modules-link-errors.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `smoke_test_require_node`, `smoke_test_run_with_time_limit` and `smoke_test_make_work_directory` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It needs node v26 on the `PATH`. It prints `PASS` for each entry with the first line jsn printed, or `FAIL` with what went wrong, and goes on after a failure. It exits with code 0 and prints `PASS` when every entry fails to link under both node and jsn, and exits with code 1 and prints `FAIL` with the number of failed entries otherwise.

[test-smoke.sh](test-smoke.md) runs this script with every other smoke test. Given the folder `examples/modules/link-errors` itself, `test-smoke.sh` would compare each module with node byte for byte, which fails for a link error, so check this folder with this script.

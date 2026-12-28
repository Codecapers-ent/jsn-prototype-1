# Import attributes of import()

`import(specifier, options)` takes import attributes in its second argument, as in `import("./data.json", { with: { type: "json" } })`. jsn checks them as node v26 does: first the engine's checks of the argument, which V8 makes, then node's loader's checks of the attributes against the module's format, which `lib/internal/modules/esm/assert.js` makes, and only when node's loader cache does not already hold the module under the same type.

The code is in `src/runtime/import-attributes.zig`, with its tests in `import-attributes.test.zig`. `examples/modules/dynamic-import-errors/import-attribute-errors.js` checks the behaviour against node in the smoke tests.

## The steps of an import() call

```mermaid
flowchart TD
    call["import(specifier, options)"] --> tostring["ToString(specifier), computed specifiers only"]
    tostring --> read["read_import_attributes(options)"]
    read --> find{"module compiled in?"}
    find -- no --> notfound["reject: Cannot find module"]
    find -- yes --> cached{"has_job: job cached under this type?"}
    cached -- yes --> evaluate["evaluate the module"]
    cached -- no --> validate["validate_attributes"]
    validate --> mark["mark_job: make the jobs"]
    mark --> evaluate
```

Every step that throws rejects the promise with what it threw, and nothing after it runs.

1. **The specifier.** A computed specifier is converted to a string first (`dynamic_import_specifier` in `exports-elements.zig`), as ECMA-262's EvaluateImportCall does. A string literal needs no conversion.
2. **Reading the attributes.** `read_import_attributes` follows V8's `Isolate::GetImportAttributesFromArgument`. `undefined` gives no attributes, and anything else that is not an object throws `TypeError: The second argument to import() must be an object`. It reads `options.with`; `undefined` gives no attributes, and anything else that is not an object throws `TypeError: The 'with' option must be an object`. It then lists the own string keys of that object and asks each for its descriptor, keeping the enumerable ones, before it reads any value, and reads each value in turn, throwing `TypeError: Import attribute value must be a string` at the first that is not a string. Symbols are left out, and the keys stay in the object's own order, which V8 does not sort. The result is a dense array of keys and values, kept as a JavaScript array so the garbage collector, which scans native stacks conservatively, sees every value.
3. **Finding the module.** A specifier that names no compiled-in module rejects as before, so a missing module wins over wrong attributes, as node's resolve runs before its load.
4. **The loader cache.** node's `ModuleLoader` keeps one job per module URL and `type` attribute (`loadCache`), and only `defaultLoad`, which runs for a module without a job, checks the attributes. `has_job` asks whether the module's record holds a job under the type of these attributes. A job can only have passed the checks under the type the module's format takes, `json` for a JSON module and none for any other, so jsn keeps one job state per module (`job` in `ModuleRecord`), and a cached module is imported with any extra attributes unchecked, as in node.
5. **Checking the attributes.** `validate_attributes` is node's `validateAttributes`: any key other than `type` throws `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED`. A module's format comes from its file name, as node's `defaultGetFormat` gives it: `.json` needs `type: "json"`, and its absence throws `ERR_IMPORT_ATTRIBUTE_MISSING`; a built-in module, a CommonJS module and an ES module take no type; a TypeScript file (`.ts`, `.mts`, `.cts`) has no entry in node's `formatTypeMap`, so its type is not checked. A wrong type goes to `handle_invalid_type`, node's `handleInvalidType`: `validateString`, then `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED` for a type node does not support and `ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE` for `json` on a module that is not JSON. `text` is supported only under node's `--experimental-import-text`, which a jsn program has no command line for.
6. **Making the jobs.** `mark_job` makes the module's job, and for the evaluation phase the jobs of every module it imports statically, as `ModuleJobSync.syncLink` does: the job is in the cache while its imports get theirs, so a cycle finds it; a module that cannot load (`module_flag_failed_resolution` or `module_flag_failed_syntax`) gets no job, the jobs on the way to it are taken out again, and those made before it stay. A module that only failed to link has its job, as node's linking makes jobs before it instantiates.
7. **Evaluating.** The rest is as before: a module that cannot run rejects with its error, and any other is evaluated, as [runtime-abi.md](runtime-abi.md#import) explains.

`import.source()` has no options. Its load still checks the empty attributes, so a JSON module rejects with `ERR_IMPORT_ATTRIBUTE_MISSING` before the source phase error, and it makes a source phase job, which a later `import()` links (`Job.source`). A source phase job whose linking fails stays in the cache, as `syncLink` leaves a job that was there before.

## Which modules have jobs before any import()

- **The entry module.** `mark_entry`, called from `runtime.zig` before the entry module is evaluated, makes the jobs of an ES module entry and of everything it imports. node runs a CommonJS entry module with its CommonJS loader, which makes no job, so `module_flag_commonjs` leaves it out. The compiler sets that flag on a module it compiled from a CommonJS file (`is_commonjs` on the lowered module, set by `__compile_lower_wrapped`, written by `module_flags` in `linker.zig`).
- **A require of an ES module.** `mark_required`, called from `require_from_inner` in `node-commonjs.zig`, makes the jobs of a required ES module and what it imports, as node's `require(esm)` loads it with the ES module loader. A required CommonJS module, JSON file or built-in module gets none, since node's CommonJS loader loads them.
- **The modules that define globals** are run by the runtime, not imported, so they have no job.

## node's errors

The attribute errors are node's own classes from `lib/internal/errors.js`, made by jsn's `node:internal/errors` (`node-errors.zig`): `ERR_IMPORT_ATTRIBUTE_MISSING` and `ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE` are message templates, and `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED` has its own message function. They are reached through the module's `codes` export. A module whose code calls `import()` or `import.source()` sets `uses_dynamic_import` while it is lowered (`lower_import_call`), and the compiler then adds `node:internal/errors` to the program as a dynamic import (`__compile_load_import_errors`), so the runtime finds it by its path. The module runs only when an error is made. Its errors print as node's, `TypeError [ERR_IMPORT_ATTRIBUTE_MISSING]: ...`, with the error's `code`.

## Departures from node

- **A TypeScript module under a second type.** node keys its cache by the `type` attribute, so a TypeScript module, whose type is not checked, imported once without a type and once with `type: "json"` gets two jobs and runs twice, giving two namespaces. A jsn program holds one instance of each module, so the second import gives the same module.
- **Static import attributes** are not checked: jsn reads `with { type: "json" }` in a static import but does not reject a JSON file imported statically without it, nor an attribute other than `type`. A static import counts as a job under the type its module's format takes.
- **The imports of a module that cannot run.** A module that failed to link has no requests in its record, so the jobs node's linking makes for the modules it imports are not made; a later `import()` of one of them with an attribute other than `type` is checked, where node finds its job.

## Things to know

- The types of the other data files, such as `yaml` and `csv`, are in [data-imports.md](data-imports.md#naming-the-type).
- Change the order of the checks only to follow V8 or node: the tests in `language/expressions/dynamic-import/import-attributes` of the JavaScript conformance checklist, and the example, check it.
- A new format with its own type, such as `text`, needs an entry in `ValidType` and in `valid_type_of`, and its job key in `has_job`.

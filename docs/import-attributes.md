# Import attributes

`import(specifier, options)` takes import attributes in its second argument, as in `import("./data.json", { with: { type: "json" } })`. jsn checks them as node v26 does: first the engine's checks of the argument, which V8 makes, then node's loader's checks of the attributes against the module's format, which `lib/internal/modules/esm/assert.js` makes, and only when node's loader cache does not already hold the module under the same type.

A static `import` or `export ... from` takes them after its specifier, as in `import data from "./data.json" with { type: "json" }`, and the compiler makes the loader's checks for it, as [Static imports](#static-imports) explains.

The code is in `src/runtime/import-attributes.zig`, with its tests in `import-attributes.test.zig`, and in `src/lib/compiler.zig` (`__compile_check_attributes`). In the smoke tests, `import-attribute-errors.js` and `static-attribute-failures.js` in `examples/modules/dynamic-import-errors`, `examples/modules/dynamic-import/typescript-types.js` and the three `static-*.js` entries of `examples/modules/link-errors` check the behaviour against node.

## The steps of an import() call

```mermaid
flowchart TD
    call["import(specifier, options)"] --> tostring["ToString(specifier), computed specifiers only"]
    tostring --> read["read_import_attributes(options)"]
    read --> find{"module compiled in?"}
    find -- no --> notfound["reject: Cannot find module"]
    find -- yes --> instance["instance_of: the TypeScript module of this type"]
    instance --> cached{"has_job: job cached under this type?"}
    cached -- yes --> evaluate["evaluate the module"]
    cached -- no --> validate["validate_attributes"]
    validate --> mark["mark_job: make the jobs"]
    mark --> evaluate
```

Every step that throws rejects the promise with what it threw, and nothing after it runs.

1. **The specifier.** A computed specifier is converted to a string first (`dynamic_import_specifier` in `exports-elements.zig`), as ECMA-262's EvaluateImportCall does. A string literal needs no conversion.
2. **Reading the attributes.** `read_import_attributes` follows V8's `Isolate::GetImportAttributesFromArgument`. `undefined` gives no attributes, and anything else that is not an object throws `TypeError: The second argument to import() must be an object`. It reads `options.with`; `undefined` gives no attributes, and anything else that is not an object throws `TypeError: The 'with' option must be an object`. It then lists the own string keys of that object and asks each for its descriptor, keeping the enumerable ones, before it reads any value, and reads each value in turn, throwing `TypeError: Import attribute value must be a string` at the first that is not a string. Symbols are left out, and the keys stay in the object's own order, which V8 does not sort. The result is a dense array of keys and values, kept as a JavaScript array so the garbage collector, which scans native stacks conservatively, sees every value.
3. **Finding the module.** A specifier that names no compiled-in module rejects as before, so a missing module wins over wrong attributes, as node's resolve runs before its load.
4. **The module of the type.** `instance_of` picks, for a TypeScript file, the module compiled for this `type`, as [A TypeScript file under several types](#a-typescript-file-under-several-types) explains. Any other file has one module.
5. **The loader cache.** node's `ModuleLoader` keeps one job per module URL and `type` attribute (`loadCache`), and only `defaultLoad`, which runs for a module without a job, checks the attributes. `has_job` asks whether the module's record holds a job under the type of these attributes. A job can only have passed the checks under the type the module's format takes, `json` for a JSON module and none for any other but a TypeScript file, which has a module for each type, so jsn keeps one job state per module (`job` in `ModuleRecord`), and a cached module is imported with any extra attributes unchecked, as in node.
6. **Checking the attributes.** `validate_attributes` is node's `validateAttributes`: any key other than `type` throws `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED`. A module's format comes from its file name, as node's `defaultGetFormat` gives it: `.json` needs `type: "json"`, and its absence throws `ERR_IMPORT_ATTRIBUTE_MISSING`; a built-in module, a CommonJS module and an ES module take no type; a TypeScript file (`.ts`, `.mts`, `.cts`) has no entry in node's `formatTypeMap`, so its type is not checked. A wrong type goes to `handle_invalid_type`, node's `handleInvalidType`: `validateString`, then `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED` for a type node does not support and `ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE` for `json` on a module that is not JSON. `text` is supported only under node's `--experimental-import-text`, which a jsn program has no command line for.
7. **Making the jobs.** `mark_job` makes the module's job, and for the evaluation phase the jobs of every module it imports statically, as `ModuleJobSync.syncLink` does: the job is in the cache while its imports get theirs, so a cycle finds it; a module that cannot load (`module_flags_failed_load`) gets no job, the jobs on the way to it are taken out again, and those made before it stay. A module that only failed to link has its job, as node's linking makes jobs before it instantiates. The record of a module that cannot run lists as its requests the modules node's loader has loaded by the time it fails (`__compile_loaded_modules`), so their jobs are made too.
8. **Evaluating.** The rest is as before: a module that cannot run rejects with its error, and any other is evaluated, as [runtime-abi.md](runtime-abi.md#import) explains.

`import.source()` has no options. Its load still checks the empty attributes, so a JSON module rejects with `ERR_IMPORT_ATTRIBUTE_MISSING` before the source phase error, and it makes a source phase job, which a later `import()` links (`Job.source`). A source phase job whose linking fails stays in the cache, as `syncLink` leaves a job that was there before.

## Which modules have jobs before any import()

- **The entry module.** `mark_entry`, called from `runtime.zig` before the entry module is evaluated, makes the jobs of an ES module entry and of everything it imports. node runs a CommonJS entry module with its CommonJS loader, which makes no job, so `module_flag_commonjs` leaves it out. The compiler sets that flag on a module it compiled from a CommonJS file (`is_commonjs` on the lowered module, set by `__compile_lower_wrapped`, written by `module_flags` in `linker.zig`).
- **A require of an ES module.** `mark_required`, called from `require_from_inner` in `node-commonjs.zig`, makes the jobs of a required ES module and what it imports, as node's `require(esm)` loads it with the ES module loader. A required CommonJS module, JSON file or built-in module gets none, since node's CommonJS loader loads them.
- **The modules that define globals** are run by the runtime, not imported, so they have no job.

## Static imports

node checks the attributes of a static import as it loads the module that holds it, so the compiler does. The parsers pass each request's attributes to the compiler with its specifier (`request_attributes` in `syntax-tree.zig`), sorted by key, the order V8 gives them to node's loader in. A specifier with other attributes is a request of its own (`add_attributed_request` in `lower-context.zig`).

`__compile_check_attributes` is `validateAttributes` on the module's path. What it refuses is kept on the import (`FoundImport.refusal`), and becomes an error only when the loader would check the import, that is, when no module loaded before it left a job under the same type. `__compile_walk_load` works that out: it goes through a module's static imports depth first, in order, as `ModuleJobSync.syncLink` does, and stops at the first missing file, syntax error or refused import.

- **In what the entry module imports statically,** a refused import is a compile error at its specifier: for a `.json` file with no type, "An import of a JSON file needs `with { type: "json" }` after the file's path", and one message each for an attribute other than `type`, a type node does not support and a type the module's format does not take.
- **In what an `import()` loads,** the module may be in the loader by the time the call runs, since another `import()` can have loaded it, and node then checks nothing. So an import with an attribute that is refused only beside the right `type`, or beside none where none is needed, is no failure at compile time but a condition (`LoadCondition` in `compiler.zig`). The importing module's record holds its conditions in front of its failure message (`module_flag_conditions`, read by `LoadConditions` in `program-info.zig`): which static request it is, which module it names and what the error says. `mark_requests` checks each one as it comes to that request, as `ModuleJobSync.syncLink` does, and when the module has no job `make_job` throws the error. A module that failed to load has the conditions met on the way to its failure in the same place, counted in the modules loaded before it.
- **In a module only `import()` or `require` reaches,** it makes the module a failure of kind `attributes` ([front-end.md](front-end.md#modules-that-cannot-run)). Its message holds the path of the module that was imported and the attributes, which `throw_failed_attributes` runs `validate_attributes_of_path` on, so the error is node's own.

A file wins its JSON error only once its attributes pass, as node reads the text after the check.

## A TypeScript file under several types

node's loader keys its cache by URL and `type`, and does not check the type of a TypeScript file, so an ES module in TypeScript runs once for each type it is imported with, giving a namespace each time. The compiler loads such a file once for each type a static import or an `import()` writes out as a string (`written_import_type` in `lower-expressions.zig`): the key of the file in `LoadState` is its path, a zero byte, the query and the fragment it is imported with, another zero byte and the type (`__compile_module_key`), and what follows the path is in the module's record (`ModuleInfo.instance_address`), where `instance_of` finds it.

- A `type` worked out as the program runs finds the module of that type when some import writes the type out. Otherwise jsn would have to compile the file while the program runs, so the `import()` rejects with an `EvalError` that says so.
- A CommonJS module in TypeScript runs once under every type, since node's CommonJS loader runs it, and each type gets a namespace of its own around the one `module.exports`. The worker that finds that a file with a type is CommonJS lowers no code for it: `__compile_lower_alias` makes a module that imports the same file without a type and gives its exports (`lower_alias_module` in `native-module.zig`), so the file's code is in the program once. When a type worked out as the program runs has no such module, `instance_of` gives the file's own namespace.

## node's errors

The attribute errors are node's own classes from `lib/internal/errors.js`, made by jsn's `node:internal/errors` (`node-errors.zig`): `ERR_IMPORT_ATTRIBUTE_MISSING` and `ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE` are message templates, and `ERR_IMPORT_ATTRIBUTE_UNSUPPORTED` has its own message function. They are reached through the module's `codes` export. A module whose code calls `import()` or `import.source()` sets `uses_dynamic_import` while it is lowered (`lower_import_call`), and the compiler then adds `node:internal/errors` to the program as a dynamic import (`__compile_load_import_errors`), so the runtime finds it by its path. The module runs only when an error is made. Its errors print as node's, `TypeError [ERR_IMPORT_ATTRIBUTE_MISSING]: ...`, with the error's `code`.

## Departures from node

- **A type worked out as the program runs,** when no import writes it out, gives an `EvalError`, as above.

## Things to know

- The types of the other data files, such as `yaml` and `csv`, are in [data-imports.md](data-imports.md#naming-the-type).
- Change the order of the checks only to follow V8 or node: the tests in `language/expressions/dynamic-import/import-attributes` of the JavaScript conformance checklist, and the example, check it.
- A new format with its own type, such as `text`, needs an entry in `ValidType` and in `valid_type_of`, and its job key in `has_job`.

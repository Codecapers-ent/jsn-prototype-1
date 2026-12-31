# The runtime ABI and modules at run time

Compiled code and the runtime meet at a fixed interface: the functions the runtime exports, how a value is laid out, how a throw is signalled, and the records the linker writes for the runtime to read. The runtime is compiled on its own into one library image per processor, the compiler carries both images inside itself, and it links the target processor's library into the generated binary, which holds no compiler code. This doc explains that interface, the runtime state behind it, and how the runtime links and evaluates the program's modules. [code-generation.md](code-generation.md) explains the compiler's side, and [runtime.md](runtime.md) gives the overview of the runtime.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/runtime.zig` | The root of the runtime image: `jsn_runtime_start`, `run_program` and the `Uncaught` report. |
| `src/runtime/exports.zig` | Most of the functions compiled code calls, each a thin wrapper over the runtime's own functions. |
| `src/runtime/exports-elements.zig` | The exports for private names, `super` property references, tagged template objects, `arguments` objects and `import()` of a computed specifier. |
| `src/runtime/bigint-exports.zig`, `src/runtime/regexp-exports.zig` | The export for BigInt literals and the one for regular expression literals. |
| `src/runtime/value.zig` | The NaN-boxed value and its tags. |
| `src/runtime/function-info.zig` | The `FunctionInfo` record of a compiled function and the signature every function has. |
| `src/runtime/program-info.zig` | The `ProgramInfo`, `ModuleInfo` and `ExportInfo` records, and the relocations that slide them. |
| `src/runtime/runtime-state.zig` | The `Runtime` struct, the one state of a running program, and the `Thrown` error. |
| `src/runtime/realm.zig` | Creates the runtime state and its realm. |
| `src/runtime/module-records.zig` | The module graph at run time: linking, evaluation, `import()`, `import.meta`. |
| `src/runtime/module-resolution.zig` | What a specifier worked out as the program runs names, as node's loader resolves it. |
| `src/runtime/data-url.zig` | The type and the text of a `data:` URL, for the runtime and the compiler. |
| `src/runtime/import-attributes.zig` | The import attributes of `import()`: reading the second argument, node's attribute checks and the loader cache in front of them. |
| `src/runtime/module-namespace.zig` | Module namespace objects. Their exported names are kept as property keys, so a name that is an array index, as `export { a as "0" }` gives, is its index key and `ns[0]` finds it. |

## Calling the runtime

Every runtime function compiled code calls has a name that starts with `jsn_`, is exported from the runtime image under that name and uses the C calling convention of the target (SysV on x86-64, AAPCS64 on aarch64; the Windows platform layer converts at its own edge). The linker finds each name in the runtime package's symbol table, and a name the package doesn't export is a compile error. There are 130 such functions besides `jsn_runtime_start`: 114 in `exports.zig`, 14 in `exports-elements.zig` and one each for BigInt and regular expression literals.

- **The first argument** is always the `*Runtime`. Compiled functions receive it too and pass it on, so the runtime needs no global variable to find its state.
- **Values** are 64-bit NaN-boxed words, passed and returned in general-purpose registers. [runtime.md](runtime.md#values) gives the tags.
- **Bytes and lists** are passed as pairs: an address and a length for WTF-8 bytes, such as a string constant, or a count and an address for a list of values, such as call arguments. `bytes_of` and `values_of` turn the pair back into a slice.
- **Throwing.** A function that throws stores the thrown value in `Runtime.pending_exception` and returns the exception value, special payload 5. Compiled code compares every result that can be the exception value and jumps to its handler. Inside the runtime, a function that can throw returns the Zig error `Thrown` instead, and each export turns `Thrown` into the exception value at the edge.
- **Groups.** The exports fall into a few groups: operators and conversions (`jsn_add`, `jsn_strict_equal`, `jsn_typeof`, `jsn_to_property_key`), properties (`jsn_get_property`, `jsn_set_property`, `jsn_define_method`), objects and arrays (`jsn_object_create`, `jsn_array_append_spread`, `jsn_object_rest`), functions and classes (`jsn_function_create`, `jsn_call`, `jsn_construct`, `jsn_super_call`, `jsn_initialize_fields`, `jsn_class_create`), exceptions (`jsn_throw`, `jsn_catch`, `jsn_throw_uninitialized`), globals (`jsn_get_global`, `jsn_typeof_global`), environments (`jsn_environment_create`, `jsn_function_environment`), modules (`jsn_module_namespace`, `jsn_import_meta`, `jsn_module_await`, `jsn_dynamic_import`, and `jsn_native_module_evaluate:` followed by a module path, one per native built-in module, which that module's body calls to fill its export cells, as [node-modules.md](node-modules.md) explains), iteration (`jsn_get_iterator`, `jsn_iterator_step`, `jsn_iterator_close_completion`, `jsn_for_in_step`), coroutines (`jsn_await`, `jsn_yield`, `jsn_yield_delegate`, `jsn_generator_start`), literals (`jsn_string_constant`) and non-strict mode (`jsn_non_strict_this`, `jsn_set_global_non_strict`, `jsn_set_property_non_strict`, `jsn_set_super_property_non_strict`, `jsn_delete_property_non_strict`, `jsn_delete_global`, `jsn_arguments_create_mapped`, and for the `with` statement `jsn_with_object`, `jsn_with_lookup`, `jsn_with_get`, `jsn_with_get_non_strict`, `jsn_with_set` and `jsn_with_set_non_strict`, which [strict-mode.md](strict-mode.md) explains).

### The function signature

Every compiled function and every native built-in has one signature, `CompiledFunction`:

```zig
fn (runtime: *Runtime, callee: u64, this: u64, argument_count: u64, arguments: [*]const u64, new_target: u64) callconv(.c) u64
```

`callee` is the function object being called, so a function reads its closure environment, home object and slots from it. `new_target` is undefined for a plain call. The result is the return value or the exception value. Because built-ins have the same signature, `invoke_code` calls both kinds the same way, and the stack check in [stack-limits.md](stack-limits.md) covers both.

## The records the linker writes

The linker writes a `ProgramInfo` record into the executable's data and passes its address to `jsn_runtime_start`, as the fourth of its six arguments: the operating system number, the imports table address, the runtime image's base address, the `ProgramInfo` address, and the argument and environment addresses, which on Linux are the initial stack address and zero, on macOS the argument and environment tables dyld passed, and on Windows zero and zero. [executables.md](executables.md#starting-the-program) explains how the startup stub puts them in registers. Every address in these records is a link-time address. `apply_relocations` adds the load slide, the image's actual base minus its linked base, to every slot the relocation table lists, before anything else reads them. The slide is 0 on Linux and Windows, where executables load at their linked address, and non-zero on macOS. [executables.md](executables.md#starting-the-program) explains the startup that leads here.

```mermaid
flowchart LR
    program["ProgramInfo<br>module count, global cells,<br>relocations, linked image base"] --> modules["ModuleInfo per module,<br>in load order"]
    modules --> instantiate["FunctionInfo<br>of instantiate"]
    modules --> body["FunctionInfo<br>of the body"]
    modules --> requests["Indexes of the modules<br>it imports statically"]
    modules --> exports["ExportInfo per exported name"]
    exports --> cells["Program global cell<br>or another module's namespace"]
```

- **ProgramInfo.** The module count, the address and count of the program's global cells, the address and count of the relocations, and the address the linker placed the runtime image at. The global cells are 8-byte words, zero at start, which hold every top-level binding of every module, every string constant cache and the modules' namespace cells. The collector marks them all as roots.
- **ModuleInfo.** One per module, in load order, the entry module first: its instantiate and body `FunctionInfo` records, a flag for a module with top-level `await`, its path, the indexes of the modules it imports statically, in source order, its `ExportInfo` records, and, for a TypeScript module imported with a `type` attribute, that type. The modules only `import()` or `require` reaches that cannot run follow the modules that run, each with no code, a failure flag and a failure message, as [Modules that cannot run](#modules-that-cannot-run) explains.
- **ExportInfo.** One per exported name, resolved by the compiler's module linker through re-exports and `export *`: the name, a kind, a module index and a slot. The kind is `export_kind_global`, a program global cell whose index is the slot, or `export_kind_namespace`, the namespace of the module the index names.
- **FunctionInfo.** One per compiled function, written by lowering: its code address, kind, flags, `length`, module index and name. [code-generation.md](code-generation.md#functions-and-closures) gives the layout. The kind decides whether a function can be constructed, how it binds `this` and whether it runs on a coroutine: the 17 kinds are normal, arrow, method, getter, setter, generator, async, async generator, async arrow, base and derived class constructors, class field initializer, generator, async and async generator methods, module body and async module body. Only normal functions and class constructors can be called with `new`.

## The runtime state

`jsn_runtime_start` sets up the platform layer, applies the relocations, then `create_runtime` maps one `Runtime` struct straight from the platform and fills it in. Everything that lives as long as the program lives there:

- the platform, the system memory allocator and the garbage-collected heap;
- the pending exception, and `pending_is_return`, which marks the pending completion as a generator's `return()` rather than a throw;
- the native stack base the collector scans to, the running coroutine and the pool of free coroutine stacks;
- the realm's intrinsic objects, the well-known symbols and the interned common names, each an array indexed by an enum, so a built-in reaches `Array.prototype` or the name `length` with one load;
- the intern table, the `Symbol.for` registry, the job queue, the timers, the immediates and the loop's clock;
- the unhandled rejections, the module records and the `ProgramInfo`;
- `native_depth` and `inspect_depth`, which stop runaway recursion inside the runtime and circular structures in `console.log`;
- the process global's hooks, `signal_hook` among them, which the event loop calls once per delivered signal with the signal number, and `signal_listeners`, the count of signal listeners that keeps the loop alive. Both have defaults in the `Runtime` struct, so the literal that creates the runtime need not name them.

Then `create_runtime` sets up system memory and the heap, interns the common names, makes the well-known symbols and installs every built-in area on the realm. [builtin-internals.md](builtin-internals.md) explains how an area is installed.

## Modules at run time

`run_program` links the modules, evaluates the entry module and runs the event loop. `module-records.zig` keeps one `ModuleRecord` per module with the fields of the specification's Cyclic Module Record: the status (`linked`, `evaluating`, `evaluating_async`, `evaluated`), the DFS indexes, the cycle root, the async evaluation order, the pending async dependency count, the async parent modules, the top-level promise and the evaluation error. It also keeps the namespace object and the `import.meta` object once made, and the text of the top-level `await` the body last waited at.

### Linking

The compiler resolved every import ahead of time, so an imported binding is the exporting module's own global cell and nothing needs to be resolved at run time. `link_modules` runs each module's instantiate function in load order. The instantiate function gives each of the module's own cells its first value (the empty value for `let`, `const` and `class`, so a read before the declaration throws), creates the module's hoisted functions and fills its namespace cell. An exception there is reported as uncaught.

### Evaluation

`evaluate` follows the specification's Evaluate, and `inner_module_evaluation` its InnerModuleEvaluation: a depth-first walk of the static imports that finds strongly connected components, so cycles evaluate once and in the specification's order. A module with no top-level `await` and no asynchronous dependency runs its body as a plain call, after the modules it imports.

```mermaid
stateDiagram-v2
    [*] --> linked
    linked --> evaluating: InnerModuleEvaluation reaches it
    evaluating --> evaluated: synchronous body ran
    evaluating --> evaluating_async: has top-level await or waits for one
    evaluating_async --> evaluated: body promise settles and dependents run
```

A module body with top-level `await` has the kind async module body and runs on a coroutine like an async function. `execute_async_module` starts it and adds reactions to its promise. When it settles, `async_module_fulfilled` resolves the module's capability and, through `gather_available_ancestors`, runs every waiting parent whose last pending dependency it was, in async evaluation order. `async_module_rejected` records the error on the module and every waiting ancestor and rejects their capabilities. A module whose evaluation threw keeps its error, and every later evaluation of it rejects with that error.

`evaluate` returns the promise of the entry module's top-level capability. After the event loop runs out of work, `run_program` reports that promise's rejection as uncaught. If it is still pending, a top-level `await` never settled: `append_unsettled_top_level_awaits` writes node's warning for each module still waiting, with the line and caret that `jsn_module_await` kept, and the program exits with code 13.

### Namespaces

`namespace_of` makes a module's namespace object on first use: no prototype, not extensible, its exported names as interned strings sorted by UTF-16 code units, and `Symbol.toStringTag` `"Module"`. A string key reads the export's live value from its global cell, or another module's namespace for `export * as ns`, every time it is read. A binding still empty throws `ReferenceError: Cannot access '<name>' before initialization`. `name in namespace` answers from the names alone, without reading the binding.

### import()

- **A string literal.** The compiler loads and compiles every file an `import("...")` with a string literal names, so the call knows the module's index. `dynamic_import` evaluates the module and returns a promise for its namespace. A module that another module's evaluation has begun gives its namespace at once, as [front-end.md](front-end.md#modules-that-cannot-run) explains with the order the promises settle in. The call passes the index, and the importing module's index and the specifier with it. When the compiler found no file, the specifier is looked for as a computed one is, so the promise rejects with node's error for it.
- **A computed specifier.** `jsn_dynamic_import_specifier` converts the specifier to a string, rejecting the promise if that throws, then reads the import attributes, and calls `find_import` in `module-resolution.zig`, which resolves the specifier as node's loader does: `defaultResolve` of `lib/internal/modules/esm/resolve.js`, translated in `node-package-json.zig` and `node-esm-resolve.zig`, with the package.json files and the files that are on the disk as the program runs, and the hint of node's errors from its CommonJS loader, in `node-cjs-resolve.zig`. The URL it gives names a module compiled into the program, by its path or, for a `data:` URL, by the URL (`index_of_path`), and a file that was compiled in counts as a file whether or not it is still on the disk. A specifier that resolves to nothing rejects with node's error, and one that names a module node would load and the program does not hold rejects with an `EvalError` (`throw_not_compiled`). So a computed `import()` reaches only modules the compiler saw through a static import or a literal `import()`. All of this code is in a program only when something in it needs a specifier resolved at run time.
- **Import attributes.** Both read the second argument and check the attributes as V8 and node's loader do, before the module is evaluated, as [import-attributes.md](import-attributes.md) explains. A missing module rejects before the attributes of the module are checked, but after the argument itself is.

### Modules that cannot run

A module only `import()` or `require` reaches that the compiler could not load or link, as [front-end.md](front-end.md#modules-that-cannot-run) explains, has a `ModuleInfo` record after the modules that run.

- **The record.** `__write_program_failures` in `linker.zig` writes it: zero instantiate and body fields, no exports, as its requests the modules node's loader has loaded by the time it fails, the module's path, the flag of its kind (`module_flag_failed_resolution`, `module_flag_failed_syntax`, `module_flag_failed_link` or `module_flag_failed_attributes` in `program-info.zig`), `module_flag_failed_import` when the failure is in a module it imports and not in its own text, and the address and length of its message: the compile error after the path, line and column it is at, for refused attributes the strings `FailedAttributes` reads, and for an import that names nothing the length and the path of the importing module and the specifier. A record with `module_flag_conditions`, a module that runs included, has the conditions of its static imports in front of the message, as [import-attributes.md](import-attributes.md) explains. On macOS the path, request, export and message addresses are relocated. `ProgramInfo.module_count` counts these records too, so a computed specifier or a `require` by path finds such a module like any other.
- **Linking.** `link_modules` in `module-records.zig` skips a record that `is_failed` marks, since it has nothing to instantiate.
- **Evaluating.** `evaluate` of such a module gives a promise rejected with what `failure_reason` makes, and `require` throws it: node's import attribute error for refused attributes, the error `throw_failed_resolution` in `module-resolution.zig` gives for an import that names nothing, by resolving it again, and otherwise a `SyntaxError` of its message. node loads such a module again each time and makes a new error, so nothing is kept. A module that ran and threw is another matter: it keeps its `[[EvaluationError]]`, and each `import()` rejects with that one value. `module-records.zig` calls `module-resolution.zig` through a weak slot, `module_records.resolution`. The linker roots `jsn_keep_module_resolution`, which fills it, only for a program with a failure of that kind.

### import.source()

`jsn_dynamic_import_source` and `jsn_dynamic_import_source_specifier`, which converts and resolves a computed specifier as `jsn_dynamic_import_specifier` does, call `dynamic_import_source` in `module-records.zig`. A specifier that names no compiled-in module rejects as `import()` does. The load then checks the call's attributes, of which it has none, so a JSON module rejects with node's `ERR_IMPORT_ATTRIBUTE_MISSING`, as [import-attributes.md](import-attributes.md) explains. A module whose own text could not be read rejects with that error. Any other module, one with a broken import or a link error included, since a source phase import neither loads what the module imports nor links it, rejects with node's `SyntaxError` with the code `ERR_SOURCE_PHASE_NOT_DEFINED` and the message `Source phase import object is not defined for module '<file URL>'`, or the module's `node:` name for a built-in one. The module never runs. A specifier of a module the program does not hold goes to `throw_source_not_compiled`, which gives node's errors for it, as [front-end.md](front-end.md#modules-that-cannot-run) explains.

### import.meta

`import_meta_of` makes the object on first use, with a null prototype and node's properties in node's order: `dirname` and `filename` for a module of a file whose absolute path the compiler knew, `main`, whether the module is the entry module or the one a worker started with, `resolve` and `url`. `url` is the `file://` URL of the module's path as the compiler resolved it, with backslashes turned to slashes and the bytes URLs don't keep percent-escaped, then the query and the fragment the module was imported with (`append_module_url`). That path comes from the command line, so a relative entry path gives a relative path here, written after `file:///`. `import.meta.resolve` (`import_meta_resolve` in `module-resolution.zig`) runs node's resolver on the specifier, so a package name goes through `node_modules` and the `package.json` files, and it gives the URL whether the program holds the module or not, a missing file's included. A program whose code cannot reach it holds neither the function nor the resolver, as [module-formats.md](module-formats.md#import-and-computed-specifiers) explains.

## Things to know

- **Leftover fields.** `ModuleInfo.environment_cell_address` and the `export_kind_binding` kind come from an older design in which a module's bindings lived in a module environment. The linker writes the address as 0 and never writes that kind, because every top-level binding is now a program global cell. `module-namespace.zig` still has a branch for them.
- **Function source.** `FunctionInfo.source_address` can point at the module's source text for `Function.prototype.toString`, but the compiler never embeds a module's source, so it is always 0 for compiled code, and `toString` gives a placeholder such as `function name() { [native code] }`, as [scope.md](scope.md) says.
- **Bare specifiers.** At compile time a bare specifier in a static import or a literal `import()`, such as `"lib.js"`, is read as a path beside the importer, which [front-end.md](front-end.md#module-paths) explains. A computed `import()` of the same string matches nothing, and `import.meta.resolve` throws for it, as for any package that is not there.
- **Stale references.** `exports.zig` and `exports-elements.zig` point to this doc as `runtime-abi.md` in their header comments.

## Adding a runtime function

1. Write the function in the runtime file for its area, returning `Thrown!Value` when it can throw.
2. Export it from `exports.zig` or `exports-elements.zig` as `pub export fn jsn_<name>`, with `*Runtime` first, values as `u64` and bytes or lists as pairs, and turn `Thrown` into the exception value.
3. Call it from lowering by name. The linker finds it in the image's symbol table, so nothing else lists it.
4. Add unit tests for both the function and its export, and an example that reaches it from JavaScript, so the smoke tests compare it with node.

## Tests

Each file here has unit tests in the file of the same name ending in `.test.zig`, which run on the host against a test platform. `module-records.test.zig` has two, for `jsn_module_await` and the unsettled-await warning. Linking, evaluation, cycles, asynchronous modules, namespaces, `import()` and `import.meta` have no unit tests of their own: the examples in `examples/modules/`, such as `cycles`, `evaluation-order`, `dynamic-import`, `dynamic-import-errors`, `import-meta` and `json-modules`, check them in the smoke tests on every platform against node v26. [testing.md](testing.md) explains each kind of test.

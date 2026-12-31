# The front end

The front end is everything the compiler does before lowering: it finds every module of the program, reads each one through the tokenizer and the parser into a syntax tree, works out the scopes of each module and, once every module is loaded, links the modules' imports and exports to each other. [how-it-works.md](how-it-works.md) gives the whole pipeline, and [code-generation.md](code-generation.md) takes over at lowering. This doc explains how the front end works, for someone about to change it.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/lib/compiler.zig` | The driver: the queue of files, the load workers and their messages, JSON modules, load order and the error report. |
| `src/lib/worker-allocator.zig` | The allocator each load worker makes for itself. |
| `src/lib/tokenizer.zig` | The tokenizer, which reads a stream and hands out one token at a time. |
| `src/lib/unicode-identifiers.zig` | The Unicode 17.0 `ID_Start` and `ID_Continue` tables outside ASCII. |
| `src/lib/parser.zig` | The parser's state and the helpers every grammar rule uses. |
| `src/lib/parse-statements.zig` | Statements, blocks and variable declarations: the items of a module, a block or a function body. It hands control flow, functions and classes to the files below. |
| `src/lib/parse-control-flow.zig` | `if`, `switch`, every kind of loop, `break`, `continue` and `try`, with the context and scopes they open. |
| `src/lib/parse-operators.zig` | Expressions from the comma operator down to unary and update expressions: assignment, `yield`, the conditional, binary and logical operators by precedence climbing, `**`, `await`, `++` and `--`. |
| `src/lib/parse-member-call.zig` | Left-hand-side expressions: member access, calls, optional chains in one `ChainExpression`, tagged templates, `new`, `super`, `import()`, `import.meta`, async arrow functions, argument lists and template literals. |
| `src/lib/parse-primary.zig` | Primary expressions: `this`, names, literals, regular expressions, array and object literals, parentheses, function and class expressions, arrow functions, and property names. |
| `src/lib/parse-functions.zig` | Functions, arrow functions and methods: parameters, bodies, their early errors and the context that says where `await`, `yield`, `return`, `super`, `new.target` and `arguments` may stand. |
| `src/lib/parse-classes.zig` | Classes: methods, fields, static blocks and private names, with their early errors. |
| `src/lib/parse-patterns.zig` | Binding patterns, and the step that turns an expression already read into an assignment pattern or parameters once the parser reaches `=` or `=>`. |
| `src/lib/parse-modules.zig` | `import` and `export` declarations, which hand each module specifier to the compiler. |
| `src/lib/parse-scopes.zig` | The early errors that depend on scopes: a name declared twice, an export of an undeclared name and an export name used twice. |
| `src/lib/ts-parser.zig` and the `src/lib/ts-parse-` files | The TypeScript parser: a copy of `parser.zig` and each `parse-` file above, changed to read TypeScript, which shares no code with the JavaScript parser. [The TypeScript parser](#the-typescript-parser) explains it. |
| `src/lib/ts-parse-types.zig` | TypeScript's types, which the TypeScript parser reads and erases. |
| `src/lib/ts-parse-type-declarations.zig` | TypeScript's interfaces and type aliases, which the TypeScript parser reads and erases. |
| `src/lib/ts-parse-ambient.zig` | TypeScript's ambient declarations, which start with `declare`, and which the TypeScript parser reads and erases. |
| `src/lib/ts-parse-enums.zig` | TypeScript's enums, which the TypeScript parser builds into the object TypeScript emits. |
| `src/lib/ts-parse-namespaces.zig` | TypeScript's namespaces, which the TypeScript parser builds into the function TypeScript emits. |
| `src/lib/ts-parse-type-arguments.zig` | The check that decides whether a `<` after an expression starts TypeScript's type arguments, as in `make<string>("a")`, or is the less-than operator. |
| `src/lib/ts-parse-import-aliases.zig` | TypeScript's import aliases, `import a = A.B;`, at the top level of a module and in a namespace's body, which it builds into `var a = A.B;`. |
| `src/lib/ts-parse-elision.zig` | Which import aliases and import declarations the TypeScript compiler leaves out, because nothing reads them as a value; the parser tells it of each alias, import binding, type-only name and reference, and `finish_module` empties the aliases left out. |
| `src/lib/ts-parse-auto-accessors.zig` | TypeScript's auto-accessors, which the TypeScript parser builds into a private field with a getter and a setter. |
| `src/lib/ts-parse-decorators.zig` | TypeScript's decorators, which the TypeScript parser builds into a class that `node:internal/typescript-decorators` decorates, as [typescript-decorators.md](typescript-decorators.md) explains. |
| `src/lib/ts-parse-jsx.zig` | JSX in a `.tsx` file, which the TypeScript parser reads byte by byte with the tokenizer's jsx functions and builds into factory calls, as [typescript-jsx.md](typescript-jsx.md) explains. |
| `src/lib/ts-parse-parameter-properties.zig` | TypeScript's parameter properties, which the TypeScript parser builds into fields set in the constructor. |
| `src/lib/ts-build-nodes.zig` | Builders of the syntax tree nodes the TypeScript parser makes up for the code TypeScript emits, and the rewriting of recorded references. |
| `src/lib/syntax-tree.zig` | The syntax tree: ESTree's node types in three flat lists. |
| `src/lib/scope-analysis.zig` | Scope analysis, which lowering runs first on the whole module. |
| `src/lib/module-linker.zig` | Links the modules' imports, re-exports and namespaces on the calling thread. |
| `src/lib/diagnostic.zig` | `SyntaxError`, `ProgramError`, `SourceLocation` and `Diagnostic`, the shape of every compile error. |
| `src/lib/syntax-tree-printer.zig` | The printer behind `jsn --parse`. |
| `src/lib/chunked-reader.zig` | A stream for the unit tests only, which hands out a few bytes at a time. |

`src/main.zig` reads the command line, opens files on disk for the compiler through a file opener and runs `--parse`. The compiler itself only sees streams and the paths it asks the file opener for.

## Loading a program

`compile` in `compiler.zig` loads every module, puts the modules in load order and hands them to the linker. The calling thread keeps the queue of files. It is the only thread that touches the queue, so nothing in it is locked.

```mermaid
sequenceDiagram
    participant C as Calling thread
    participant J as Jobs queue
    participant W as Load worker
    participant R as Reports queue
    C->>C: Queue the entry file
    loop Until no file waits and no job is out
        C->>J: LoadJob: file index and path
        J->>W: Take a job
        W->>W: Open, tokenize, parse, lower, make machine code
        W->>R: LoadReport: the file's LoadResult
        R->>C: Take a report
        C->>C: Record the outcome, queue each import not seen before
    end
    C->>J: Close, so every worker stops
    C->>C: Put the files in load order
    C->>C: Link the modules and write the executable
```

- **Workers.** `__compile_start_workers` starts up to `--parallel` workers, 10 by default and 256 at most, and no more workers than the machine has CPUs, as concurrent tasks of one `std.Io.Group`. Loading a module is work for a CPU, so a worker past the CPU count only adds its stack, its allocator and its read buffer to the compiler's peak memory and waits for a CPU. If the system can't start them all, it runs with the ones it started. If it starts none, the calling thread loads each file itself through the same functions.
- **Messages.** The calling thread and the workers talk through two queues, `LoadChannels.jobs` and `LoadChannels.reports`, each sized to hold one message for each worker. A `LoadJob` is a file's index and path. A `LoadReport` is the index and a pointer to the worker's `LoadResult`, or null when the worker ran out of memory. The calling thread puts at most one job out for each worker at a time.
- **One file in a worker.** `__compile_load_file` opens the file with the file opener and a 16 KiB read buffer of the worker's own, runs the tokenizer and the parser over the stream, lowers the module, records each file that only an `import("...")` with a string literal names, and makes the module's machine code with `linker.compile_module_code`. The outcome is one of `compiled`, `invalid_syntax`, `missing_runtime_function`, `not_found` or `unreadable`.
- **Imports.** The parser hands each module specifier of a static `import` or `export ... from` to a `ModuleRequestListener` as soon as it reads it. The compiler's listener, `__compile_load_file_on_import`, resolves it and adds it to the file's `LoadResult`. So the imports a file read before a syntax error are still recorded and checked. The calling thread queues the imports when the worker's report comes back, after the whole file is compiled, so a module's imports start loading once the module itself is done.
- **Each file once.** `__compile_queue_file` keeps a map from path to file index, so a file that many modules import, or a cycle, is loaded once.
- **Memory.** Every `LoadResult` and everything in it, the module's machine code included, belongs to the worker that made it and stays until the executable is written. The calling thread only reads it. Then closing the jobs queue tells every worker to free what it made and stop, on its own thread, with its own allocator.

### Module paths

`module-resolver.zig` resolves a specifier to a file as node does, through packages and their package.json files, as [module-formats.md](module-formats.md#how-a-specifier-finds-a-file) explains, and `compiler.zig` normalizes each path, the entry path included, so two paths to one file are equal.

### JSON modules

A path that ends in `.json` is read whole and wrapped as the module `export default (<the JSON text>\n);`, which the tokenizer and the parser then read like any other module. JSON text is a JavaScript expression with the same value, so nothing else in the compiler knows about JSON modules. Not every JavaScript expression is JSON, though: node reads a JSON module with JSON.parse, which refuses `{ a: 0 }`, so `json_text_error` in `compiler.zig` first reads the text with `std.json.Scanner`, skipping a byte order mark as node strips one, and a file that is not one JSON value is a syntax error at the place it stops being JSON, "This JSON module is not valid JSON, so it cannot be imported." One JSON key means something else in an object literal: JSON.parse makes a `"__proto__"` key an own property, but `"__proto__": v` in an object literal sets the object's prototype. So `json_module_bracket_proto_keys` writes each key whose value is `__proto__`, however it is escaped, as the computed key `["__proto__"]`, which defines an own property as JSON.parse does. `compiler.test.zig` checks both, and `examples/modules/json-modules` checks a `__proto__` key against node.

### Other data files

The other data files [data-imports.md](data-imports.md) lists, such as YAML and CSV, are read whole too, and the compiler parses each one when it loads it, so a mistake in one is reported as a compile error at its place in the file.

### Load order

When every file is loaded, `__compile_load_order` in `compiler.zig` works out the program's `LoadPlan`: the modules that run, in load order, and the modules only `import()` or `require` reaches that cannot run. It walks the imports breadth first from the entry file, in the order each file declares them, with a file's static imports before the files its `import()` calls name. Workers finish in any order, but the modules are linked in this order, so the executable is the same byte for byte for any `--parallel` count.

What the entry file imports statically must load. `__compile_first_load_error` walks those files breadth first and reports the first problem, and within a file it checks the file's imports before the file's own syntax error, because the parser recorded those imports before it reached the error. A static import of a file that doesn't exist or can't be read, or whose import attributes node refuses, is a compile error at the import. A file that only `import()` or `require` names and that can't be opened or read is left out, and its request fails when it runs.

### Modules that cannot run

Node loads and links the module graph of an `import()` when the call runs, so a broken module that only `import()` reaches makes that `import()` reject, and the rest of the program runs. jsn compiles the program ahead of time and keeps that behaviour: such a module becomes a failure instead of a compile error.

```mermaid
flowchart TD
    entry["entry module's static imports"] -->|an error| compile_error["compile error, as before"]
    walk["__compile_plan walks the imports"] -->|"a file a dynamic request names"| check["__compile_walk_load<br>on that file's static imports"]
    check -->|"a syntax error, a missing file<br>or refused import attributes"| failure["LoadFailure: syntax, resolution<br>or attributes"]
    check -->|"all load"| kept["kept in load order"]
    kept --> link["__compile_link_failures:<br>find_link_errors on every module"]
    link -->|"a dynamic root whose static imports<br>hold a link error"| link_failure["LoadFailure: link,<br>and the plan is worked out again without it"]
    failure --> record["linker: a ModuleInfo with no code,<br>a failure flag and the message"]
    link_failure --> record
    record --> runtime["runtime: evaluate rejects with<br>a new error each time"]
```

- **Load failures.** `__compile_plan` checks each file a dynamic request reaches once, with `__compile_walk_load` over the files it imports statically, itself included, depth first as node's loader loads them. A syntax error makes a `LoadFailure` of kind `syntax`, a static import of a missing or unreadable file one of kind `resolution`, pointing at the file and place of the error, and a static import whose attributes node refuses one of kind `attributes`, as [import-attributes.md](import-attributes.md#static-imports) explains. The walk does not go into a failed file, so what only it imports is left out. A call of a runtime function the image lacks is a fault of the compiler and still fails the compile wherever it is.
- **Link failures.** `__compile_link_failures` then builds the module linker's inputs for the plan and calls `find_link_errors` in `module-linker.zig`, which checks every module as `link_modules` does without stopping at the first error. For each module a dynamic request names, `__compile_first_link_error` walks its static imports depth first, each module after the ones it requests, as InnerModuleLinking initializes their environments, and takes the first module with a link error. Such a module becomes a `LoadFailure` of kind `link`, and `__compile_plan` runs again with it marked, so the modules only it reaches drop out. A link error in what the entry module imports statically is left for `link_modules` to report as a compile error, as before.
- **Module indexes.** `__compile_positions` gives each module that runs its place in load order, each failure the next indexes after them, and every other file `linker.missing_module`. A request names its target's index, so the `import()` of a failed module passes the failure's index to the runtime.
- **Records.** `__compile_link` turns each failure into a `linker.LinkFailure` whose message is the compile error after the path, line and column it is at, with the modules node's loader has loaded by the time it fails (`__compile_loaded_modules`) and the conditions of the static imports on the way there ([import-attributes.md](import-attributes.md)), and `link_program` writes a `ModuleInfo` record for each after the modules' records, as [runtime-abi.md](runtime-abi.md#modules-that-cannot-run) explains.
- **Order of settling.** The promises of several `import()` calls settle in node's order, because each takes as many jobs as node's. node's loader finds that a module cannot be loaded inside the call, so that `import()` rejects 4 jobs after it (`import_settle_jobs` in `module-records.zig`). Linking and running a module start one job after the call, so a link error, an error the module throws and a namespace come 4 jobs after that. A source phase import takes 5, and options that V8 refuses reject at once. `examples/modules/dynamic-import-errors/rejection-order.js` counts the jobs.
- **When the module runs.** `dynamic_import_with` in `module-records.zig` evaluates the module in a job after the code that called `import()` (`__dynamic_import_start`), not inside the call, as node's loader evaluates it once its module job resolves. So a module that a static import also reaches, and that has not run yet when the call is made, runs in the static graph's order first, as Test262's `verify-dfs.js` checks. An `import()` waits only for an evaluation that the module's own import started, as node's `ModuleJobSync.run` does (`evaluation_promise` in `ModuleRecord`): a module that another module's evaluation has begun gives its namespace at once, even while it waits at a top-level await, and the entry module's `import()` of itself waits until the entry module ends (`note_entry_evaluation`).
- **Rejection order.** When a module with top-level await rejects, `async_module_rejected` rejects the module's own promise before those of the modules waiting on it, as ECMA-262 now orders AsyncModuleExecutionRejected and V8 does.
- **Computed specifiers.** `import(expression)` with a specifier the compiler cannot read resolves it when it runs, as node does, and looks for what it names among the modules compiled into the program, as [runtime-abi.md](runtime-abi.md#import) explains. A module that no static import or string-literal `import()` brought into the program is not in it. When a file or package is there, node would load it, but jsn compiles a program ahead of time and cannot compile a module while it runs, which CLAUDE.md bans, so it throws an EvalError, "jsn cannot load a module at run time that it did not compile", as for every other way to make code at run time. `import()` of a string literal that named no file when the program was compiled goes the same way. A computed `import.source()` needs no compiling, so `throw_source_not_compiled` gives node's errors there: ERR_IMPORT_ATTRIBUTE_MISSING for a JSON file, and ERR_SOURCE_PHASE_NOT_DEFINED for a JavaScript file; any other file gives the EvalError. The JavaScript conformance check leaves out a test that fails with that EvalError, as [check-conformance.md](../scripts/check-conformance.md) explains. A query, a fragment or a `type` that no import of the program names gives the EvalError too, since the program holds a module for each that it can read. `computed-specifiers.js` and `missing-modules.js` in `examples/modules/dynamic-import-errors` and `examples/module-formats/computed-packages` check the errors against node.
- **Tests.** `compiler.test.zig` checks the plan, the failures and the link failures of a program with one module of each kind, and that an error in what the entry module imports statically still fails the compile. `examples/modules/dynamic-import-errors/load-and-link-failures.js` checks the behaviour against node.

### Source phase imports

`import source name from "m"` and `import.source("m")` ask for a module's source object, which node v26 parses and refuses for a JavaScript module with `ERR_SOURCE_PHASE_NOT_DEFINED`.

- **Parsing.** `source` is a contextual keyword in `tokenizer.zig`. `__parse_import_source_binding` in `parse-modules.zig` and `ts-parse-modules.zig` reads the binding of `import source name from "m"` and marks the `ImportDeclaration` with `is_source_phase`, printed `ImportDeclaration source`. `source from` followed by a module specifier is an ordinary default import named `source`, and `source from from "m"` a source phase import of the name `from`: one token of lookahead tells them apart, since the token after `source` is the name either way. `__parse_import_source_call` in `parse-member-call.zig` and `ts-parse-member-call.zig` reads `import.source(argument)`, one assignment expression with no options and no trailing comma, into an `ImportExpression` with `is_source_phase`, and `new import.source(...)` is refused.
- **Lowering.** `gather_source_import` in `lower-module.zig` makes the binding an `ImportBinding` with `is_source_phase` and no name, on a static request, so the module is loaded. `lower_import_call` in `lower-expressions.zig` calls `jsn_dynamic_import_source`, or `jsn_dynamic_import_source_specifier` for a computed specifier.
- **Linking.** `__link_modules_check` in `module-linker.zig` refuses such a binding with `source_phase_message` before it resolves any name, as V8 asks for each source phase object when it resolves the module's requests. The message cannot name the module's URL, which node's does, since diagnostic messages are fixed text.
- **Tests.** The parser tests read both forms and the errors around them, `lower-module.test.zig` and `module-linker.test.zig` check the binding and its refusal, `examples/modules/link-errors/source-phase-import.js` checks that node and jsn both refuse a source phase import in the entry module, and `examples/modules/dynamic-import-errors/source-phase-imports.js` checks `import.source()` against node.

### Top-level await

When a module never settles a top-level `await`, the runtime prints node's warning with the `await`'s source line. The tokenizer doesn't keep the source, so `__compile_load_file_lower` reads the file a second time, whole, for a module whose tree has an `await` expression anywhere, and lowering takes the lines it needs from that copy. If the second read fails, the warning just has no source line.

## The worker allocator

Each worker allocates from a `WorkerAllocator` of its own, so no two threads share an allocator and none waits on another to allocate.

- **Small blocks.** Blocks up to half a slab come from slabs of 64 KiB (or the largest page size, if that is larger), each cut into blocks of one power-of-two size. A freed block goes on its size's free list. Slabs are kept until the allocator is deinitialized.
- **Slab alignment.** A slab is aligned to its own length, so the allocator finds a block's slab from its address alone. It gets that alignment by reserving two slabs' worth of pages and using the aligned part, because Zig's page allocator can't align past 64 KiB on Windows. The pages of the reservation that the slab doesn't use are never touched.
- **Large blocks.** A larger block comes from the backing allocator at its own length, rounded to a page and aligned to at least 16 bytes. Slabs stay small so that these blocks, which are mostly the machine code and data a worker keeps until the executable is written, aren't rounded up to a power of two.
- **The large cache.** A freed large block is kept, up to 4 MiB a worker, and handed out again for a block of about its length, so a worker that loads one file after another reuses pages it already touched. When no job is waiting, the worker calls `trim_worker_allocator`, which gives the cache back, so idle workers don't add to peak memory while the executable is linked.
- **Leaks.** The allocator counts live blocks, and `deinit_worker_allocator` reports a leak when the count isn't zero.

## The tokenizer

`tokenizer.zig` reads the source from a `std.Io.Reader` through the reader's own buffer, so no file is held whole. It peeks at bytes in the buffer and takes whole runs at a time where it can, such as a run of ASCII whitespace or the body of a string, so most bytes aren't handled one by one.

- **Tokens.** A `Token` has its kind, the line and column of its first byte, its byte offsets in the source, whether a line terminator came before it (for automatic semicolon insertion), the keyword its name spells, whether the name had a `\u` escape (which keeps it from being a keyword) and its text: a name or a string's value with its escapes applied, as WTF-8, or the source text of a number, a BigInt or a regular expression.
- **Two buffers.** A token's text lives in one of two buffers used in turn, so the text of the current token is still there when the parser reads one token ahead. A template part keeps its raw text in a second pair of buffers.
- **What only the parser can tell.** A `/` can be division or start a regular expression, and a `}` can end a block or continue a template. The tokenizer always gives `/`, `/=` and `}` as punctuators, and the parser asks for the other reading with `rescan_regular_expression` or `rescan_template_continuation` when it expects an expression or is inside a template substitution. A regular expression's pattern and flags are checked with `regexp_validator.check_literal` there, so a bad pattern is a syntax error at compile time. [regexp.md](regexp.md) explains the validator.
- **`@`.** The tokenizer gives `@` as the `at` token only when its `reads_decorators` is set, which the TypeScript parser sets for its decorators. In a JavaScript module `@` is still an error, since jsn's JavaScript parser reads no decorators.
- **Lines.** It counts lines and columns as it reads, so every token carries its place for an error. A `#!` line at the very start is skipped.
- **Names.** ASCII names are checked byte by byte. Outside ASCII, `unicode-identifiers.zig` decides which characters can start or continue a name by halving through sorted ranges of code points.

## The parser

The parser is a recursive-descent parser with one function for each rule of the grammar in [language.md](language.md). `parser.zig` holds its state and the helpers every rule uses; the rules themselves are in the `parse-` files in the table above.

- **One token ahead.** The parser keeps the current token and, when a rule calls `peek`, the one after. No list of tokens is ever built.
- **One item at a time.** `parse_module_item` parses the next top-level item and returns its node, or null at the end of the module. The caller decides what to keep. The compiler keeps every item in one tree, because lowering needs the whole module. `jsn --parse` prints each item and clears the tree before the next one.
- **Context.** `Parser.context` says what the code around the parser's place allows: whether it is in a function, async, a generator, parameters, a static block, a loop or a switch, and whether `super.x`, `super()`, `new.target` and `arguments` may stand there. Each rule for a function, class or loop sets the context and restores it after.
- **Covers.** Some forms read the same as an expression until a later token: an arrow function's parameters before `=>` and an assignment pattern before `=`. The parser reads them as an expression first, then `parse-patterns.zig` turns the nodes into patterns in place. Two things are only valid once that happens, a `{ a = 1 }` shorthand and an `await` or `yield` in arrow parameters, so the parser keeps the location of the first one and reports it if the expression stays an expression.
- **Lists.** A rule pushes the children of a list onto a scratch stack and turns them into a `NodeList` with `finish_list`, so building a list allocates only when the stack grows.
- **Function source.** The parser keeps the offset of each line's start, so it can turn a node's location into a byte offset and mark the source range of each function and class for `Function.prototype.toString`.

### The TypeScript parser

The compiler reads a TypeScript module with a second parser, `ts-parser.zig` and its `ts-parse-` files, and every other module with `parser.zig`. `__compile_load_file_parse` in `compiler.zig` asks `is_typescript_path` in `module-resolver.zig` whether the file's path ends in `.ts`, `.mts`, `.cts` or `.tsx`, and hands a TypeScript module to `__compile_load_file_parse_typescript`, which runs the TypeScript parser over the same tokenizer and builds the same syntax tree. Lowering and everything after it see JavaScript only, because the TypeScript parser reads every type and adds no node for it.

```mermaid
flowchart LR
    file["A module's file"] --> check{"is_typescript_path"}
    check -->|".ts .mts .cts .tsx"| ts["ts-parser.zig and ts-parse-*.zig"]
    check -->|"any other"| js["parser.zig and parse-*.zig"]
    ts --> tree["The syntax tree, with the types erased"]
    js --> tree
    tree --> lower["Scope analysis and lowering"]
```

- **A copy, not a shared parser.** The TypeScript parser began as a copy of each file of the JavaScript parser, its imports pointed at the `ts-` copies, and grows by changing the copies. The two share the tokenizer, the syntax tree and the diagnostics, and no parser code. A change to JavaScript's grammar goes into both.
- **Recursive descent.** Each rule of [The TypeScript parser's grammar](language.md#the-typescript-parsers-grammar) is one function, as in the JavaScript parser. `ts-parse-types.zig` holds the rules for types, from `parse_type_annotation` and `parse_type` down to `parse_tuple_type`. A rule that takes a type, such as `parse_parameter` in `ts-parse-functions.zig`, calls `parse_type_annotation` when it reads a `:` where the grammar allows one, and a function's return type goes through `parse_return_type_annotation`, which also reads a type predicate.
- **Type parameters.** `parse_type_parameters` in `ts-parse-type-declarations.zig` reads the type parameters of every rule that has them: interfaces, type aliases, functions and methods through `__parse_function_parts` in `ts-parse-functions.zig`, classes in `parse_class`, call signatures and generic function and constructor types in `ts-parse-types.zig`. In an object literal and a class body a `<` after a name makes the entry a method, so `get<T>() {}` is a method named `get`. A getter, a setter and a constructor take no type parameters.
- **Erased declarations.** `interface` and `type` are names in JavaScript, so `is_type_declaration_start` in `ts-parse-type-declarations.zig` treats one as a declaration only when a name that is no reserved word follows it on its line: `type = 1` and `type` before a line break stay expressions. `parse_statement_list_item` and `parse_export_declaration` read the declaration with `parse_type_declaration` and return an `EmptyStatement` in its place, because a statement list needs a node and nothing of the declaration runs. An exported interface or type alias therefore exports nothing.
- **Signatures and modifiers.** A function or class method with no body is an overload or abstract signature. `__parse_function_parts` in `ts-parse-functions.zig` reads one when the caller allows it, for a function declaration and a class method, and sees no body when a `;`, a line break, a `}` or the end of the file comes where the `{` would. `parse_function` returns an `EmptyStatement` for it and declares the function's name only after a body, so overloads add no binding. `parse_method` returns null, and `parse_class_element` in `ts-parse-classes.zig` returns null in turn, so the class gets no element and a constructor's overloads don't count as a second constructor. `__parse_class_element_modifiers` moves past `public`, `private`, `protected`, `readonly`, `override`, `abstract` and `declare` before and after `static`, each only when a name or `*` follows it on its line, so `readonly = 3` is still a field named `readonly`. An element with `abstract` or `declare` is read and then dropped, since nothing of it runs. `is_abstract_class_start` in `ts-parse-statements.zig` lets `abstract class` start a declaration and an export.
- **`using` declarations.** Both parsers read `using` and `await using`, each with its own copy of the code, and the TypeScript copy of `parse_using_declaration` also reads a type annotation on each name. `await using` needs two tokens of lookahead, which the parsers get by leaving the `await` in `pending_await_location` when no declaration follows it. [using-declarations.md](using-declarations.md) explains both.
- **Type assertions and typed arrow functions.** `as`, `satisfies` and `as const` are read in `parse_binary_operators` in `ts-parse-operators.zig` at the precedence of `<` (`relational_precedence`), and a non-null `!` with no line break before it in `parse_subscripts` in `ts-parse-member-call.zig`; each is erased and the expression it follows stays. A `<` that starts a unary expression goes to `__parse_unary_expression_type_assertion`, which calls `parse_type_assertion_or_type_parameters` in `ts-parse-type-declarations.zig`: it reads the angle brackets once, as a type assertion or as an arrow function's type parameters, and says whether only type parameters fit, in which case an arrow function must follow. An arrow function's parameters are first read as a parenthesized expression or as an async call's arguments, so the cover readers take the TypeScript parts too: `parse_cover_parameter_type` in `ts-parse-primary.zig` reads a type and a default after an element and builds an `AssignmentExpression` for the default, `parse_conditional_expression` reads `a?` before `:`, `,` or `)` at the start of an element as an optional parameter, using the parser's `cover_parameter_start`, and `parse_arrow_return_type` reads the return type after the `)`. `parameter_type_location` holds the first `?` or type read, and the parenthesized expression or call fails there when no `=>` follows. `forbids_arrow_return_type` and `arrow_return_type_barred_at` keep the `:` that ends a conditional's consequent or a `case` test from reading as a return type; [The TypeScript parser's grammar](language.md#the-typescript-parsers-grammar) says where the bar holds and the one case TypeScript reads differently.
- **Conditional, mapped and template literal types.** `parse_type` reads a conditional type after a union type when `extends` follows on its line, and `parse_type_operator` reads `infer` and `unique`. The type after `extends` is no conditional type unless it is in brackets, so the parser's `next_type_is_extends_operand` marks the next type `parse_type` reads as such an operand, and `type_is_extends_operand` keeps the mark while that type is read and drops it inside brackets, which call `parse_type` again. `parse_type_assertion_or_type_parameters` marks each type parameter's constraint the same way, so `<T extends U>` is not read as the start of a conditional type. `parse_template_literal_type` reads a template literal type with `rescan_template_continuation`, as a template literal is read. `__parse_type_member_bracket` decides what a member that starts with `[` is by the token after the name: `:` makes an index signature, `in` a mapped type's member, which must stand alone in its braces, and anything else a computed name such as `[Symbol.iterator]`.
- **Index signatures in a class.** `parse_class_element` in `ts-parse-classes.zig` hands an element that starts with `[` to `__parse_class_element_index_signature`, which reads past the `[` and reads an index signature when a name and `:` follow, and a computed key otherwise. An index signature returns null, so the class gets no element.
- **Type-only imports and exports.** `is_type_only_start` in `ts-parse-modules.zig` decides whether a `type` after `import` or `export`, or before a named binding, marks it type-only. `__parse_import_declaration_type_only` and `__parse_export_declaration_type_only` read a type-only import or export, and `skip_module_specifier` reads its module specifier without telling the module request listener, so the module is not loaded. A named binding marked `type` is skipped, and an import or export whose named bindings are all marked so is erased whole. An import whose bindings are only used as types, but not marked, is kept and its module loaded, as node does; tsc erases it, so a module that only exports types loads with nothing to import.
- **Ambient declarations.** `ts-parse-ambient.zig` reads `declare` and what follows it: variables, functions, classes, enums, namespaces and modules, `global` and the declarations inside their bodies, one function for each rule. `is_ambient_declaration_start` finds `declare` with a declaration word after it on its line, so `declare` stays a name elsewhere, and `parse_statement_list_item` and `parse_export_declaration` put an `EmptyStatement` in its place. It declares no name, since what it describes is defined elsewhere, and `parse_class` with the class kind `ambient` reads a class without declaring its name. An enum member's initializer is read as an expression whose node nothing points at, which the tree tolerates.
- **Building the code TypeScript emits.** Enums, namespaces, parameter properties and auto-accessors run code, so the TypeScript parser builds the JavaScript the TypeScript compiler emits for them, for an ES2022 target, in the syntax tree, with the builders in `ts-build-nodes.zig`. Each made-up node takes the location of the source it comes from, so an error in it points at that source, and the lowering stage sees ordinary JavaScript. An enum becomes `var E; (function (E) { E[E["A"] = 0] = "A"; })(E || (E = {}));`, a `let` inside a function or a block, and a namespace becomes the same kind of function with its body inside. A name that a scope declares already makes an enum or a namespace add to that name's object, with an expression statement and no declaration, as TypeScript emits it. A parameter property becomes a field at the start of the class body and `this.name = name;` in the constructor, after the first `super(...)` statement or else after the directive prologue. An auto-accessor, `accessor name = value;`, becomes `#name_accessor_storage = value;` with `get name() { return this.#name_accessor_storage; }` and a setter beside it, read through the class's name for a static one. `ts-parse-auto-accessors.zig` names the field only once the class body is read, since a later element or a nested class can use `#name_accessor_storage`, and then the field takes the next free `#name_N_accessor_storage`, so it never meets a name the source uses. A decorated class becomes a `let` of its state and its name, whose first static block decorates it through `node:internal/typescript-decorators`, as [typescript-decorators.md](typescript-decorators.md) explains.
- **Rewriting references to members.** Inside an enum's initializers a member's name means the enum's property, and inside a namespace an exported variable's name means the namespace's property, so the parser rewrites those references to `E.name` or `N.name`. `begin_recording` in `ts-build-nodes.zig` makes `parse_identifier_reference` record each reference it reads in the parser's `references`, with the depth of the innermost scope that declares the name at that point, which `innermost_declaring_depth` in `ts-parse-scopes.zig` gives. `rewrite_references` rewrites a recorded reference that names a member and that no scope deeper than the enum's or namespace's declares, and keeps the others for an outer recording, so a namespace inside a namespace rewrites to the right object. An arrow function's parameters are first read as references, so `forget_reference` drops them once the `=>` shows what they are. `remember_members` and `add_remembered_members` keep the member names of each enum and namespace, as bytes, since the tree is cleared after each module item, until the scope that declares them ends, so a later declaration of the same name in the same scope rewrites them too. Enum members and namespace members are kept apart, as a namespace's body cannot name an enum's members.
- **Two cover grammars and a split token.** A parenthesized type and a function type both start with `(`, so `parse_parenthesized_type` reads what is inside as signature parameters and makes it a function type when `=>` follows. A tuple element with a label reads as a type followed by `: type`. Type arguments can end in a token the tokenizer reads as one, such as `>>` in `Array<Array<T>>`, so `expect_greater` moves past its first `>` by changing the current token to the rest, without touching the shared tokenizer.
- **Type arguments in expressions.** `make<string>("a")` and `a < b > (c)` start alike, and the parser reads one token ahead and never goes back. So at a `<` after an expression, `parse_subscripts` in `ts-parse-member-call.zig` asks `is_type_arguments_ahead` in `ts-parse-type-arguments.zig`, which reads the tokens up to the `>` that would close the type arguments with `peek_at` in `ts-parser.zig`, checks each with `scan_token` and checks the token after the `>` with `can_follow_type_arguments`, as TypeScript does. `peek_at` keeps the tokens it reads in the parser's `lookahead`, which `advance` takes one at a time, and copies their texts into `lookahead_texts`, because the tokenizer's texts last only until it has read two more tokens. `__read_token` frees the copies once the lookahead is empty and three new tokens have been read. A `/` or `}` the parser may rescan is always the last token the check reads, because a rescan needs the tokenizer to stand just after the current token, which `rescan_regular_expression` and `rescan_template_continuation` assert. `expect_greater` in `ts-parse-types.zig` splits a `>>` in the current token, which leaves the tokens in the lookahead as they are.
- **Import aliases.** `import a = A.B;` and an import declaration both start with `import` and a name, so `is_import_alias_start` in `ts-parse-import-aliases.zig` looks at the token after the name with `peek_at`: `=` makes it an alias, which `parse_import_alias` builds into the `var a = A.B;` TypeScript emits. `__parse_module_item_tree` in `ts-parser.zig` asks before it reads an import declaration, and `parse_namespace_element` in `ts-parse-namespaces.zig` before it reads a statement, so an alias can stand in a namespace's body, where an import declaration cannot. An exported alias there sets the namespace's property through `push_exported_declarators`, as an exported variable does. Once the module is read, `finish_module` empties each alias that nothing reads as a value, unless it is exported, or at the top level of a file with no import or export, and stands for a value, as TypeScript emits it; [language.md](language.md) explains how `ts-parse-elision.zig` resolves the references.
- **Erasing types.** A type rule moves past the tokens of the type and adds no node, and asserts that the tree has as many nodes after it as before. So the tree of a TypeScript module is the tree of the JavaScript TypeScript would emit for it, when the module uses only types.
- **Growing it.** [The full TypeScript grammar](language.md#the-full-typescript-grammar) is the target. Add a feature by adding its rules to the `ts-` file for its area, with its tests, then move the rules from the full grammar into [The TypeScript parser's grammar](language.md#the-typescript-parsers-grammar), and add an example to `examples/typescript/`. `scripts/check-compat-typescript.sh` measures how much of TypeScript the parser covers.
- **CommonJS modules.** The step that reads a CommonJS module's syntax before the compiler wraps it, `__compile_check_commonjs` in `compiler.zig`, picks its parser by the file's extension too, so `__compile_parse_all_typescript` reads a TypeScript one. An import or export of types can stand at the top level of such a module, though it has no other import or export: `parse_function_body`, in the function the compiler wraps the module in (`Parser.commonjs_body`), asks `parse_commonjs_type_declaration` in `ts-parse-modules.zig` before each statement, which erases `import type`, `export type`, `export interface` and `export declare` as node does. Anywhere else in a function they are still syntax errors.
- **Where it stops.** `jsn --parse` reads every file with the JavaScript parser.

### Early errors

The parser makes the early-error checks ECMAScript 2025 gives a module as it reads, so an error points at the token that breaks the rule. The rules for each area check their own, such as one constructor at most in a class and `"use strict"` only in a function with simple parameters. `parse-scopes.zig` checks those that depend on scopes: a name declared twice where the grammar forbids it, an export name used twice and an export of a name the module never declares. It keeps the names of the module scope until the end of the module, because a later item can clash with an earlier one, and lets the names of an item's inner scopes go when the item ends. `check_module_end` reports an `export { name }` whose name the module never declares, once the whole module is read. Private names are checked when each top-level item is whole, because a method can use a name its class declares after it.

## The syntax tree

`syntax-tree.zig` has one node type for each node type of ESTree, the format acorn uses, with the fields ESTree gives it, 75 in all. The tree keeps everything in three lists, so building it takes a few large allocations instead of one per node:

```mermaid
flowchart LR
    node["Tree.nodes<br>location, is_parenthesized, data"] -->|"NodeList: start, count"| extra["Tree.extra<br>child node indexes, list after list"]
    node -->|"StringReference: start, length"| strings["Tree.strings<br>bytes of names and values"]
    extra -->|"NodeIndex"| node
```

- **Indexes, not pointers.** A child is a `NodeIndex` into `nodes`, because the list moves when it grows. A list of children is a range of `extra`, and a name or a value is a range of `strings`, 64-bit so a value can be as large as the file.
- **Children first.** The parser adds a node after its children, so a declaration's node comes before every node of the code after it. Scope analysis relies on this to tell whether a read comes after a binding's declaration.
- **Parentheses.** ESTree keeps no node for parentheses, but `(a) = 1` is an assignment where `({a}) = 1` isn't, and `??` only mixes with `||` in parentheses, so each node has an `is_parenthesized` flag.

## Scope analysis

`lower_module` runs `analyse_module` on the whole module before it emits any code, so lowering knows where every value lives. It walks the tree twice: once over the statements of each scope to declare what the scope holds, hoisting the way ECMA-262 instantiates scopes, and once over every node to resolve names.

- **Scopes.** Each `Scope` has a kind: the module, a function, a function body whose parameters have expressions (which ECMA-262 keeps apart), a block, a switch, a catch clause, a for head, a class body, a class's field initializer and a static block.
- **Where a binding lives.** A binding at the top level of the module gets a program cell. A binding that only its own function uses gets a frame slot. A binding that another function uses is marked captured and gets a slot in its scope's heap environment, numbered by `assign_environment_slots` in the order of declaration. Each function between the use and the binding is marked as reading its closure's environment. A name that resolves to no binding is a global.
- **The temporal dead zone.** Each binding notes the node after which a read in its own function needs no check for EMPTY. Every other read, and every read in a switch, is checked.
- **Hidden bindings.** An arrow function reads `this`, `new.target`, `arguments` and `super` through hidden bindings of the function around it, and a derived constructor's arrow reaches `super(...)` through the active function. A class keeps its computed field keys and private methods in hidden bindings for its initializers. `export default <expression>` stores its value in a hidden binding too.
- **Imports.** Imported names come first, with placeholder ids that the module linker later points at the exporter's own cell, then the module's namespace cell, then its top-level bindings.

[code-generation.md](code-generation.md) explains how lowering turns the result into IR.

## The module linker

When every module is lowered, `link_modules` in `module-linker.zig` runs on the calling thread, in load order:

- **Program ids.** It gives each module a base for its functions, data blobs and global cells, so every module-local id maps to one program-wide id.
- **Resolving names.** It resolves every import and re-export with ECMA-262's ResolveExport, through a module's own exports, its indirect exports and its `export *` entries. A name that resolves to nothing, or to two different bindings through `export *`, is the `SyntaxError` the specification throws when it links the module graph, so it is a compile error at the import or export that names it. A module's own `export { ns }` of an `import * as ns from "m"` resolves to m's namespace object (`resolve_export` in `module-linker.zig`), as `export * as ns from "m"` does, so two modules that re-export the same namespace through `export *` give one binding, not an ambiguous name, as node and Test262 expect. An imported binding becomes the exporter's own cell, so the importer always sees the current value.
- **Order.** It checks modules in the order the specification initializes their environments: depth first through the static imports from the entry module, each module after the modules it requests, then every module only `import()` reaches, in load order.
- **Source phase imports.** It refuses the binding of a source phase import, `import source name from "m"`, before any name of the module, since no module jsn compiles has a source object.
- **Finding link errors.** `find_link_errors` runs the same checks on every module without stopping, giving each module its first link error, so the compiler can make a module only `import()` reaches that fails to link a failure, as [Modules that cannot run](#modules-that-cannot-run) explains, before `link_modules` runs on the modules that remain.
- **Namespaces.** It points each `import * as ns` at the namespace cell of the module it names before any name is resolved, because a module can re-export such a binding. It lists each module's namespace names, sorted by UTF-16 code units, leaving out a name that resolves to nothing or is ambiguous, as GetModuleNamespace does.

[code-generation.md](code-generation.md) and [executables.md](executables.md) explain the rest of linking.

## Errors

[error-handling.md](error-handling.md) explains compile errors in full, with examples of what is printed. Every stage reports a compile error the same way. The tokenizer and the parser fill in a `Diagnostic`, a `SourceLocation` (line and byte column, from 1) and a message, and return `error.InvalidSyntax`. The stages that work on every module at once fill in a `ModuleDiagnostic`, which adds the module's index in load order, and return `error.InvalidProgram`. The compiler prints each error with the code around its location, as [errors.md](errors.md) shows, or as `<file>:<line>:<column>: <message>` with `--error-format=short`. Because load order fixes the order of the errors, the same files always give the same errors.

## jsn --parse

`jsn --parse <file>` reads one file through the parser alone and prints its tree in the format [language.md](language.md) gives, which `scripts/acorn-tree.mjs` also writes from acorn's tree, so the tests compare the two byte for byte. `print_module` prints `Program`, then each top-level item as soon as the parser has read it, and clears the tree before the next item. So the items before a syntax error are printed when the error comes, and memory stays at the size of the largest item. It walks a tree with its own stack of tasks rather than by recursion, so a deep tree such as a long chain of `+` can't run the native stack out.

## Memory

- The tokenizer holds only the reader's buffer and its token buffers, so `--parse` memory grows with the largest top-level item, not with the file. perf-parse holds it to that.
- Compiling keeps one module's whole syntax tree while the module is lowered, then frees the tree before the backend runs, so a worker's peak grows with its largest module.
- Two kinds of file are read whole: a JSON module, which is wrapped as JavaScript in memory, and the second read of a module that has an `await`.

## Limits

- **Deep nesting.** The parser, scope analysis and lowering recurse once for each level of nesting, and nothing limits the depth or checks the stack, so the deepest code the compiler accepts depends on the worker's native stack. A long left-leaning chain such as `a + b + c + ...` is built by a loop in the parser but walked by recursion in scope analysis and lowering. Only the `--parse` printer avoids recursion.
- **Stale comments.** A few comments still describe an older design, in which the compiler lowered one item at a time: the headers of `syntax-tree.zig` and `parse_module_item` say the tree holds one item, and `parser.zig` and `parse-modules.zig` say the compiler starts loading an import while the parser carries on, which the queue doesn't do.

## Changing it

- **A new TypeScript rule.** Add it to the `ts-parse-<area>.zig` file for its area and to [The TypeScript parser's grammar](language.md#the-typescript-parsers-grammar), as [The TypeScript parser](#the-typescript-parser) says. Leave the JavaScript parser's files as they are.
- **A new grammar rule.** Add it to the `parse-<area>.zig` file for its area, with any node type to `syntax-tree.zig` with ESTree's name and fields, to the printer in acorn's field order and to the grammar in [language.md](language.md). Add an example to `examples/syntax/`, and one to `examples/syntax-errors/` for each early error.
- **A new early error.** Check it where the parser reads the token it points at, through `fail`, so the error lands on the line node reports.
- **A new kind of binding.** Add a `BindingKind` and decide its first value and whether it can be assigned or needs a check, then teach lowering where it lives.
- **A change to loading.** Keep the calling thread the only owner of the queue, keep each worker's memory its own until the workers stop, and keep load order independent of worker timing, so the executable stays the same for any `--parallel` count.

## Tests

Every front-end file but `diagnostic.zig`, which holds only types, has a `.test.zig` beside it, and the coverage check holds each to 100% of its lines. The tokenizer, parser and compiler tests read their sources through `ChunkedReader`, which hands out a few bytes at a time, so every token is tested across the edge of a read. It can also fail at a chosen byte, to test a file that can't be read, and wait before its first byte, to test that two files load at once. The compiler tests cover loading in parallel and with one worker, fewer workers than asked for, cycles, JSON modules, the order of errors and every allocation failing in turn. `examples/syntax/` and `examples/syntax-errors/` check the parser against acorn and node in the smoke tests, and `scripts/check-test262-parser.sh` checks it against Test262 locally. [testing.md](testing.md) explains each.

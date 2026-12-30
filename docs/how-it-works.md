# How jsn works

jsn compiles a JavaScript program, written as ECMAScript 2025 modules, to one native executable. The executable holds the program's machine code and the jsn runtime, a Zig program that gives the compiled code its values, memory, built-ins and event loop. The program's code runs as machine code from start to end: the executable holds no interpreter and no bytecode. This doc explains how the compiler turns modules into machine code and how that code works with the runtime. [runtime.md](runtime.md) explains the runtime in detail, [run.md](run.md#how-it-starts-fast) explains how `jsn run` runs a program with the same compiler and no executable, compiling each file as the program reaches it, [testing.md](testing.md) explains the tests, and [compatibility.md](compatibility.md) how the compatibility checks measure jsn against node.

## The pipeline

```mermaid
flowchart LR
    source[/"main.js and the<br>modules it imports"/] --> tokenizer
    subgraph worker["Load worker, one module at a time"]
        tokenizer["Tokenizer"] --> parser["Parser<br>one top-level item at a time"] --> scopes["Scope analysis"] --> lowering["Lowering to IR"] --> backend["x86-64 or aarch64 backend"]
    end
    backend --> linker["Linker<br>on the calling thread"]
    image[/"Runtime library built into jsn<br>for the target processor"/] --> linker
    linker --> executable[/"ELF, Mach-O or PE executable"/]
```

Each module goes through the same stages, in a load worker of its own:

1. **Tokenizer.** The tokenizer reads the source file as a stream through a fixed buffer and hands the parser one token at a time. It keeps the current token and the next one, so a file of any size takes the same memory.
2. **Parser.** The parser is a recursive-descent parser for the whole grammar of an ECMAScript 2025 module, which [language.md](language.md) gives. It parses one top-level item at a time, and the compiler keeps every item in one tree for the module, because lowering needs the whole module. A TypeScript module, a file ending in `.ts`, `.mts`, `.cts` or `.tsx`, goes to a second parser, the TypeScript parser, which reads the grammar in [language.md](language.md#the-typescript-grammar) and erases the types, so the tree holds JavaScript. [typescript-decorators.md](typescript-decorators.md) explains how it builds the code that decorates a class, [typescript-jsx.md](typescript-jsx.md) how it reads the JSX of a `.tsx` file, and [using-declarations.md](using-declarations.md) how both parsers read `using` declarations and how the compiler disposes of their values. The tree has the node types of ESTree, the format acorn uses, so `jsn --parse` can print it and the tests can compare it with acorn's. The parser also makes the early-error checks the specification lists, such as duplicate lexical names, `await` in the wrong context and invalid regular expression patterns, which [regexp.md](regexp.md) explains with the rest of the regular expression engine.
3. **Scope analysis.** Scope analysis finds every binding of the module and every reference to it. It decides where each binding lives: in a stack slot of its function when no closure captures it, and otherwise in a slot of a heap environment that the closures share.
4. **Lowering.** Lowering turns each function into IR: a list of simple instructions over 8-byte frame slots. Every JavaScript operation that needs more than a compare or a move, such as `+`, a property read or a call, becomes a call to a runtime function by its name, such as `jsn_add`. Each call that can throw names the label it jumps to when the result is the exception value. Lowering works on the whole module's tree, and the tree is freed before the backend runs.
5. **Backends.** The x86-64 backend and the aarch64 backend each turn IR into machine code with jsn's own instruction encoders, one instruction at a time. A reference to another function, a data blob, a global cell or a runtime function becomes a relocation record that the linker resolves. [code-generation.md](code-generation.md) explains the IR, lowering and both backends in full. [call-sites.md](call-sites.md) explains the source positions the backends note and the tables the linker writes for V8's call sites.

### Workers

The compiler loads the entry module and every module it imports, directly or through other imports, in parallel. `--parallel` sets the most load workers that run at once, and the compiler starts no more workers than the machine has CPUs. The calling thread keeps the queue of files and hands each worker one module at a time. A worker parses, analyses, lowers and compiles its module to machine code, then reports the module's code and its list of imports back. Each worker allocates from an allocator of its own, so workers never wait on each other to allocate.

The calling thread decides the load order: the entry module first, then breadth first through the imports in the order each module declares them. Workers finish in any order, but the linker places modules in load order, so the executable is the same byte for byte for any `--parallel` count. A module only `import()` or `require` reaches that fails to load or to link does not stop the compile: it becomes a record with no code, and its `import()` rejects when it runs, as node's does. [front-end.md](front-end.md) explains loading, the tokenizer, the parser, scope analysis and the module linker in full.

### Linking

The linker runs once, on the calling thread, after every module has its machine code:

- **Modules.** It resolves each import to the exporting module's binding, through re-exports and `export *`. An imported binding is the exporter's own environment slot, so the importer always sees its current value. A missing or ambiguous export is a `SyntaxError` at compile time.
- **The runtime library.** `zig build` compiles the runtime in `src/runtime` on its own into one runtime package per processor, the runtime cut into nodes, one per function, piece of data and string, with their links and relocations, and builds both packages into the compiler, so `jsn` is one self-contained file that compiles for every target with no other file beside it. When jsn compiles a program it takes the package of the target processor from its own file, and the linker keeps only the nodes the program reaches, lays them out and patches their relocations for the address it chose as it writes them. The generated binary holds the program's code and the parts of the runtime library it can reach, and no compiler code. [tree-shaking.md](tree-shaking.md) explains the package, the shaking and `jsn --runtime-parts`, and the stages still to come, and [runtime-graph.md](runtime-graph.md) the listing of what each part of the runtime needs, which `zig build` checks.
- **Runtime functions.** The linker finds each runtime function the generated code names in the image's symbol table. A name the image does not export is a compile error.
- **Program info.** The linker writes a table of the program's modules, their functions, their imports and whether each body is async. The runtime reads it at startup to link and evaluate the module graph. [runtime-abi.md](runtime-abi.md) explains these records and the functions compiled code calls.
- **Startup.** A small startup routine is the executable's entry point. On macOS and Windows it gathers the addresses of the system library functions the runtime calls, then it calls `jsn_runtime_start`, which never returns.
- **File formats.** The linker writes an ELF file for Linux, a Mach-O file for macOS, with its imports from libSystem and an ad-hoc code signature, and a PE file for Windows, with its imports from kernel32.dll and bcryptprimitives.dll. It streams the parts of the file to disk in order.

[executables.md](executables.md) explains the layout, each file format, the startup routine and the platform layer for each operating system in full. [binary-layout.md](binary-layout.md) describes what ends up in the compiler, the runtime library files and a generated executable on each target, as measured from built files.

### Stage timings

`--timings` prints how long each stage of a compile took, so a person can see where the time goes and the performance tests can hold each stage to a target of its own. `main.zig` starts a stage clock from `stage-clock.zig` once it has read the arguments and passes it to `compile` in its options, which hands it to the linker. Each stage is marked done as it ends, on the calling thread, and its time runs from the end of the stage before it, so the times add up to the whole compile. `compile` writes the executable through its output before it frees the modules, so `main.zig` marks the write stage in that output and adds the freeing before and after it to the free stage:

| Stage | Ends when | Marked by |
| --- | --- | --- |
| `load` | Every module is loaded, parsed, analysed, lowered and compiled to machine code by the workers, and the load order is known. | `compile` |
| `resolve` | Every import of every module points at the exporting module's binding. | The linker |
| `layout` | The place of every module's code, the runtime image's segments and the data is known, and the size limits are checked. | The linker |
| `generate` | The code, the relocations, the program info, the startup routine and the headers are in the executable's parts. | The linker |
| `free` | The linker's lists are freed and the workers have stopped. `main.zig` sets `frees_modules` off in the compile options, so the modules and the workers' memory are left for the operating system to take back when the process exits: freeing them meant thousands of `munmap` calls from every worker at once, each making the other processors flush their address caches. The unit tests keep it on, so they still find leaks. | `main.zig` |
| `write` | The executable is written to its file. A file already at the path is deleted first, not truncated, because ext4 writes a truncated file's data to disk when it is closed, which made the close take up to a second on the CI runners, and macOS can kill a signed executable rewritten in place. The close comes after the mark, so the time it takes would land in the free stage. | `main.zig` |

Without `--timings` the compiler gets no clock, and marking a stage does nothing. The clock is the monotonic clock `std.Io` gives, which does not jump when the system time is changed. `main.zig` prints the times on standard error after writing the executable, one line a stage, after a first line that names the target the compile was for:

```
Timings in seconds, compiling for x86_64-linux:
load 0.1112
resolve 0.0174
layout 0.0080
generate 0.0579
free 0.0105
write 0.0469
total 0.2519
```

## The compiled code and the runtime

Compiled code and the runtime meet at one calling convention, the C ABI of the target processor: System V on x86_64, Windows included, and AAPCS64 on aarch64. Every argument and every result is a 64-bit word.

- **Values.** Every JavaScript value is one 64-bit word, NaN-boxed: a number is its f64 bits, and every other value is a tag in the top 16 bits with a 48-bit payload. So compiled code tests for `undefined`, `true` or a thrown exception with one compare.
- **Functions.** Every compiled JavaScript function takes the runtime state, the callee, `this`, the argument count, a pointer to the arguments and `new.target`. Compiled code calls other JavaScript functions only through the runtime, which handles bound functions, proxies, native built-ins and class constructors in one place.
- **Exceptions.** A function that throws stores the thrown value in the runtime state and returns the exception value. The caller checks each result that can throw and jumps to its `catch` or `finally` code, or returns the exception value itself.
- **Closures.** A captured binding lives in a heap environment with a fixed layout: a header, the parent environment, then one slot per binding. Compiled code reads and writes the slots with plain loads and stores. A `let`, `const` or `class` binding starts empty, and a read that finds it empty throws a `ReferenceError`.
- **Generators and async functions.** A generator, an async function, an async generator and a module body with top-level `await` each run their ordinary compiled code on a coroutine stack of their own. `yield` and `await` are runtime calls that switch stacks. So lowering compiles these bodies like any other function. [async.md](async.md) explains how.
- **The stack.** Compiled code never checks the stack depth itself. It calls every JavaScript function through the runtime, which checks the stack pointer against a limit first and throws a catchable `RangeError` when the stack is nearly used up, as [stack-limits.md](stack-limits.md) explains.

[runtime.md](runtime.md) explains each part of the runtime: the garbage collector, which [garbage-collection.md](garbage-collection.md) explains in full, strings, objects and prototypes, environments, exceptions, coroutines, the event loop, which [event-loop.md](event-loop.md) explains, and the built-ins, whose internals [builtin-internals.md](builtin-internals.md) explains, with `Intl` in [intl.md](intl.md) and `Temporal` in [temporal.md](temporal.md). [values-and-objects.md](values-and-objects.md) explains values, strings, objects and functions in full. [node-modules.md](node-modules.md) explains the built-in Node.js modules, such as `node:path`, which the compiler builds into a program that imports them, and [url.md](url.md) explains the URL, URLSearchParams and URLPattern globals and `node:url`, [event-target.md](event-target.md) explains `Event`, `EventTarget` and `NodeEventTarget`, and [abort.md](abort.md) explains `AbortController` and `AbortSignal`, and [encoding.md](encoding.md) explains `TextEncoder`, `TextDecoder`, `atob` and `btoa`, and [string-bytes.md](string-bytes.md) explains the ports of node's StringBytes, simdutf, nbytes and V8's UTF-8 code beneath them and `Buffer`, and [events.md](events.md) explains `node:events`, and [streams.md](streams.md) explains `node:stream` and its classes, and [file-system.md](file-system.md) explains `node:fs` and `node:fs/promises`, and [crypto.md](crypto.md) explains `node:crypto` and the Web Crypto API, and [zlib.md](zlib.md) explains `node:zlib`, the CompressionStream globals and the ZIP archive classes, and [diagnostics-channel.md](diagnostics-channel.md) explains `node:diagnostics_channel`, and [tty.md](tty.md) explains `node:tty`, and [readline.md](readline.md) explains `node:readline` and `node:readline/promises`, and [perf-hooks.md](perf-hooks.md) explains `node:perf_hooks` and the performance globals, and [async-hooks.md](async-hooks.md) explains `node:async_hooks` and the async context timers, ticks and promises carry, and [dns.md](dns.md) explains `node:dns` and `node:dns/promises`, and [child-process.md](child-process.md) explains `node:child_process`, and [worker-threads.md](worker-threads.md) explains workers, forks, `node:cluster` and the IPC channel between processes, and [networking.md](networking.md) explains `node:net` and its sockets, and [dgram.md](dgram.md) explains `node:dgram` and its UDP sockets, and [http.md](http.md) explains `node:http` and `node:https`, and [http2.md](http2.md) explains `node:http2`, its protocol engine and its native binding, and [fetch.md](fetch.md) explains `fetch` and the classes node takes from undici, and [sqlite.md](sqlite.md) explains `node:sqlite`, and [test.md](test.md) explains `node:test`, and [v8.md](v8.md) explains `node:v8` and where its heap figures come from. [module-formats.md](module-formats.md) explains how imported files work: how a specifier finds a file, a package in `node_modules` or a built-in module, how each file's format is decided, and how `import`, `require` and `import()` meet. [import-attributes.md](import-attributes.md) explains how `import()` checks its import attributes as V8 and node's loader do. [strict-mode.md](strict-mode.md) explains strict mode and non-strict mode: which code is which, what each accepts, and how a CommonJS module's non-strict code is parsed, lowered and run.

## The runtime image

The runtime is ordinary Zig, compiled for a freestanding target as a static position-independent executable, one library image for x86_64 and one for aarch64, built into the compiler and linked into each generated binary from there. It has no thread-local storage and only one global variable, the collector's list of weak containers: `jsn_runtime_start` allocates the runtime state and passes it as the first argument of every runtime function and every compiled function. It reaches the operating system through one platform layer: raw system calls on Linux, libSystem functions on macOS and kernel32 functions on Windows. So one image per processor serves every operating system.

## eval and Function

jsn does not support `eval`. It compiles programs ahead of time, and a direct `eval` runs source text in the scope of its caller, which would need a compiler at run time and every binding the caller can see kept by name. So the parser reports a direct call `eval(...)` as a compile-time error, `eval is not supported: jsn compiles programs ahead of time`, with file, line and column, and the global `eval` function, reached by an indirect call, throws an `EvalError` with the same message.

For the same reason the `Function` constructors are not supported: `new Function`, `Function(...)` and the generator and async function constructors throw an `EvalError` for source text, with a message such as `Function is not supported: jsn compiles programs ahead of time`. With no arguments, `Function` makes an empty function. The runtime has no code that could compile at run time: no parser or lowering for source text and no executable memory, so all of a program's machine code is in the executable when it starts.

## Memory

- The compiler never holds a whole JavaScript source file in memory. Each worker reads through a fixed buffer. `jsn --parse` keeps the syntax tree of one top-level item at a time, so its memory grows with the largest item in a file, not with the size of the file. A compile keeps one module's whole tree while lowering it. Two kinds of file are read whole: a JSON module, and a module with an `await`, which is read a second time for the source lines of its top-level awaits.
- Lowering keeps what each module needs for hoisting and linking, and the generated code. So the memory a compile takes grows with the generated code, not with the size of the source.
- The linker streams the executable to disk part by part. It hands the file at most 8 MiB at a time, because on Windows one write of a whole 100 MiB executable takes about 0.66 s while the same bytes in 8 MiB writes take about 0.03 s, and the smaller writes cost nothing on the other platforms.

[performance.md](performance.md) lists the time and memory targets the performance tests hold the compiler to. [security.md](security.md) and [design-flaws.md](design-flaws.md) list the security risks and design flaws of JavaScript that a planned stricter mode would fix.

## Errors

[error-handling.md](error-handling.md) explains errors in full, in the compiler and in the runtime. The tokenizer, the parser, the loader and the module linker report every error in the program the same way: a line and column in a module and a message. The compiler prints each error with the code it is in, as [errors.md](errors.md) shows, and exits with code 1. It reports errors in load order, and within a module in the order of the file, so the same files always give the same errors.

An error that happens when the program runs, such as a `TypeError`, is a JavaScript exception. An exception or a promise rejection that no code handles is printed to standard error with the code it came from and its call stack, as [errors.md](errors.md#errors-while-a-program-runs) shows, and the program exits with code 1.

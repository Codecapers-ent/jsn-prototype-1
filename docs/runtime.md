# The jsn runtime

Every executable jsn writes holds the jsn runtime: the Zig program in `src/runtime` that gives compiled JavaScript its values, memory, objects, built-ins and event loop. The runtime and standard library are compiled on their own into one runtime package per processor, for x86_64 and for aarch64, and both packages are built into the compiler, so `jsn` is one self-contained file; jsn takes the target processor's package from its own file when it compiles a program and links the parts of it the program can reach into the generated binary ([tree-shaking.md](tree-shaking.md)). `src/runtime/graph.zon` lists what each part of the runtime needs, and `zig build` checks it against the code ([runtime-graph.md](runtime-graph.md)). The generated binary holds the program's compiled code and those parts of the library, and no compiler code. [how-it-works.md](how-it-works.md) explains how the compiler builds the executable and links the runtime into it. [front-end.md](front-end.md) explains how the compiler reads, parses and links the program's modules. This doc explains how the runtime works, for someone about to change it.

## State

`jsn_runtime_start`, the function the executable's startup code calls, allocates one runtime state and passes it as the first argument of every runtime function and every compiled function. The runtime keeps its state there and not in global variables or thread-local storage, because the image is placed at an address the linker picks and runs on operating systems with different conventions for both. The one global variable is the collector's list of weak containers, which [garbage-collection.md](garbage-collection.md#clearing) explains. The state holds the heap, the intern table, the realm's built-ins, the module records, the job queue, the timers and the pending exception.

The runtime keeps two kinds of memory. The heap holds every JavaScript value that needs memory, and the garbage collector frees it. System memory holds the runtime's own tables and queues, such as the intern table, the job queue and the module records, and the runtime frees each block itself. Both take their pages from the platform layer.

## Startup

`jsn_runtime_start` runs the program in order:

1. It adds the load address to every pointer in the image that the linker recorded, because macOS loads executables at a random address.
2. It creates the realm: every intrinsic object, such as `Object.prototype` and `Array`, and the global object.
3. It reads the program info table and makes one record per module, then runs each module's `instantiate` function, which gives each of the module's global cells its first value, creates its hoisted functions and leaves its `let`, `const` and `class` bindings empty.
4. It evaluates the module graph with the specification's Evaluate and InnerModuleEvaluation algorithms, so cycles and modules with top-level `await` run in the order the specification gives. [runtime-abi.md](runtime-abi.md) explains the records the linker writes, the functions compiled code calls and how modules are linked and evaluated.
5. It runs the event loop until nothing is left that keeps the program alive, such as a timer, an open socket or a signal listener.
6. It exits with code 0, or prints `Uncaught` and the value to standard error and exits with code 1 after an uncaught exception or an unhandled rejection. When nothing is left to run and the entry module is still waiting, because a top-level `await` never settled, it prints node's warning `Warning: Detected unsettled top-level await at <file URL>:<line>` with the source line and a caret, once for each module still waiting at an `await`, and exits with code 13 as node does. Each top-level `await` calls `jsn_module_await`, which keeps the text after the file URL on the module's record before it awaits; the compiler builds that text from the source, which it reads a second time for a module that has an `await`, since the tokenizer streams the source without keeping it.

## Values

Every JavaScript value is a 64-bit word, NaN-boxed. A word whose top 16 bits are one of the tags below is a tagged value with a 48-bit payload. Every other word is an f64, the number. Every NaN a computation makes is stored as the one canonical NaN, so it never looks like a tag.

| Top 16 bits | Value | Payload |
| --- | --- | --- |
| `0xFFFA` | A special value. | 0 `undefined`, 1 `null`, 2 `false`, 3 `true`, 4 empty, 5 exception. |
| `0xFFFB` | A string. | The address of its heap cell. |
| `0xFFFC` | A symbol. | The address of its heap cell. |
| `0xFFFD` | A BigInt. | The address of its heap cell. |
| `0xFFFE` | An object, of any class. | The address of its heap cell. |

[values-and-objects.md](values-and-objects.md) explains values, conversions, operators, strings, objects and functions in full.

Numbers are always f64. The empty value marks a binding before its declaration runs, a hole in an array and a finished iterator. The exception value is what a function returns when it throws, with the thrown value in the runtime state.

## Garbage collector

The collector is a non-moving mark-sweep collector that stops the program while it runs. Because cells never move, compiled code and runtime functions can hold raw pointers into the heap in registers and on the stack. [garbage-collection.md](garbage-collection.md) explains it in full.

- **Heap.** Small cells come from 64 KiB blocks of one cell size each, in 36 size classes up to 16 KiB. A block's header gives its cell size, so any address inside a cell finds the start of the cell. Larger cells are mapped one at a time.
- **When it runs.** An allocation collects first once more than the threshold has been allocated since the last collection: the bytes live after that collection, and at least 8 MiB.
- **Roots.** The collector marks from every word of the runtime state, its job, timer and immediate queues, the symbol registry, the module records and every global cell of the program. Then it saves the general-purpose registers to the stack and scans the stack of the running code up to its top, and the stacks of the coroutines that resumed it.
- **Conservative stacks.** A word on a stack marks a cell when it is a NaN-boxed pointer value or a raw pointer into a cell, interior pointers included. Inside a cell, the collector knows where each kind of cell keeps its pointers, and scans the words an object class adds after the four common ones the same way it scans a stack.
- **Sweep.** Every cell left unmarked goes back on its size class's free list, an empty block goes back to the unused blocks and a dead large cell is unmapped. A dead generator or async function gives its coroutine stack back.
- **Weak references.** The intern table, `WeakMap`, `WeakSet`, `WeakRef` and `FinalizationRegistry` drop the cells only they reach. `WeakMap` values are ephemerons, and `FinalizationRegistry` callbacks run as jobs.

Stores into heap cells are plain stores, because the collector marks the whole heap each time.

## Strings

A string is a sequence of UTF-16 code units. A string cell stores its units one byte each when every unit is below 256, and two bytes each otherwise. Concatenating long strings makes a rope cell that holds the two halves. The runtime flattens a rope into one string cell the first time its units are read, so building a string piece by piece takes linear time. String constants in compiled code are WTF-8 bytes, and the runtime makes each one into a string cell once and caches it in a global cell of the program. Console output is UTF-8.

The intern table keeps one string cell for each distinct property name, so property tables compare keys by address.

## Objects and prototypes

Every object starts with four words: a header, its prototype, its property table and its elements. Each object class, such as an array, a function, a `Map` or a promise, adds words of its own after them.

- **Properties.** A property table stores an object's own properties in insertion order, with the key, the value or getter, the setter and the attributes of each. A table with many properties adds a hash index. Keys are interned strings, symbols or array indexes, so two keys are equal exactly when their words are equal.
- **Elements.** An array keeps its indexed values in a dense value array, with the empty value for holes, while every element is an ordinary writable, enumerable and configurable data property. An element with other attributes, an accessor element or an index far past the end moves every element into the property table.
- **Internal methods.** The runtime implements the essential internal methods of the specification, such as `[[Get]]`, `[[Set]]` and `[[DefineOwnProperty]]`, with the ordinary algorithms. Each exotic class, such as arrays, string wrappers, module namespaces, typed arrays and proxies, overrides the methods the specification gives it. Arguments objects are ordinary, because a module's code is strict and they are never mapped.
- **Prototypes.** A property read walks the prototype chain from the object up. The realm creates every intrinsic prototype at startup, and classes and `Object.create` link new objects into the chain.

## Functions, closures and environments

A function object of compiled code holds a pointer to a function info record, its captured environment and its home object. The function info record, which the linker writes, holds the code address, the name, the `length` and the kind: normal, arrow, method, getter, setter, generator, async, async generator, class constructor and so on. Native built-ins are Zig functions with the same signature as compiled functions, so the runtime calls both the same way. Bound functions and proxies are function objects of their own classes.

An environment is a heap cell with a header, a pointer to its parent environment and one slot per captured binding. Compiled code holds environments as raw pointers and reads their slots with plain loads, so a closure's access to a captured variable costs one load per scope level. Arrow functions read `this`, `new.target`, `arguments` and `super` from the environment of the function around them.

## Exceptions

A runtime function or compiled function that throws stores the thrown value in the runtime state and returns the exception value. Its caller checks the result and jumps to its handler, or returns the exception value to its own caller. `catch` takes the pending value out of the runtime state. A `finally` block runs for a normal completion, a thrown exception, a `return`, a `break` and a `continue`, and so does the `return()` of a generator, which the runtime delivers as a special pending completion. Error objects have a `stack` accessor that builds the text on its first read, which `Uncaught` output prints. When `Error.prepareStackTrace` is a function, that first read calls it with V8 CallSite objects for the compiled frames that were running when the error was made, as [call-sites.md](call-sites.md) explains. [code-generation.md](code-generation.md#exceptions) explains how compiled code checks for an exception after each call and how it lowers `try`, `catch` and `finally`, and [error-handling.md](error-handling.md) follows an error from where it is thrown to the report of one nothing caught.

A CommonJS module's non-strict code calls its own runtime functions where non-strict mode differs from strict mode, such as `jsn_non_strict_this` for `this` and `jsn_set_property_non_strict` for a write that fails without an error; [strict-mode.md](strict-mode.md) lists them, and explains the mapped arguments object of `arguments-object.zig`, whose indexes are a non-strict function's parameters.

## Coroutines: generators and async functions

Every generator, async function, async generator and async module body runs on a coroutine: a stack of its own, mapped from the platform with an inaccessible guard page below it. A small assembly routine switches stacks by saving the callee-saved registers and the stack pointer of one stack and loading those of another. [async.md](async.md) explains coroutines, generators, async functions, iteration and promises in full.

- **Generators.** Calling a generator function makes the generator object, and the first `next()` makes its coroutine. `next()` switches to the coroutine, and `yield` switches back with the value. `throw()` resumes the coroutine with the exception value and `return()` with a return completion, so the body's own `catch` and `finally` code runs.
- **Async functions.** Calling an async function makes its promise and runs the body on its coroutine until the first `await`. `await` switches back to the caller after it registers a reaction on the awaited promise. When the promise settles, a job resumes the coroutine with the value, or with the exception value for a rejection.
- **Async generators.** An async generator keeps the queue of requests the specification gives it and combines both mechanisms.
- **Stacks.** A finished coroutine's stack goes to a pool for the next coroutine, so a program that makes many short-lived generators maps few stacks. [stack-limits.md](stack-limits.md) explains how deep code may recurse on a coroutine stack and on the main stack, and how the runtime throws a `RangeError` before either runs out.

## The event loop

The event loop follows Node's, which is built on libuv, so a program prints its lines in the order Node prints them. [event-loop.md](event-loop.md) explains it in full, with the places where it still differs from Node.

- **Ticks and microtasks.** `process.nextTick` callbacks wait in one queue, and promise jobs and `queueMicrotask` callbacks in another. The runtime empties both after the module graph has evaluated and after every callback.
- **Each turn.** The loop waits for sockets or for the next timer, then runs socket callbacks, message port messages, immediates, close callbacks and the timers that are due. Signals are delivered between callbacks.
- **Files, name lookups, compression and slow cryptography.** These run on the loop's own thread, as immediates.
- **The end.** The loop ends when nothing is left that keeps the program alive. A timer or socket after `unref()` doesn't.
- **Rejections.** A promise rejected with no handler, once both queues are empty, goes to the process's listeners. If none takes it, the program ends with `Uncaught` and the reason on standard error and exit code 1.

## The built-ins

The realm holds every built-in object of ECMAScript 2025, from `Object` and `Array` to `Promise`, `Proxy`, the iterator helpers and the typed arrays. Each area of built-ins is one file in `src/runtime/builtins`, and the registry installs on the realm at startup each one the executable keeps, as [tree-shaking.md](tree-shaking.md) explains. [builtin-internals.md](builtin-internals.md) explains how an area is put together and the internals of the Map and Set tables, Proxy, typed arrays, Date, number formatting and `inspect`. [intl.md](intl.md) explains `Intl`, which has locale data for English only, and [temporal.md](temporal.md) explains `Temporal`. The built-in Node.js modules, such as `node:path`, are native Zig modules dispatched from `builtins/node-modules.zig`, with a few shared helpers in `builtins/node-native.zig`, as [node-modules.md](node-modules.md) explains, the `Bun` global is made by `builtins/bun-global.zig`, as [bun-global.md](bun-global.md) explains, with the URL globals and `node:url` in [url.md](url.md), `Event` and `EventTarget` in [event-target.md](event-target.md), `AbortController` and `AbortSignal` in [abort.md](abort.md), `TextEncoder`, `TextDecoder`, `atob` and `btoa` in [encoding.md](encoding.md), the ports of StringBytes, simdutf, nbytes and V8's UTF-8 code in [string-bytes.md](string-bytes.md), `node:events` in [events.md](events.md), the stream classes in [streams.md](streams.md) the file system in [file-system.md](file-system.md), cryptography in [crypto.md](crypto.md) the terminal streams in [tty.md](tty.md), readline in [readline.md](readline.md), performance timing in [perf-hooks.md](perf-hooks.md), async context in [async-hooks.md](async-hooks.md) name resolution in [dns.md](dns.md) child processes in [child-process.md](child-process.md), workers, forks and `node:cluster` in [worker-threads.md](worker-threads.md) networking in [networking.md](networking.md), UDP sockets in [dgram.md](dgram.md), HTTP and HTTPS in [http.md](http.md), HTTP/2 in [http2.md](http2.md), `fetch` and the classes node takes from undici in [fetch.md](fetch.md), SQLite in [sqlite.md](sqlite.md), the test runner in [test.md](test.md) and `node:v8`'s heap statistics in [v8.md](v8.md). A TypeScript class with decorators calls the functions of `node:internal/typescript-decorators`, as [typescript-decorators.md](typescript-decorators.md) explains. A JSX element in a `.tsx` file calls the factory the program defines, as [typescript-jsx.md](typescript-jsx.md) explains, so it needs nothing from the runtime. A block with `using` declarations disposes of its values with `jsn_using_stack`, `jsn_using_add` and `jsn_using_dispose`, as [using-declarations.md](using-declarations.md) explains.

The runtime also gives programs the globals of Node that JavaScript programs use most: `console` with `console.log` and its relatives, formatted the way Node's `util.inspect` formats them, and the timer functions. `console.log` writes each line with one write call. A failed write to standard output is handled as node 26 handles it: node queues an `'error'` event on `process.stdout` for its next tick, and failed writes before that tick share the event. The first event is ignored and the next one ends the program with exit code 1. `console.process_failed_writes` stands for node's tick queue: it runs after the entry module when its graph has no top-level await (node evaluates such a module synchronously), after each turn of the microtask queue and after each timer and immediate.

Regular expressions run on the runtime's own engine: a parser from the pattern to a tree and a backtracking matcher with every flag of ECMAScript 2025, `v` included. [regexp.md](regexp.md) explains the engine in full. BigInts store their magnitude as 64-bit limbs and compute with Zig's big integer library.

## eval and Function

`eval` is not supported, because jsn compiles programs ahead of time: a direct call `eval(...)` is a compile-time error, and the global `eval` function throws an `EvalError` with the message `eval is not supported: jsn compiles programs ahead of time`.

The `Function`, `GeneratorFunction`, `AsyncFunction` and `AsyncGeneratorFunction` constructors are not supported for the same reason. Each converts its arguments to strings, as `CreateDynamicFunction` does, and then throws an `EvalError` such as `Function is not supported: jsn compiles programs ahead of time`. `Function` with no arguments makes an empty function.

## The platform layer

The runtime reaches the operating system only through its platform layer: writing to standard output and standard error, mapping and protecting pages, the clocks, sleeping, random bytes, the local time zone and ending the process.

| Operating system | How the runtime calls it |
| --- | --- |
| Linux | Raw system calls. |
| macOS | Functions in libSystem, whose addresses the startup code passes in a table. |
| Windows | Functions in kernel32.dll and `ProcessPrng` in bcryptprimitives.dll, whose addresses the startup code passes in a table, called with the Windows x64 calling convention. |

The executable writers import exactly the functions the platform layer names, in its order, so the table and the imports always agree. [executables.md](executables.md#the-platform-interface) explains each operating system's side in full.

## Tests

Each runtime file has unit tests in the file of the same name ending in `.test.zig`, which run on the host against a test platform. `zig test -fllvm src/runtime/runtime.zig` runs them alone, and `zig build test` runs them with the compiler's. [testing.md](testing.md) explains every kind of test.

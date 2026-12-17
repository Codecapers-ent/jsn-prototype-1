# Built-in Node.js modules

jsn gives some of node's built-in modules, such as `node:path`, to a program that imports them. A module is either a native module, implemented in Zig in the runtime, or a JavaScript module in `src/node`, which jsn compiles into the program ahead of time like any other module of the program. Embedded JavaScript is banned, so the JavaScript modules that remain are being replaced with native ones, as [Native modules](#native-modules) explains. The executable holds only the built-in modules the program imports, as machine code, and no source text. This doc explains how a specifier reaches one of these modules, how a module calls into the runtime for what JavaScript cannot do, and what a person adding a module must know.

| Module | Source | What it gives |
| --- | --- | --- |
| `node:assert` | native | `AssertionError` and `fail`. Calling `assert` itself and the other methods, such as `equal`, `deepStrictEqual` and `throws`, and `node:assert/strict`, are not here yet. |
| `node:buffer` | `src/node/buffer.js` | `Buffer`, with every encoding node has, its read and write methods for numbers, `isUtf8`, `isAscii`, `isLatin1`, `atob`, `btoa`, `constants`, `kMaxLength`, `kStringMaxLength` and `INSPECT_MAX_BYTES`. `transcode` is undefined, as in a node built without ICU, and `Blob`, `File` and `resolveObjectURL` are not here yet. |
| `node:events` | native | `EventEmitter`, `once`, `on`, `getEventListeners`, `listenerCount`, `getMaxListeners`, `setMaxListeners`, `addAbortListener`, `errorMonitor`, `captureRejectionSymbol` and the rest of node's `events`, but `EventEmitterAsyncResource`, which needs `node:async_hooks`. |
| `node:module` | native | `createRequire`, `isBuiltin`, `builtinModules` and `Module`, from the CommonJS loader, as [module-formats.md](module-formats.md) explains. |
| `node:path` | `src/node/path.js` | Every function of node's `path`, for POSIX and Windows paths, with `path.posix` and `path.win32`. |
| `node:path/posix` | native | `path.posix` as a module. |
| `node:path/win32` | native | `path.win32` as a module. |
| `node:process` | native | The `process` global as its default export, with its methods and properties as named exports, as the next section explains. |
| `node:querystring` | native | `parse`, `stringify`, `escape`, `unescape`, `unescapeBuffer`, and `decode` and `encode` as other names for `parse` and `stringify`. |
| `node:string_decoder` | native | `StringDecoder`, with `write`, `end`, the legacy `text`, `lastChar`, `lastNeed` and `lastTotal`, in every encoding `node:buffer` has. |
| `node:timers` | native | The global `setTimeout`, `setInterval`, `setImmediate` and their `clear` functions, with `promises`, which is `node:timers/promises`. |
| `node:timers/promises` | native | `setTimeout`, `setImmediate` and `setInterval` that give promises and async iterators, with an `AbortSignal` and the `ref` option, and `scheduler` with `wait` and `yield`. |
| `node:util` | native | `format`, `formatWithOptions`, `inspect`, `types`, `promisify`, `callbackify`, `isDeepStrictEqual`, `isPartialDeepStrictEqual`, `MIMEType`, `MIMEParams`, `parseArgs`, `diff`, `debounce`, `throttle`, `deprecate`, `debuglog`, `inherits`, `stripVTControlCharacters`, `styleText`, `aborted`, `markPromiseAsHandled`, the transferable abort helpers, `TextEncoder` and `TextDecoder`. |
| `node:util/types` | native | `util.types` as a module: `isPromise`, `isMap`, `isProxy` and the other checks of what kind of built-in object a value is. |

## From a specifier to a module

```mermaid
flowchart LR
    specifier[/"import ... from 'node:path'<br>or 'path'"/] --> resolve["__compile_resolve_specifier<br>in compiler.zig"]
    resolve -->|"a built-in name"| builtin["module path node:path"]
    resolve -->|"anything else"| file["a file path,<br>with ./ kept before node:"]
    builtin --> open["open_module<br>reads the embedded source"]
    file --> disk["the file opener<br>reads the disk"]
    open --> pipeline["tokenizer, parser,<br>lowering, backend"]
    disk --> pipeline
```

- **The table.** `src/lib/node-modules.zig` lists every built-in module by name, such as `path` or `path/posix`, with either its JavaScript source, which `@embedFile` builds into the compiler, or its native description: the names it exports and the modules it depends on. So the compiler carries the modules, and a program needs no files beside it.
- **Resolving.** `__compile_resolve_specifier` in `compiler.zig` resolves every specifier of every `import`, `export ... from` and `import()` with a string literal. A specifier that names a built-in module, as `node:<name>` or as the bare `<name>` as node allows, resolves to the module path `node:<name>`, whatever module imports it. So every import of `node:path` or `path` in a program is the same module, loaded once. A specifier with the `node:` scheme and a name jsn has no module for resolves as a file path and fails as a missing file, as does a bare name jsn has no module for.
- **Files named like a module.** A file path that resolves to something starting with `node:`, such as `./node:path`, keeps its leading `./`, so a file is never read as a built-in module.
- **Opening.** `open_module` and `close_module` in `compiler.zig` stand in front of the file opener: for a `node:` path they hand the tokenizer a fixed reader over the embedded source, and for any other path they call the file opener as before. From there a built-in module goes through the same stages as the program's own modules, in a load worker, as [how-it-works.md](how-it-works.md) explains. A native module has no file to open: the load worker builds its lowered module from its description instead, as the next section explains.
- **Imports between built-in modules.** A built-in module imports another by its `node:` specifier, such as `node:path/posix` importing `node:path`.

A built-in module is an ordinary module of the program from then on: it has a place in the load order, its own functions and environment, and the module linker links its imports and exports like any other. Its path, `node:path`, is what an error message or a stack would name.

## Native modules

A native module is a built-in module implemented in Zig in the runtime, in `src/runtime/builtins/node-modules.zig`, with no JavaScript source anywhere. The table in `src/lib/node-modules.zig` describes it by the names it exports, in order, and the specifiers of the modules it depends on. `src/lib/native-module.zig` builds its lowered module from that description, in the load worker, so the linker, the module linker and the runtime treat it as a module like any other:

```mermaid
flowchart LR
    table["node-modules.zig<br/>exports and dependencies"] --> build["native-module.zig<br/>builds the lowered module"]
    build --> cells["one program cell per export,<br/>one for the namespace"]
    build --> body["body function calls<br/>jsn_native_module_evaluate"]
    body --> runtime["builtins/node-modules.zig<br/>fills the export cells"]
    deps["dependencies, as static requests"] --> runtime
```

- **Cells and exports.** The module has one program cell per export and one for its namespace object. Its instantiate function sets each export cell to EMPTY, so a read before the body runs throws as a read of an uninitialized binding does, and fills the namespace cell with `jsn_module_namespace`, as a lowered module's instantiate function does. The module linker resolves imports of the module against its export cells, so an imported binding is the exporter's cell, live as any other, and the namespace object, `require` and dynamic `import()` give what they give for a JavaScript module. The module's path is its identity, so `node:path/posix` and `path/posix` are the one module.
- **Dependencies.** Each dependency is a static request, so the runtime evaluates it before the native module's body, in the order the description lists them. The implementation reads a dependency's exports from its export cells, by the dependency's position in the description.
- **The body.** The body function calls `jsn_native_module_evaluate` with the module's index. The runtime tells the module by its path and runs its implementation, which fills each export cell once, with values it makes in Zig or takes from a dependency or the global object. A path with no implementation is a disagreement between the table and the runtime, and asserts.
- **Globals.** A native module that defines globals, such as `node:internal/globals/buffer`, is marked and evaluated before the entry module as a JavaScript one is, and its implementation defines the globals on the global object with node's attributes.

[builtin-internals.md](builtin-internals.md#how-a-built-in-function-works) explains how a built-in function is defined in Zig, installed and called. The native modules are `node:assert`, `node:events`, `node:module`, `node:path/posix`, `node:path/win32`, `node:process`, `node:querystring`, `node:string_decoder`, `node:timers`, `node:timers/promises`, `node:util`, `node:util/types`, every `node:internal/globals/` module, `node:internal/primordials`, `node:internal/warnings`, `node:internal/assert/myers_diff`, `node:internal/util/colors`, `node:internal/errors`, `node:internal/mime`, `node:internal/typescript-decorators`, `node:internal/util/comparisons`, `node:internal/util/debounce`, `node:internal/util/diff`, `node:internal/util/throttle`, `node:internal/util/types`, `node:internal/commonjs` and the `node:internal/util/parse_args/` modules. Some assemble their exports from another module or the global object, which is what their JavaScript file did; the others, such as `DOMException`, the primordials, the warnings and the Myers diff, are implemented in Zig in their own files under `src/runtime/builtins/`, as [builtin-internals.md](builtin-internals.md#how-a-built-in-function-works) explains. The JavaScript modules that remain, 4 files in `src/node`, are replaced in the same way: `node:buffer` and its internal parts, and `node:path` last, since other modules read its halves. A module whose implementation is node's own JavaScript is rewritten in Zig against the runtime's object and function helpers, with its examples and compatibility checks unchanged, so a replacement that changes behaviour fails the same tests the JavaScript module passed.

## Errors with a code

Node throws errors with a `code`, such as `ERR_INVALID_ARG_TYPE`, whose messages programs read and compare. `node:internal/errors`, native in `src/runtime/builtins/node-errors.zig`, gives the built-in modules node's classes for them and node's validators, such as `validateNumber`, which throw them. Each class makes an error of node's base class, such as `TypeError`, with `code` as its one own enumerable property and a `toString` that gives `TypeError [ERR_INVALID_ARG_TYPE]: ...`, as node's do. The messages are node's, word for word: `describeReceived` describes a value as node does, such as `type number (1)` or `an instance of Object`, and a large number it received gets a `_` between each group of three digits.

```mermaid
flowchart LR
    call[/"emitter.on('x', 1)"/] --> validate["validateFunction<br>in node:internal/errors"]
    validate --> error["new ERR_INVALID_ARG_TYPE<br>('listener', 'Function', 1)"]
    error --> message["The &quot;listener&quot; argument must be<br>of type function. Received type number (1)"]
```

## node:assert

`node:assert`, in `src/runtime/builtins/node-assert.zig`, follows node's `lib/assert.js` and `lib/internal/assert/assertion_error.js` from v26.15.0. This increment gives the two pieces the other assertion functions build on:

- **`AssertionError`** is a subclass of `Error` whose `code` is `ERR_ASSERTION`. Its options carry the `actual` and `expected` values, the `operator` that compared them, a `message` of the caller's own, the `diff` form (`simple` unless the options name another) and `stackStartFn`, the function the stack starts below, which it hands to `Error.captureStackTrace`. With no message, or a `null` one, it generates the message from the values and the operator, as node does: a diff of the two values, made with `node:internal/assert/myers_diff`, for the strict operators, the two values for `deepEqual` and `notDeepEqual`, and `<actual> <operator> <expected>` for every other operator. `generatedMessage` is true when the message given is falsy, also when a falsy message such as `0` or `""` is kept as it is. A `Symbol` message becomes its text. Its `toString` gives `AssertionError [ERR_ASSERTION]: <message>`.
- **`fail(message)`** throws an `AssertionError` with the operator `fail` and no actual or expected value: `Failed` with no message, the message as it is otherwise, and an `Error` given as the message thrown as it is. Arguments after the message are ignored, as node ignores them, so the older `fail(actual, expected, message, operator)` form reads its first argument as the message.

The values in a generated message are written with the runtime's `inspect`, at every depth and without a custom inspect method. jsn's `inspect` reads only its `depth` and `customInspect` options so far, so an object in a diff is written in jsn's compact form and in key order, where node writes it over several lines with its keys sorted. The header, the `+ actual - expected` line and the diff itself are node's.

The default export is the `assert` function, with `AssertionError` and `fail` as its properties and as named exports. Calling `assert` itself is node's alias of `assert.ok`, which is not here yet, so a call throws an `Error` that names the missing piece rather than passing a check it did not run. The other methods, `ok`, `equal`, `deepEqual`, `deepStrictEqual`, `throws` and the rest, the `Assert` class and `node:assert/strict` are not here yet either, as [scope.md](scope.md) lists.

## node:events

The native `node:events`, in `src/runtime/builtins/node-events.zig`, follows node's own `lib/events.js`: `EventEmitter` is a function, not a class, so a subclass written as a function can call `EventEmitter.call(this)`. An emitter keeps its listeners in `_events`, an object with a null prototype, one function for an event with one listener and an array for an event with more, which is why `console.log` shows an emitter as node does. `once` wraps a listener in a function bound to its state, whose `listener` property is the original, which `listeners` unwraps and `rawListeners` does not. An emitter made with `captureRejections` passes a promise a listener returns and that rejects to its `Symbol.for("nodejs.rejection")` method, or else to its `"error"` event, in a microtask. `events.once` and `events.on` work with any object that has `on` or `addEventListener`.

```mermaid
sequenceDiagram
    participant Program
    participant Emitter as EventEmitter
    participant Listener
    Program->>Emitter: emit("data", 1)
    Emitter->>Emitter: copy the listeners of "data"
    loop each listener, in order
        Emitter->>Listener: call with this = the emitter
        Listener-->>Emitter: a promise, with captureRejections
    end
    Emitter-->>Program: true, or false with no listener
```

An `"error"` event with no listener throws: the error itself when it is an `Error`, or node's `ERR_UNHANDLED_ERROR` with the value in its message and as its `context`. A listener of `errorMonitor` sees an `"error"` event before its listeners do. Node warns with a `MaxListenersExceededWarning` when an emitter has more listeners for an event than its limit, which jsn does not yet, because it has no `process.emitWarning`, as [scope.md](scope.md) says.

## node:buffer

`node:buffer` is node's own `lib/buffer.js` and `lib/internal/buffer.js` from v26.15.0, so a Buffer behaves as node's does, its errors included. A Buffer is a `FastBuffer`, node's subclass of `Uint8Array`, and the `Buffer` global, which the native `node:internal/globals/buffer` defines, is the module's `Buffer`. What node's code reads from its C++ binding, `internalBinding('buffer')`, comes from `node:internal/buffer-binding`, in `src/node/internal/buffer-binding.js`.

```mermaid
flowchart LR
    program["Program: Buffer.from(text, 'base64')"] --> buffer["node:buffer<br/>node's lib/buffer.js"]
    buffer --> internal["node:internal/buffer<br/>FastBuffer, number reads and writes"]
    buffer --> binding["node:internal/buffer-binding"]
    internal --> binding
    binding --> natives["import.meta.jsn<br/>src/runtime/builtins/node-buffer.zig"]
    binding --> typed["Uint8Array methods<br/>copy, fill, swap"]
```

- **Strings and bytes.** The natives in `src/runtime/builtins/node-buffer.zig` turn bytes into a string and a string into bytes in node's encodings, `utf8`, `utf16le`, `latin1`, `ascii`, `base64`, `base64url` and `hex`, as node's C++ does: a byte that starts no valid UTF-8 sequence becomes U+FFFD by the WHATWG rules V8 follows, a lone surrogate is written as U+FFFD, a write leaves out a character that does not fit whole, base64 reads either alphabet, skips other characters and stops at `=`, and hex stops at the first pair that is not two digits.
- **Comparing and searching.** `Buffer.compare`, `buf.compare`, `buf.equals`, `indexOf`, `lastIndexOf` and `includes` call the natives `bufferCompare`, `bufferIndexOf` and `bufferIndexOfByte`, which follow node's rules for negative and too large offsets. A search for a string first writes it into bytes in the search's encoding.
- **Copying, filling and swapping.** `copy`, `fill` with a string or bytes, and `swap16`, `swap32` and `swap64` use `Uint8Array`'s `set` and `copyWithin` in `node:internal/buffer-binding`, where node uses C++.
- **The pool.** As in node, `Buffer.from` of a short string and `Buffer.allocUnsafe` cut small buffers from a shared 8 KiB pool. jsn's memory for an `ArrayBuffer` is always cleared, so `allocUnsafe` gives zeros.
- **Limits.** `kMaxLength` is the largest `ArrayBuffer` jsn makes, 4 GiB, where node allows 2⁵³ - 1, and `kStringMaxLength` is the longest string, 536870888 units, as in node.
- **Inspecting.** `console.log` shows a Buffer as node does, `<Buffer 68 69>`, through the `util.inspect.custom` method node's code gives `Buffer.prototype`, with at most `INSPECT_MAX_BYTES` bytes and the Buffer's own properties after them.

## node:util and node:timers

`node:util`, in `src/runtime/builtins/node-util.zig`, is node's `lib/util.js` from v26.15.0 rewritten in Zig, so it gives node's results and errors word for word. Its internal parts are native in the same way: `node:internal/util/parse_args/parse_args` and its `utils`, in `node-parse-args.zig` and `node-parse-args-utils.zig`, give `util.parseArgs` with node's errors and codes, and the CommonJS loader, `node:internal/commonjs` in `node-commonjs.zig`, gives `node:module` its `Module`, `createRequire`, `isBuiltin` and `builtinModules`. `node:timers/promises`, in `src/runtime/builtins/node-timers-promises.zig`, is the same kind of rewrite. Node's code reads JavaScript's built-ins through `primordials`, such as `ArrayPrototypePush(list, value)`. jsn gives the same names in the native `node:internal/primordials`, in `src/runtime/builtins/node-primordials.zig`, which builds them when it evaluates from the built-ins as they are then, before a program can change them: a method of a prototype becomes a function that takes `this` as its first argument, a getter becomes a function such as `TypedArrayPrototypeGetSymbolToStringTag`, and `Promise`'s static methods are bound to `Promise`. The native modules that follow node's code capture the primordials and validators they use when they evaluate, as node's modules do, so a program that changes a prototype afterwards does not change them.

```mermaid
flowchart LR
    node[/"node's lib/util.js and<br>lib/internal/util/*.js"/] --> rewrite["rewritten in Zig"]
    rewrite --> util["node-util.zig and<br>the node:internal/util files"]
    primordials["node:internal/primordials"] --> util
    errors["node:internal/errors"] --> util
    runtime["runtime inspect and format<br>src/runtime/inspect.zig"] --> util
    util --> program[/"import util from 'node:util'"/]
```

- **Kinds of object.** `util.types`, in the native `node:internal/util/types` in `src/runtime/builtins/node-util-types.zig`, asks the runtime what kind of object a value is, which reads the object's kind, such as a `Map`, a `Proxy` or an async function, and so gives the right answer for an object whose prototype a program changed. The typed array checks read `%TypedArray%.prototype[Symbol.toStringTag]`, as node does.
- **Deep equality.** `isDeepStrictEqual` and `isPartialDeepStrictEqual` come from the native `node:internal/util/comparisons` in `src/runtime/builtins/node-comparisons.zig`, a Zig rewrite of node's `lib/internal/util/comparisons.js` that `node:assert` uses too, with its checks for `Buffer` and `KeyObject` left out until jsn has them.
- **Formatting.** `format` and `formatWithOptions` call the runtime's `format`, which `console.log` uses, and `inspect` gathers its options as node does and hands them to the runtime's `inspect`, which reads `depth`, with `null` for every level, and `customInspect`, and calls each value's `util.inspect.custom` method, nested ones too, with the depth left, the options and `inspect`, as [builtin-internals.md](builtin-internals.md) explains. When it loads, `node:util` gives its `inspect` to the runtime, so a custom method gets the same function from `console.log`.
- **Warnings.** The native `node:internal/warnings`, in `src/runtime/builtins/node-warnings.zig`, writes a warning to standard error in a later microtask, as `process.emitWarning` does, in node's words, such as `(node:1234) [DEP0174] DeprecationWarning: ...`, with node's hint about `--trace-deprecation` after the first one. `util.deprecate` warns the first time its function is called, once for each code.
- **Timers.** `node:timers` gives the global timer functions, so a timer from either runs in the same order. `node:timers/promises` adds a `util.promisify.custom` property to the global `setTimeout` and `setImmediate`, so `util.promisify(setTimeout)` gives its `setTimeout`, as in node. Its `setInterval` gives an async iterator that keeps one interval timer and hands each tick to the next `next()` call, queueing requests in order as an async generator does.

## Globals

Some of node's globals, such as `EventTarget` and `atob`, come from internal modules under `node:internal/globals`, each native, implemented in Zig under `src/runtime/builtins/`: `node-event-target.zig`, `node-abort.zig`, `node-clone.zig`, `node-encoding.zig`, `node-dom-exception.zig` and `node-globals-process.zig`, with the helpers they share in `node-shared.zig`. Each one puts its globals on the global object when it runs, with the attributes node gives them: a class is writable, configurable and not enumerable, and a function such as `atob` or `structuredClone` is enumerable as well.

| Module | Globals |
| --- | --- |
| `node:internal/globals/abort` | `AbortController` and `AbortSignal`, with `AbortSignal.abort`, `AbortSignal.timeout`, whose timer does not keep the program running, and `AbortSignal.any`. |
| `node:internal/globals/buffer` | `Buffer`, the `Buffer` of `node:buffer`. |
| `node:internal/globals/clone` | `structuredClone`, which copies through the HTML structured clone algorithm, keeps cycles and shared references, moves the ArrayBuffers in its `transfer` option, and throws a `DataCloneError` for a value it cannot copy. |
| `node:internal/globals/dom-exception` | `DOMException`, with its legacy codes and their constants. |
| `node:internal/globals/encoding` | `TextEncoder`, `TextDecoder` for UTF-8, UTF-16LE and windows-1252, and node's forgiving `atob` and `btoa`. |
| `node:internal/globals/event-target` | `Event`, `EventTarget` and `CustomEvent`. |
| `node:internal/globals/process` | `process`, as [the process global](#the-process-global) explains. |

A program holds only the ones it uses, as with the other built-in modules, although nothing imports them:

```mermaid
flowchart TB
    code[/"new AbortController()"/] --> lower["lowering: an unresolved name<br>note_global in lower-context.zig"]
    lower --> mask["LoweredModule.global_modules,<br>a bit for each module that defines one"]
    mask --> load["__compile_load_global_modules<br>adds node:internal/globals/abort<br>as a dynamic import"]
    load --> flag["the linker sets module_flag_globals<br>on its ModuleInfo"]
    flag --> run["run_program: evaluate_global_modules<br>runs it before the entry module"]
```

- **Finding them.** When lowering reads, writes or takes the `typeof` of a name no binding declares, `note_global` looks it up in `global_modules` in `src/lib/node-modules.zig` and sets the bit of the module that defines it. `globalThis` and `global` set every bit, since code can reach any global through them. A module that defines globals sets none: it imports what it needs from another, as `node:internal/globals/abort` imports `EventTarget`.
- **Compiling them in.** `__compile_load_global_modules` in `compiler.zig` adds each module of the mask to the module's imports as a dynamic import, the way a module only `import()` names is compiled in without a static link.
- **Running them first.** The linker marks each of these modules with `module_flag_globals`, and `evaluate_global_modules` in `module-records.zig` evaluates each marked module before the entry module, so the globals are there when the program's first line runs. None has a top-level `await`.
- **Errors.** An `Event` keeps its state in a `WeakMap` that only its getters read, as do `AbortSignal`, `TextDecoder` and `DOMException`, so a getter called on another object throws node's `ERR_INVALID_THIS`. An error a listener throws reaches the program as an uncaught exception from a microtask, after the other listeners run, as node's does from `process.nextTick`.

`global`, the global object again, is not one of these: `install` in `src/runtime/builtins/global-object.zig` puts it on the global object with `globalThis`.

## Native functions: import.meta.jsn

Most of a module such as `node:path` is plain JavaScript. What JavaScript cannot do, such as reading the current directory, comes from native functions in the runtime. A built-in module reaches them as `import.meta.jsn`:

- `import_meta_of` in `src/runtime/module-records.zig` makes a module's `import.meta` object the first time the module reads it. When the module's path starts with `node:`, it adds a `jsn` property, an object that `create_native_object` in `src/runtime/builtins/node-native.zig` makes.
- The program's own modules have no such property, because their paths never start with `node:`. A program can import a built-in module, but the module never hands `import.meta.jsn` on.

The native object has a null prototype and these members:

| Member | What it gives |
| --- | --- |
| `cwd()` | The absolute path of the current directory, as `process.cwd()` gives it, from `current_directory` in the platform layer: `getcwd` on Linux and macOS, `GetCurrentDirectoryW` on Windows, converted to WTF-8. When the system cannot give it, it throws node's `ENOENT: no such file or directory, uv_cwd` error. |
| `platform` | The operating system as `process.platform` names it: `linux`, `darwin` or `win32`. |
| `moduleCount()` | How many modules the program has. |
| `moduleIndexOf(meta)` | The index of the module whose `import.meta` object `meta` is, or -1. |
| `moduleIndexOfPath(path)` | The index of the module at `path`, such as `/app/a.js` or `node:path`, or -1. |
| `modulePath(index)` | The path of module `index`. It throws a `TypeError` for an index that names no module, as the next two do. |
| `evaluateModule(index)` | Evaluates module `index` now if it has not run, and gives its namespace, or throws what its evaluation threw. It throws node's `ERR_REQUIRE_ASYNC_MODULE` error for a module that waits on a top-level `await`. |
| `inspect(value, depth or options)` | `value` as node's `util.inspect` gives it, the text `console.log` writes for it, from `inspect_with_depth` or, for an options object, `inspect_with_options` in `src/runtime/inspect.zig`. `depth` is how many levels of nested objects it shows before it names one only by its kind, such as `[Object]`: node's 2 when it is not a number, every level for `Infinity`. Node's errors use it to show a value they did not expect, and `util.inspect` uses it with its `depth` option. |
| `setInspect(inspect)` | Keeps `node:util`'s `inspect`, which the runtime passes to a custom inspect method as its third argument. |
| `format(...values)` | The text `console.log` writes for `values`, with its `%s`, `%d`, `%i`, `%f`, `%j`, `%o`, `%O`, `%c` and `%%` placeholders, from `format_arguments` in `src/runtime/builtins/console.zig`. `util.format` uses it. |
| `typeTag(value)` | What kind of object `value` is, as a short name such as `map`, `promise`, `proxy`, `arguments`, `async_function` or `bigint_wrapper`, or `undefined` for a value that is not an object or is a plain one. `util.types` uses it. |
| `pid()` | The id of the running process, from `process_id` in the platform layer: the `getpid` system call on Linux, `getpid` on macOS and `GetCurrentProcessId` on Windows. Warnings print it as node does. |
| `monotonicMilliseconds()` | A clock in milliseconds that only goes forward, from `monotonic_nanoseconds` in the platform layer. `util.throttle` reads it, as node reads libuv's clock. |
| `bufferSlice(view, encoding, start, end)` | The string of a view's bytes from `start` to `end` in one of node's encodings, which `node:internal/buffer-binding` numbers. It throws node's error when the string would be too long. |
| `bufferWrite(view, string, encoding, offset, length)` | Writes `string` into a view's bytes from `offset`, at most `length` of them, in an encoding, and gives how many it wrote. |
| `byteLengthUtf8(string)`, `stringLengthUtf8(view)` | How many bytes a string takes as UTF-8, and how many UTF-16 units UTF-8 bytes make. |
| `bufferCompare(a, b, aStart, aEnd, bStart, bEnd)` | -1, 0 or 1 as a range of `a`'s bytes sorts before, with or after a range of `b`'s. |
| `bufferIndexOf(view, needle, offset, ucs2, forward)`, `bufferIndexOfByte(view, byte, offset, forward)` | Where bytes or one byte first are from `offset` on, or last are at or before it, or -1, by node's rules for offsets; `ucs2` searches by whole UTF-16 units. |
| `isUtf8(view)`, `isAscii(view)`, `isLatin1(string)` | Whether bytes are valid UTF-8 or all ASCII, and whether a string fits Latin-1. |
| `bufferMaxLength`, `stringMaxLength` | The largest `ArrayBuffer` and the longest string jsn makes. |
| `hrtime()` | The monotonic clock as `[seconds, nanoseconds]`, from `monotonic_nanoseconds` in the platform layer, for `process.hrtime` and `process.hrtime.bigint`. |
| `uptime()` | The seconds since the program started, for `process.uptime`. |
| `memoryUsage()` | `[rss, heapTotal, heapUsed]` in bytes, from the heap: the bytes it has mapped and the bytes it holds in use. |
| `writeStream(fd, chunk)` | Writes a string as UTF-8, or a view's bytes, to standard output (1) or standard error (2), and gives whether the write succeeded. |
| `exit(code)` | Ends the process at once with the low 8 bits of `code`. |
| `setProcessHooks(ticks, beforeExit, exit, writeFailed)` | Keeps the process global's functions that the runtime calls: the tick queue, the `beforeExit` and `exit` events, and a failed `console.log` write. |
| `reportWriteError()` | Writes node's report of an `'error'` event on standard output that nothing listens for. |
| `arch` | The processor as `process.arch` names it: `x64` or `arm64`. |
| `requireFacade(index)` | What `require` gives for ES module `index`: its namespace, with `__esModule` added when it has a default export. |

The module functions are for the CommonJS loader, [module-formats.md](module-formats.md) explains how it uses them.

## The process global

`node:internal/globals/process`, in `src/runtime/builtins/node-globals-process.zig`, makes `process`, an `EventEmitter` as node's is, and `node:process`, in `src/runtime/builtins/node-process-module.zig`, gives it as its default export, with its methods and properties destructured as named exports and its `EventEmitter` methods as wrappers that call them on the process. It has `platform`, `arch`, `pid`, `version`, `versions`, `release`, `title`, `features` and `execArgv`; `cwd()`, `hrtime()` with `hrtime.bigint()`, `uptime()` and `memoryUsage()` with `memoryUsage.rss()`; `exit()` and `exitCode`; `nextTick()`; `emitWarning()`; and `stdout` and `stderr`. The natives it needs are in `src/runtime/builtins/node-process.zig`, which it calls directly.

The runtime runs the parts of the process that belong to the event loop through four hook functions the module gives it:

```mermaid
flowchart TD
    entry["entry module"] --> ticks["tick queue:<br/>process.nextTick callbacks,<br/>failed write reports"]
    ticks --> jobs["microtasks:<br/>promise jobs, queueMicrotask"]
    jobs -->|"a tick ran or a job queued one"| ticks
    jobs --> loop["timers and immediates,<br/>each followed by ticks and microtasks"]
    loop -->|"nothing left to run"| before["'beforeExit' event"]
    before -->|"a listener started more work"| loop
    before --> exit["'exit' event with the exit code;<br/>a listener can change process.exitCode"]
    exit --> done["the program ends"]
```

- **The tick queue.** `process.nextTick` adds a callback to the queue, and `drain_microtasks` in `src/runtime/event-loop.zig` runs it before the microtasks, again and again while either has work, as node's `processTicksAndRejections` does. After an entry module that ran synchronously the ticks come first, and after one with a top-level `await` the microtasks do, as in node 26.
- **Ending.** When nothing is left to run, the runtime emits `'beforeExit'` with `process.exitCode`, and runs the event loop again while a listener started more work. Then it emits `'exit'` with the exit code, which is `process.exitCode`, or 1 after an uncaught exception, or 13 after a top-level `await` that never settled, and ends with the code an `'exit'` listener left in `process.exitCode`. `process.exit()` emits `'exit'` and ends at once.
- **The standard streams.** `process.stdout` and `process.stderr` are `EventEmitter`s with `write` and `end`, and `fd`. A write takes a string, a string in another encoding or the bytes of a `Buffer` or other view, and calls its callback on the next tick. A write to standard output that fails passes the error, node's `ENOSPC`, to its callback, and the writes that fail before it is reported, `console.log`'s among them, emit one `'error'` event after their callbacks. With nothing listening the program ends with node's report and the `'exit'` event, and, as in node, `console.log` listens with a no-op for the first error only.
- **Warnings.** `process.emitWarning` makes an `Error` whose name is the warning's type and emits it as `'warning'` on the next tick. node's own listener writes it on standard error, `(node:<pid>) [<code>] <type>: <message>`, and a program can take that listener off with `removeAllListeners('warning')`.

`process.argv`, `argv0`, `execPath` and `env` are not here yet, because they need each system's startup code to hand the runtime the arguments and the environment. `stdout` and `stderr` are not `node:stream` streams and have no `isTTY`, because jsn has no `node:stream` or `node:tty` yet, and `stdin`, signals, `kill`, `chdir`, `umask`, `cpuUsage`, `resourceUsage` and the user and group ids are not here either.

## Internal modules

`src/lib/node-modules.zig` marks some modules internal, such as `node:internal/commonjs`, the CommonJS loader, `node:internal/errors`, node's errors with a code for the other built-in modules to throw, `node:internal/primordials`, `node:internal/warnings`, `node:internal/buffer` and `node:internal/buffer-binding`, the parts of `node:buffer`, the parts of `node:util` under `node:internal/util/`, and the modules that define globals. Only source the compiler writes itself, the wrapper around a CommonJS module and the require table of an ES module, can import one, so a program that names `node:internal/commonjs` gets a missing module, as in node. Built-in modules can import them too. The one other is `node:internal/typescript-decorators`, which a TypeScript module with a decorated class imports through the import the TypeScript parser adds, as [typescript-decorators.md](typescript-decorators.md) explains. The TypeScript parser refuses every `node:internal/` specifier that a module's own code names, so the program cannot name it either.

None of these compile or run code from text, so the rule against dynamic compilation in [scope.md](scope.md) holds for the built-in modules as for the rest of jsn.

## node:path

`src/node/path.js` is node's own `lib/path.js` from v26.15.0, kept with its copyright notice, so every function gives node's result, also for empty strings, repeated separators, `..` above the root, drive letters, UNC shares and Windows device names such as `CON`. Node's code calls JavaScript's built-ins through `primordials`, copies of them that a program cannot change, such as `StringPrototypeSlice(path, 0, 2)`. jsn's copy writes those as ordinary method calls, `path.slice(0, 2)`, reads `process.cwd()` and `process.platform` through `import.meta.jsn`, and has its own small versions of node's internal helpers, such as the check that throws `ERR_INVALID_ARG_TYPE`. `path.posix` and `path.win32` are two objects of functions, each with `posix` and `win32` properties pointing at both, and the module's default export and named exports are the one for the platform the program runs on.

- `path.resolve` reads the current directory with `import.meta.jsn.cwd()` when its arguments leave the path relative. On Windows, node reads a drive's own current directory from the hidden `=C:` environment variable for a path such as `C:file`; jsn cannot read the environment yet, so it uses the root of that drive unless the current directory is on it.
- `path.matchesGlob` matches with a small glob matcher of its own, which turns the pattern into a regular expression: `*` and `?` stay within one segment, `**` spans segments, and `[...]` and `{a,b}` work. Node uses a fuller glob library, so rare patterns such as extglobs can differ.

## node:querystring

The native `node:querystring`, in `src/runtime/builtins/node-querystring.zig`, is node's own `lib/querystring.js` and `lib/internal/querystring.js` from v26.15.0 rewritten in Zig. Repeated keys become arrays, `+` reads as a space, the result of `parse` has no prototype, and a malformed escape such as `%zz` is kept as it is. `unescapeBuffer` gives a `Buffer` from `node:buffer`, and when `decodeURIComponent` fails, `unescape` decodes the bytes with that Buffer's `toString()`, as node does.

## node:string_decoder

`node:string_decoder`, in `src/runtime/builtins/node-string-decoder.zig`, follows node's own `lib/string_decoder.js` from v26.15.0. Its `StringDecoder` keeps its state in a 7-byte Buffer, as node's does: up to four bytes of a character that a chunk left unfinished, how many bytes the character still needs, how many it has, and the encoding's number. Node decodes in C++, in `src/string_decoder.cc`; jsn's `decode` and `flush` are that code written in Zig, and make each string with `node:buffer`'s slices.

```mermaid
flowchart LR
    write["decoder.write(chunk)"] --> finish{"bytes missing\nfrom the last chunk?"}
    finish -- yes --> take["take them from the\nstart of the chunk"]
    finish -- no --> tail
    take --> tail["keep back the bytes of a\ncharacter the chunk ends inside"]
    tail --> slice["slice the rest in the\nencoding with node:buffer"]
    slice --> out["the string"]
    endcall["decoder.end()"] --> flush["slice the bytes kept back,\nso an unfinished UTF-8\ncharacter gives U+FFFD"]
```

- **UTF-8** keeps back the bytes of a character the chunk ends inside, and a byte that should continue a character but does not ends it there, giving U+FFFD, as V8's decoder does.
- **UTF-16** keeps back an odd byte, and a high surrogate whose low surrogate is in the next chunk. `end()` drops a single odd byte.
- **base64 and base64url** keep back the bytes after the last whole group of three, so each chunk's string has no padding in the middle.
- **hex, latin1 and ascii** never keep anything back.

`text(buf, offset)`, which node leaves undocumented, forgets an unfinished character and decodes from `offset` with `subarray`, where node calls `buf.slice`, the same view for a Buffer, since a Buffer's own `slice` is deprecated (DEP0158).

## Deprecated modules and functions

jsn leaves out what Node.js deprecates, as [scope.md](scope.md) lists, so `node:punycode` (DEP0040) is not a built-in module, `node:path` has no `_makeLong` (DEP0080), `node:util` has no `isArray`, `_extend`, `toUSVString` or `is...` functions, `util.types` has no `isNativeError`, `node:timers` has no `active`, `enroll`, `unenroll` or `_unrefActive`, calling `Buffer()` or `new Buffer()` (DEP0005) throws a `TypeError` that names `Buffer.alloc`, `Buffer.allocUnsafe` and `Buffer.from`, and a Buffer has no `slice` of its own (DEP0158), so `buf.slice()` is `Uint8Array.prototype.slice`, which copies the bytes where node's gave a view of them; `buf.subarray()` gives the view. A new module leaves out its deprecated functions and options in the same way.

## Adding a module

1. Implement the module in Zig in `src/runtime/builtins/node-modules.zig`, as [Native modules](#native-modules) explains. Embedded JavaScript is banned, so a module is never added as a JavaScript file in `src/node`.
2. Add it to `modules` in `src/lib/node-modules.zig` as a native module, with the names it exports and the modules it depends on, in the order its implementation reads them.
3. Leave out every function, property and option node deprecates, and list each one in [scope.md](scope.md).
4. If it needs something JavaScript cannot do, add a native function to `create_native_object` in `node-native.zig`, with its unit test, and list it in the table above. A function that needs the operating system goes through `platform.zig`, as [executables.md](executables.md) explains.
5. Add examples in `examples/node/<name>/` with a smoke test script, as [examples/node/README.md](../examples/node/README.md) explains, and list the module in the table at the top of this doc and in [scope.md](scope.md).

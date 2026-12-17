# Built-in Node.js modules

jsn gives some of node's built-in modules, such as `node:path`, to a program that imports them. Every module is a native module, implemented in Zig in the runtime, as [Native modules](#native-modules) explains: embedded JavaScript is banned, so no module carries JavaScript source. The executable holds only the built-in modules the program imports, as machine code, and no source text. This doc explains how a specifier reaches one of these modules and what a person adding a module must know.

| Module | Source | What it gives |
| --- | --- | --- |
| `node:assert` | native | The `assert` function and every method, `AssertionError`, the `Assert` class and `strict`. |
| `node:assert/strict` | native | The `strict` function as its default export, with the same methods and classes as named exports. |
| `node:buffer` | native | `Buffer`, with every encoding node has, its read and write methods for numbers, `isUtf8`, `isAscii`, `isLatin1`, `atob`, `btoa`, `constants`, `kMaxLength`, `kStringMaxLength` and `INSPECT_MAX_BYTES`. `transcode` is undefined, as in a node built without ICU, and `Blob`, `File` and `resolveObjectURL` are not here yet. |
| `node:events` | native | `EventEmitter`, `once`, `on`, `getEventListeners`, `listenerCount`, `getMaxListeners`, `setMaxListeners`, `addAbortListener`, `errorMonitor`, `captureRejectionSymbol` and the rest of node's `events`, but `EventEmitterAsyncResource`, which needs `node:async_hooks`. |
| `node:module` | native | `createRequire`, `isBuiltin`, `builtinModules` and `Module`, from the CommonJS loader, as [module-formats.md](module-formats.md) explains. |
| `node:path` | native | Every function of node's `path`, for POSIX and Windows paths, with `path.posix` and `path.win32`. |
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
    builtin --> native["native-module.zig<br/>builds the lowered module"]
    file --> disk["the file opener<br>reads the disk"]
    native --> pipeline["linker and backend"]
    disk --> pipeline
```

- **The table.** `src/lib/node-modules.zig` lists every built-in module by name, such as `path` or `path/posix`, with its native description: the names it exports and the modules it depends on. The implementations are in the runtime library, so a program needs no files beside it.
- **Resolving.** `__compile_resolve_specifier` in `compiler.zig` resolves every specifier of every `import`, `export ... from` and `import()` with a string literal. A specifier that names a built-in module, as `node:<name>` or as the bare `<name>` as node allows, resolves to the module path `node:<name>`, whatever module imports it. So every import of `node:path` or `path` in a program is the same module, loaded once. A specifier with the `node:` scheme and a name jsn has no module for resolves as a file path and fails as a missing file, as does a bare name jsn has no module for.
- **Files named like a module.** A file path that resolves to something starting with `node:`, such as `./node:path`, keeps its leading `./`, so a file is never read as a built-in module.
- **Opening.** A built-in module has no file to open: the load worker builds its lowered module from its description, as the next section explains. `open_module` in `compiler.zig` gives `FileNotFound` for a `node:` path and calls the file opener for any other path.
- **Imports between built-in modules.** A native module names its dependencies by their `node:` specifiers in the table, such as `node:path/posix` depending on `node:path`.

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

[builtin-internals.md](builtin-internals.md#how-a-built-in-function-works) explains how a built-in function is defined in Zig, installed and called. Every built-in module is native: `node:assert`, `node:assert/strict`, `node:buffer`, `node:events`, `node:module`, `node:path`, `node:path/posix`, `node:path/win32`, `node:process`, `node:querystring`, `node:string_decoder`, `node:timers`, `node:timers/promises`, `node:util`, `node:util/types`, every `node:internal/globals/` module, and the internal modules `node:internal/buffer`, `node:internal/buffer-binding`, `node:internal/commonjs`, `node:internal/errors`, `node:internal/mime`, `node:internal/primordials`, `node:internal/typescript-decorators`, `node:internal/warnings`, `node:internal/assert/myers_diff`, `node:internal/util/colors`, `node:internal/util/comparisons`, `node:internal/util/debounce`, `node:internal/util/diff`, `node:internal/util/throttle`, `node:internal/util/types` and the `node:internal/util/parse_args/` modules. No embedded JavaScript remains: the count is zero, and the table has no source to embed. Some modules assemble their exports from another module or the global object; the others are implemented in Zig in their own files under `src/runtime/builtins/`, as [builtin-internals.md](builtin-internals.md#how-a-built-in-function-works) explains. A module whose implementation is node's own JavaScript is rewritten in Zig against the runtime's object and function helpers, with its examples and compatibility checks unchanged, so a replacement that changes behaviour fails the same tests the JavaScript module passed.

## Errors with a code

Node throws errors with a `code`, such as `ERR_INVALID_ARG_TYPE`, whose messages programs read and compare. `node:internal/errors`, native in `src/runtime/builtins/node-errors.zig`, gives the built-in modules node's classes for them and node's validators, such as `validateNumber`, which throw them. Each class makes an error of node's base class, such as `TypeError`, with `code` as its one own enumerable property and a `toString` that gives `TypeError [ERR_INVALID_ARG_TYPE]: ...`, as node's do. The messages are node's, word for word: `describeReceived` describes a value as node does, such as `type number (1)` or `an instance of Object`, and a large number it received gets a `_` between each group of three digits.

```mermaid
flowchart LR
    call[/"emitter.on('x', 1)"/] --> validate["validateFunction<br>in node:internal/errors"]
    validate --> error["new ERR_INVALID_ARG_TYPE<br>('listener', 'Function', 1)"]
    error --> message["The &quot;listener&quot; argument must be<br>of type function. Received type number (1)"]
```

## node:assert

`node:assert` and `node:assert/strict`, in `src/runtime/builtins/node-assert.zig`, follow node's `lib/assert.js` and `lib/internal/assert/assertion_error.js` from v26.15.0. The module's dependencies are `node:internal/errors` for the coded errors and validators, `node:internal/assert/myers_diff` for the diff in a generated message, and `node:internal/util/comparisons` for deep equality. `node:assert/strict` depends on `node:assert` and gives its `strict` function as the default export.

- **The `assert` function** is node's alias of `assert.ok`, with every method as an enumerable property in node's order: `ok`, `fail`, `equal`, `notEqual`, `deepEqual`, `notDeepEqual`, `deepStrictEqual`, `notDeepStrictEqual`, `strictEqual`, `notStrictEqual`, `partialDeepStrictEqual`, `match`, `doesNotMatch`, `throws`, `rejects`, `doesNotThrow`, `doesNotReject` and `ifError`, then `strict` and `Assert`, with `AssertionError` first. Each method is also a named export. A message argument follows node: an `Error` is thrown as it is, a string is the message, a function is called with the actual and expected values and its string result is the message, and anything else is refused with `ERR_INVALID_ARG_TYPE`, read only when the check fails.
- **`strict`** is a second function whose `equal`, `notEqual`, `deepEqual` and `notDeepEqual` are the strict methods, as node's are, with `Assert` before its `strict` property, which is itself. `assert.strict` is this function, and `node:assert/strict` gives it as the default export with the same methods and classes as named exports.
- **`Assert`** makes an assertion instance with its own configuration: `diff` (`simple` or `full`, checked with `ERR_INVALID_ARG_VALUE`), `strict` (true unless it is `false`) and `skipPrototype`. The instance holds `AssertionError` and, in strict mode, the strict aliases `equal`, `deepEqual`, `notEqual` and `notDeepEqual` as its own properties; the other methods come from `Assert.prototype`, which holds the same function objects as `assert`. The configuration is kept in a `WeakMap` keyed by the instance, where JavaScript code cannot reach it, so a destructured method runs with node's defaults, as node's does. The `throws`, `doesNotThrow`, `rejects` and `doesNotReject` methods are the same functions on every instance, so the configuration does not reach them, as in node. `Assert` without `new` throws `ERR_CONSTRUCT_CALL_REQUIRED`.
- **`throws` and `rejects`** take a constructor the thrown value must be an instance of, a `RegExp` its text must match, a validation function that must give `true`, or an object whose properties it must match, a `RegExp` value by matching and anything else by strict deep equality, with `name` and `message` read too when the object is an `Error`. A mismatch over an object throws the deep-equality `AssertionError` over the `Comparison` objects node builds, with the operator, actual and expected values set back to the method's. A string second argument is the message, and one identical to what was thrown is refused with `ERR_AMBIGUOUS_ARGUMENT`. `doesNotThrow` and `doesNotReject` take a constructor or a `RegExp` only, read only when a value is thrown, and a throw that does not match is thrown on as it is. `rejects` and `doesNotReject` are async functions: every failure, an invalid argument among them, is a rejection of the promise they give.
- **`AssertionError`** is a subclass of `Error` whose `code` is `ERR_ASSERTION`. Its options carry the `actual` and `expected` values, the `operator` that compared them, a `message` of the caller's own, the `diff` form (`simple` unless the options name another) and `stackStartFn`, the function the stack starts below, which it hands to `Error.captureStackTrace`. With no message, or a `null` one, it generates the message from the values and the operator, as node does: a diff of the two values, made with `node:internal/assert/myers_diff` in the form the `diff` option names, for the strict operators, the two values for `deepEqual` and `notDeepEqual`, and `<actual> <operator> <expected>` for every other operator. `generatedMessage` is true when the message given is falsy, also when a falsy message such as `0` or `""` is kept as it is. A `Symbol` message becomes its text. Its `toString` gives `AssertionError [ERR_ASSERTION]: <message>`.
- **`fail(message)`** throws an `AssertionError` with the operator `fail` and no actual or expected value: `Failed` with no message, the message as it is otherwise, and an `Error` given as the message thrown as it is. Arguments after the message are ignored, as node ignores them, so the older `fail(actual, expected, message, operator)` form reads its first argument as the message.

The values in a generated message are written with the runtime's `inspect`, at every depth and without a custom inspect method. jsn's `inspect` reads only its `depth` and `customInspect` options so far, so an object in a diff is written in jsn's compact form and in key order, where node writes it over several lines with its keys sorted. The header, the `+ actual - expected` line and the diff itself are node's.

One message differs. When `assert.ok` fails with no message of the caller's, node quotes the caller's own expression from the source file, as in `assert.ok(1 === 2)`. jsn keeps no source positions in a compiled program, so the message names the call as `assert.ok(value)` instead. The first line, the operator and the values are node's.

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

`node:buffer`, in `src/runtime/builtins/node-buffer-module.zig` with `node:internal/buffer` in `node-internal-buffer.zig`, is node's own `lib/buffer.js` and `lib/internal/buffer.js` from v26.15.0 rewritten in Zig, so a Buffer behaves as node's does, its errors included. A Buffer is a `FastBuffer`, node's subclass of `Uint8Array`, and the `Buffer` global, which the native `node:internal/globals/buffer` defines, is the module's `Buffer`. What node's code reads from its C++ binding, `internalBinding('buffer')`, comes from `node:internal/buffer-binding`, in `src/runtime/builtins/node-buffer-binding.zig`, built on the natives in `node-buffer.zig`.

```mermaid
flowchart LR
    program["Program: Buffer.from(text, 'base64')"] --> buffer["node:buffer<br/>node-buffer-module.zig"]
    buffer --> internal["node:internal/buffer<br/>FastBuffer, number reads and writes"]
    buffer --> binding["node:internal/buffer-binding"]
    internal --> binding
    binding --> natives["the natives in<br/>src/runtime/builtins/node-buffer.zig"]
    binding --> typed["Uint8Array methods<br/>copy, fill, swap"]
```

- **Strings and bytes.** The natives in `src/runtime/builtins/node-buffer.zig` turn bytes into a string and a string into bytes in node's encodings, `utf8`, `utf16le`, `latin1`, `ascii`, `base64`, `base64url` and `hex`, as node's C++ does: a byte that starts no valid UTF-8 sequence becomes U+FFFD by the WHATWG rules V8 follows, a lone surrogate is written as U+FFFD, a write leaves out a character that does not fit whole, base64 reads either alphabet, skips other characters and stops at `=`, and hex stops at the first pair that is not two digits.
- **Comparing and searching.** `Buffer.compare`, `buf.compare`, `buf.equals`, `indexOf`, `lastIndexOf` and `includes` call the natives `bufferCompare`, `bufferIndexOf` and `bufferIndexOfByte`, which follow node's rules for negative and too large offsets. A search for a string first writes it into bytes in the search's encoding.
- **Copying, filling and swapping.** `copy`, `fill` with a string or bytes, and `swap16`, `swap32` and `swap64` use `Uint8Array`'s `set`, `copyWithin` and `fill` in `node:internal/buffer-binding`, where node uses C++.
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

`node:path`, in `src/runtime/builtins/node-path.zig`, is node's own `lib/path.js` from v26.15.0 rewritten in Zig, so every function gives node's result, also for empty strings, repeated separators, `..` above the root, drive letters, UNC shares and Windows device names such as `CON`. It works on UTF-16 code units, reads the current directory and the platform from the runtime's platform layer, and throws node's `ERR_INVALID_ARG_TYPE` errors with node's messages. `path.posix` and `path.win32` are two objects of functions, each with `posix` and `win32` properties pointing at both, and the module's default export and named exports are the one for the platform the program runs on.

- `path.resolve` reads the current directory from the platform layer when its arguments leave the path relative. On Windows, node reads a drive's own current directory from the hidden `=C:` environment variable for a path such as `C:file`; jsn cannot read the environment yet, so it uses the root of that drive unless the current directory is on it.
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
4. If it needs something only the runtime can do, call the runtime's own functions directly from its implementation. A function that needs the operating system goes through `platform.zig`, as [executables.md](executables.md) explains.
5. Add examples in `examples/node/<name>/` with a smoke test script, as [examples/node/README.md](../examples/node/README.md) explains, and list the module in the table at the top of this doc and in [scope.md](scope.md).

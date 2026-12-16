# Scope of jsn

This doc says what jsn sets out to do and what it leaves out on purpose. A ✅ marks a feature that is complete: its examples in `examples/` behave exactly like node v26 in the smoke tests, on every platform in the [README](../README.md#platforms). Every feature in scope is complete.

## In scope

### The compiler

- ✅ Compiling a program of ES modules to one native executable, ahead of time, with no interpreter or bytecode in the executable.
- ✅ Executables for Linux and macOS on x86_64 and aarch64, and for Windows on x86_64.
- ✅ The full grammar of ECMAScript 2025 for modules, with the early errors, reported as `<file>:<line>:<column>: <message>` on the line node reports. `jsn --parse` prints the same tree as acorn.
- ✅ Streaming source files of any size, and compiling modules in parallel.

### The language

- ✅ Variables, block scope, the temporal dead zone, closures and `this` binding.
- ✅ Functions, arrow functions, default and rest parameters, the `arguments` object and `new.target`.
- ✅ Classes: fields, private names, static blocks, accessors, `super` and derived classes.
- ✅ Destructuring, spread, optional chaining, nullish coalescing, template literals and tagged templates.
- ✅ Every operator, with the conversions, equality and `typeof` of the spec, and BigInt.
- ✅ Control flow: loops, labels, `switch`, `try`/`catch`/`finally` and exceptions.
- ✅ Iterators, generators and the iteration protocols.
- ✅ Symbols, prototypes and property descriptors.
- ✅ A stack overflow throws a catchable `RangeError` instead of crashing.

### Async code

- ✅ Promises, their combinators, subclasses and job ordering.
- ✅ Async functions, async generators, `for await` and async-from-sync iteration, including closing the sync iterator when a value it yields is a rejected promise.
- ✅ Top-level `await`, with exit code 13 and node's warning when it never settles.
- ✅ Unhandled rejections and uncaught errors end the program with node's exit code.

### Modules

- ✅ Every form of `import` and `export`, live bindings and namespaces.
- ✅ Module cycles and evaluation order, `import.meta` and JSON modules.
- ✅ Dynamic `import()` of modules the compiler can see, and its rejections for a specifier that cannot be resolved.
- ✅ CommonJS modules, `require`, `module.exports` and `createRequire`, mixed freely with ES modules and JSON, in `.js`, `.mjs`, `.cjs` and `.json` files, with a `package.json`'s `"type"`, packages in `node_modules` with `"exports"` and `"imports"`, and the format of a `.js` file detected from its syntax, all decided at compile time, as [module-formats.md](module-formats.md) explains.

### Built-ins of ECMAScript 2025

- ✅ `Object`, `Function`, `Array`, `String`, `Number`, `Boolean`, `Symbol`, `BigInt` and `Math`.
- ✅ The `Error` types, with `Error.isError` and `SuppressedError`.
- ✅ `JSON`, with `JSON.rawJSON` and `JSON.isRawJSON`.
- ✅ `Date`, with the local time zone.
- ✅ `RegExp`, on jsn's own engine, with every flag, `v` included, the `Symbol.match`, `search`, `matchAll`, `replace` and `split` methods, and V8's legacy static accessors such as `RegExp.lastMatch`.
- ✅ `Symbol.dispose` and `Symbol.asyncDispose`, `DisposableStack`, `AsyncDisposableStack`, `Iterator.prototype[Symbol.dispose]` and `AsyncIterator.prototype[Symbol.asyncDispose]`.
- ✅ `Map`, `Set`, `WeakMap`, `WeakSet`, `WeakRef` and `FinalizationRegistry`.
- ✅ `Proxy` and `Reflect`.
- ✅ `Iterator` and the iterator helpers.
- ✅ `ArrayBuffer`, `SharedArrayBuffer`, `DataView` and the typed arrays, with resizable and growable buffers and `slice` through the species constructor.
- ✅ `Atomics`, except `Atomics.waitAsync` waking in node's order (see below).

### Node globals

- ✅ `console` with `console.log` and its relatives, formatted as node's `util.inspect` formats them, and node's behaviour when a write to standard output fails.
- ✅ `setTimeout`, `setInterval`, `setImmediate` and their `clear` functions, on an event loop with node's order.
- ✅ `global`, `EventTarget`, `Event`, `CustomEvent`, `AbortController`, `AbortSignal` and `DOMException`, as [node-modules.md](node-modules.md#globals-written-in-javascript) explains.
- ✅ `TextEncoder` and `TextDecoder`, for UTF-8, UTF-16LE and windows-1252, which node also names latin1 and ascii. `TextDecoder` throws `ERR_ENCODING_NOT_SUPPORTED` for the other encodings node's full ICU reads, such as Shift_JIS.
- ✅ `atob`, `btoa` and `structuredClone`. `structuredClone` copies what V8 copies, but it cannot tell a `Proxy` from its target, and it can transfer only ArrayBuffers.

### Node modules

[node-modules.md](node-modules.md) explains how jsn builds these into a program that imports them, as `node:<name>` or by the bare name.

- ✅ `node:events`, with `EventEmitter` and its helpers, which also take an `EventTarget`, but `EventEmitterAsyncResource`, which waits for `node:async_hooks`, and the `MaxListenersExceededWarning`, which waits for `process.emitWarning`.
- ✅ `node:module`, with `createRequire`, `isBuiltin`, `builtinModules` and `Module`.
- ✅ `node:path`, with `node:path/posix` and `node:path/win32`.
- ✅ `node:querystring`, whose `unescapeBuffer` gives a `Uint8Array` until jsn has `Buffer`.
- ✅ `node:timers` and `node:timers/promises`.
- ✅ `node:util` and `node:util/types`, but these parts:
  - `util.inspect` uses its `depth` option, and calls `util.inspect.custom`, only for the value it is given. Its other options, such as `showHidden`, `colors`, `compact`, `breakLength` and `sorted`, are read and checked but do not change the text. A `util.inspect.custom` method of a nested value, or of a value given to `console.log`, is not called yet. `%o` in `util.format` shows what `%O` does, without node's hidden properties such as `[length]`.
  - `util.styleText` gives the text without colours when it writes to a stream, because jsn's standard streams are never a colour terminal, and `util.inspect.colors` is there but never used.
  - `util.debuglog` never writes, because jsn cannot read the `NODE_DEBUG` environment variable yet.
  - `util.callbackify` calls the callback in a microtask, where node calls it in `process.nextTick`, which jsn does not have yet.
  - `util.parseArgs` with no `args` parses no arguments, because jsn has no `process.argv` yet.
  - `getSystemErrorName`, `getSystemErrorMap`, `getSystemErrorMessage`, `getCallSites`, `parseEnv`, `convertProcessSignalToExitCode`, `setTraceSigInt`, `_errnoException` and `_exceptionWithHostPort` are not there, because they need `process` or the system's error names.

## Left out because Node.js deprecates them

jsn leaves out every Node.js API and behaviour that Node.js v26 deprecates, as [CLAUDE.md](../CLAUDE.md) says. The source is [Node.js's list of deprecations](https://nodejs.org/docs/latest-v26.x/api/deprecations.html), with the stability 0 marks in node's API documentation. The [Node.js compatibility check](../scripts/check-compat-node.md) leaves them out too. These are left out of what jsn gives so far:

| Left out | Node.js deprecation | What jsn does instead |
| --- | --- | --- |
| `node:punycode` | DEP0040 | No module. A program that imports it does not compile, `require("node:punycode")` throws `ERR_UNKNOWN_BUILTIN_MODULE`, and `require("punycode")` throws `MODULE_NOT_FOUND`. `url.domainToASCII` and `url.domainToUnicode` are node's replacements, when jsn has `node:url`. |
| `path._makeLong()` | DEP0080 | Not there. `path.toNamespacedPath()` does the same. |
| `require.extensions` and `Module._extensions` | DEP0039 | Not there. jsn compiles every module ahead of time, so there is no loader to extend either. |
| `module.parent` | DEP0144 | Not there. `require.main` and `module.children` are. |
| `this` at the top level of a CommonJS module bound to `module.exports` | DEP0092 | `this` is `undefined`, as in an ES module. Use `exports` or `module.exports`. |
| A package whose `"main"` names no file falling back to its `index.js` | DEP0128 | The package is not found: an `import` of it does not compile, and `require` of it throws `MODULE_NOT_FOUND`. |
| `util.isArray()`, `util.isBoolean()`, `util.isBuffer()`, `util.isDate()`, `util.isError()`, `util.isFunction()`, `util.isNull()`, `util.isNullOrUndefined()`, `util.isNumber()`, `util.isObject()`, `util.isPrimitive()`, `util.isRegExp()`, `util.isString()`, `util.isSymbol()` and `util.isUndefined()` | DEP0044 to DEP0058 | Not there. `Array.isArray`, `typeof`, `instanceof` and `util.types` do the same. |
| `util._extend()` | DEP0060 | Not there. `Object.assign()` does the same. |
| `util.toUSVString()` | DEP0175 | Not there. `String.prototype.toWellFormed()` does the same. |
| `util.types.isNativeError()` | DEP0197 | Not there. `Error.isError()` does the same. |
| Calling `util.promisify` on a function that returns a promise | DEP0174 | It still works, and warns as node does. |
| `timers.active()`, `timers.enroll()`, `timers.unenroll()` and `timers._unrefActive()` | DEP0126, DEP0095, DEP0096, DEP0127 | Not there. `setTimeout`, `clearTimeout` and a timer's `refresh()` and `unref()` do the same. |
| `constants`, `domain`, `sys`, `_tls_common`, `_tls_wrap` and the `_http_*` modules | DEP0008, DEP0032, DEP0025, DEP0192, DEP0199 | Not in `builtinModules`, and `isBuiltin` gives `false`. jsn does not give the modules either. |

## Skipped on purpose

| Feature | Why it is skipped |
| --- | --- |
| `eval` | jsn compiles ahead of time, so there is no compiler at run time to run source text. A direct `eval(...)` is a compile-time error, and the global `eval` throws an `EvalError`. |
| The `Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors | They compile source text at run time, as `eval` does. They throw an `EvalError`. `eval` and these constructors are banned, so the [ESM compatibility check](../scripts/check-compat-esm.md) leaves out the tests that run source text with them. |
| The rest of the Node.js standard library | Not done yet. jsn gives the ECMAScript built-ins above, the Node globals that programs use most and the Node modules listed above. There is no `process`, `Buffer` or Node module such as `fs` yet. |
| `require` of a file the compiler cannot see | jsn compiles every module ahead of time, so `require` with a specifier computed at run time finds only a module the program also names with a literal, and never reads a file from disk, as [module-formats.md](module-formats.md) explains. |
| Locale data for languages other than English | It would put large data in every executable. `Intl` and the `toLocaleString` family give node's English (`en-US`) output for every locale, as [intl.md](intl.md) explains. `Intl.Locale`, which only describes tags, knows every locale. |
| `Function.prototype.toString` giving a function's source text | It would put the text of every function into the executable. It gives a placeholder such as `function name() { [native code] }`. |
| `Atomics.waitAsync` settling in node's order | Node settles a waiter in a task that runs after the due timers, so its promise settles later than jsn's, which settles in a microtask. |
| `import()` with import attributes | jsn reads `with { type: "json" }` only in static imports. `import()` ignores its second argument. |
| `import()` of a module that fails to link | jsn links every module when it compiles, so such a program does not compile, where node rejects the `import()` at run time. |
| The depth at which deep recursion overflows | jsn throws the same `RangeError` as node, but its frames are a different size, so it throws after a different number of calls. |
| Node's report of an uncaught error or a crash | It holds the absolute file path, source lines and node's version, so the smoke tests leave it out of the comparison. The exit code is still compared. |
| Windows on aarch64 | Not a target yet. |
| aarch64 executables over 128 MiB | A call on aarch64 reaches 128 MiB at most, and jsn adds no jump islands to go further, so a program whose code passes 128 MiB, about 650,000 calls between modules, fails to compile there with an error. |

The examples of the skipped features that node can run are in `examples/skipped/`, so they are ready when one of them is taken up. No smoke test checks them.

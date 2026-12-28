# Scope of jsn

This doc says what jsn sets out to do and what it leaves out on purpose. A ✅ marks a feature that is complete: its examples in `examples/` behave exactly like node v26 in the smoke tests, on every platform in the [README](../README.md#platforms). What is in scope and not done yet is [Bun's standard library](#buns-standard-library), a goal set on 27 December 2026, and the parts of Node.js under [Pending](#pending).

## In scope

### The compiler

- ✅ Compiling a program of ES modules to one native executable, ahead of time, with no interpreter or bytecode in the executable.
- ✅ Executables for Linux and macOS on x86_64 and aarch64, and for Windows on x86_64.
- ✅ The full grammar of ECMAScript 2025 for modules, with the early errors, on the line node reports. `jsn --parse` prints the same tree as acorn.
- ✅ Streaming source files of any size, and compiling modules in parallel.

### The commands

- [`jsn run`](run.md): running a program directly, started as fast as Node.js and Bun start it, with live reload, and running the scripts of `package.json`, across the packages of a workspace with `--filter`.
- [`jsn install`, `jsn add` and the rest](package-manager.md): the package manager and workspaces, as Bun has them.
- [`jsn test`](test-runner.md): the test runner, for tests written for Jest, Vitest, Mocha, Bun and `node:test`, with test files run in parallel and mocking of modules.
- [`jsn fmt`](formatter.md): the code formatter, with Prettier's output.
- [Errors](errors.md) that show the code and suggest a fix, with a call stack for errors at run time.
- [No configuration](configuration.md) needed by any command.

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

### TypeScript

- ✅ TypeScript files, `.ts`, `.mts`, `.cts` and `.tsx`, compiled directly: jsn erases the types without checking them and compiles what emits code, such as enums, namespaces, parameter properties, decorators and JSX, as [language.md](language.md#the-typescript-grammar), [typescript-decorators.md](typescript-decorators.md) and [typescript-jsx.md](typescript-jsx.md) explain.

### Async code

- ✅ Promises, their combinators, subclasses and job ordering.
- ✅ Async functions, async generators, `for await` and async-from-sync iteration, including closing the sync iterator when a value it yields is a rejected promise.
- ✅ Top-level `await`, with exit code 13 and node's warning when it never settles.
- ✅ Unhandled rejections and uncaught errors end the program with node's exit code.

### Modules

- ✅ Every form of `import` and `export`, live bindings and namespaces.
- ✅ Module cycles and evaluation order, `import.meta` and JSON modules.
- ✅ Dynamic `import()` of modules the compiler can see, and its rejections for a specifier that cannot be resolved and for a module that fails to load or to link, as [front-end.md](front-end.md#modules-that-cannot-run) explains.
- ✅ Source phase imports, `import source name from "m"` and `import.source("m")`, which node v26 refuses for a JavaScript module with `ERR_SOURCE_PHASE_NOT_DEFINED`, as jsn does.
- ✅ CommonJS modules, `require`, `module.exports` and `createRequire`, mixed freely with ES modules and JSON, in `.js`, `.mjs`, `.cjs` and `.json` files, with a `package.json`'s `"type"`, packages in `node_modules` with `"exports"` and `"imports"`, and the format of a `.js` file detected from its syntax, all decided at compile time, as [module-formats.md](module-formats.md) explains.

- Imports of YAML, TOML, CSV, TSV, XML, JSON5, JSON with comments and text files as values, as [data-imports.md](data-imports.md) explains.

### Threads

- [`jsn:threads`](threads.md): threads with their own memory, channels between them and a `Mutex` for a shared value.

### Built-ins of ECMAScript 2025

- ✅ `Object`, `Function`, `Array`, `String`, `Number`, `Boolean`, `Symbol`, `BigInt` and `Math`.
- ✅ The `Error` types, with `Error.isError` and `SuppressedError`.
- ✅ `JSON`, with `JSON.rawJSON` and `JSON.isRawJSON`.
- ✅ `Date`, with the local time zone, but on Linux, where a program always runs in UTC, as [executables.md](executables.md) explains.
- ✅ `RegExp`, on jsn's own engine, with every flag, `v` included, the `Symbol.match`, `search`, `matchAll`, `replace` and `split` methods, and V8's legacy static accessors such as `RegExp.lastMatch`.
- ✅ `Symbol.dispose` and `Symbol.asyncDispose`, `DisposableStack`, `AsyncDisposableStack`, `Iterator.prototype[Symbol.dispose]` and `AsyncIterator.prototype[Symbol.asyncDispose]`.
- ✅ `Map`, `Set`, `WeakMap`, `WeakSet`, `WeakRef` and `FinalizationRegistry`.
- ✅ `Proxy` and `Reflect`.
- ✅ `Iterator` and the iterator helpers.
- ✅ `ArrayBuffer`, `SharedArrayBuffer`, `DataView` and the typed arrays, with resizable and growable buffers and `slice` through the species constructor.
- ✅ `Atomics`, except `Atomics.waitAsync` waking in node's order (see below).

### Dates and internationalization

- ✅ `Temporal`, as node v26 gives it, as [temporal.md](temporal.md) explains.
- ✅ `Intl`, with every service and with locale data for English, as [intl.md](intl.md) explains.

### Node globals

- ✅ `console` with every method, formatted as node's `util.inspect` formats them, and node's behaviour when a write to standard output fails, as [node-modules.md](node-modules.md#nodeconsole) explains. `console.trace` writes no call stack, and `colorMode: true` on a `Console` instance gives text without colours.
- ✅ `setTimeout`, `setInterval`, `setImmediate` and their `clear` functions, on an event loop with node's order.
- ✅ `global`, `EventTarget`, `Event`, `CustomEvent`, `ErrorEvent`, `MessageEvent`, `CloseEvent`, `AbortController`, `AbortSignal`, `DOMException` and `QuotaExceededError`, as [node-modules.md](node-modules.md#globals) explains. `MessageEvent` has no legacy `initMessageEvent`.
- ✅ `MessageChannel`, `MessagePort` and `BroadcastChannel` within one thread, as [node-modules.md](node-modules.md#globals) explains. A `MessagePort` cannot be transferred, so a channel cannot join two workers; `parentPort` and `worker.postMessage` carry messages between them.
- ✅ `fetch`, `Headers`, `Request`, `Response`, `FormData` and `WebSocket`, node's own from undici, over `http:` and `ws:`, as [fetch.md](fetch.md) explains. `https:` and `wss:` wait on [TLS](#pending).
- ✅ `navigator` and `Navigator`, as [node-modules.md](node-modules.md#globals) explains.
- ✅ `Storage` and `sessionStorage`, kept in memory, as [node-modules.md](node-modules.md#globals) explains. `localStorage` is undefined, as node gives it without `--localstorage-file`.
- ✅ `performance`, `Performance`, `PerformanceEntry`, `PerformanceMark`, `PerformanceMeasure`, `PerformanceObserver` and `PerformanceObserverEntryList`, also exported by `node:perf_hooks`: `now`, `timeOrigin`, `mark`, `measure`, the entry lists, `clearMarks`, `clearMeasures` and `clearResourceTimings`, `nodeTiming`, `eventLoopUtilization`, `toJSON`, observers, buffered or not, `timerify`, resource timing, `monitorEventLoopDelay` and the histograms, as [perf-hooks.md](perf-hooks.md) explains.
- ✅ `TextEncoder` and `TextDecoder`, for UTF-8, UTF-16LE, UTF-16BE, the 27 legacy single-byte encodings of the Encoding Standard, such as windows-1252, which node also names latin1 and ascii, koi8-r and iso-8859-2, and x-user-defined, as [encoding.md](encoding.md) explains. `TextDecoder` throws `ERR_ENCODING_NOT_SUPPORTED` for the encodings node reads through its full ICU data, which jsn does not hold: gb18030, gbk, big5, euc-jp, iso-2022-jp, shift_jis and euc-kr.
- ✅ `Buffer`, the `Buffer` of `node:buffer`.
- ✅ `process`, with `argv`, `argv0`, `execPath`, `env`, `stdin`, signals, `kill`, `chdir`, `umask`, `cpuUsage`, `resourceUsage` and the user and group ids, but the standard streams are not `node:stream` streams, a flowing `stdin` blocks waiting for input, removing the last signal listener does not restore the system's default action, and `config`, `report` and `allowedNodeEnvironmentFlags` give less than node's, as [node-modules.md](node-modules.md#the-process-global) explains. `argv` holds the executable's path and then the program's arguments, with no script file between them, so the first argument is `argv[1]`.
- ✅ `URL`, `URLSearchParams` and `URLPattern`, with `URL.parse`, `URL.canParse`, `URL.createObjectURL` and `URL.revokeObjectURL`, as [url.md](url.md) explains. `createObjectURL` registers a `Blob`, and `buffer.resolveObjectURL` reads it back.
- ✅ The Web Streams API: `ReadableStream`, `WritableStream` and `TransformStream`, their readers, writers and controllers, byte streams with BYOB readers, the queuing strategies, `TextEncoderStream` and `TextDecoderStream`, and `Blob` and `File`, as [streams.md](streams.md) explains. `CompressionStream` and `DecompressionStream` are included, as [zlib.md](zlib.md) explains.
- ✅ `crypto`, `Crypto`, `SubtleCrypto` and `CryptoKey`: the Web Crypto API with digest, HMAC sign and verify, AES encrypt and decrypt, key generation, import and export, derivation and wrapping for secret keys, as [crypto.md](crypto.md) explains. Asymmetric key operations are [pending](#pending).
- ✅ `atob`, `btoa` and `structuredClone`. `structuredClone` copies what V8 copies, but it cannot tell a `Proxy` from its target, and it can transfer only ArrayBuffers.

### Node modules

[node-modules.md](node-modules.md) explains how jsn builds these into a program that imports them, as `node:<name>` or by the bare name.

- ✅ `node:assert` and `node:assert/strict`, with every method, `AssertionError` and the `Assert` class. One message differs: `assert.ok` with no message of the caller's names the call as `assert.ok(value)`, where node quotes the caller's expression from the source file, which jsn does not keep.
- ✅ `node:crypto`, with random values, hashes, HMACs, key derivation, AES and ChaCha20-Poly1305 ciphers, secret keys and `constants`, as [crypto.md](crypto.md) explains. Diffie-Hellman and ECDH work, the other asymmetric operations are [pending](#pending), and the deprecated `fips`, `prng`, `pseudoRandomBytes` and `rng` are left out (DEP0093, DEP0115, DEP0116).
- ✅ `node:console`, with the `Console` class and the inspector methods, as [node-modules.md](node-modules.md#nodeconsole) explains.
- ✅ `node:buffer`, node's own code, but these parts:
  - `transcode` converts between ASCII, Latin-1, UTF-8 and UTF-16LE as node's ICU build does, with `?` for a character the target cannot hold. `Blob`, `File` and `resolveObjectURL` are there, the same classes as the globals.
  - `kMaxLength` and `constants.MAX_LENGTH` are 4294967296, the largest `ArrayBuffer` jsn makes, where node's are 2⁵³ - 1, so `Buffer.alloc` names that limit in its errors.
  - `Buffer.allocUnsafe` gives zeros, because jsn always clears new memory.
- ✅ `node:fs` and `node:fs/promises`, with the synchronous, callback and promise operations, `Stats`, `Dirent`, `Dir`, the file streams, `Utf8Stream`, `FileHandle`, `constants`, `glob` and watching by polling, as [file-system.md](file-system.md) explains. `fs.exists` is left out, as node deprecates it (DEP0013).
- ✅ `node:async_hooks`, with `AsyncLocalStorage`, `AsyncResource`, `createHook`, `executionAsyncId`, `triggerAsyncId`, `executionAsyncResource` and `asyncWrapProviders`, as [async-hooks.md](async-hooks.md) explains. A hook callback that throws is dropped where node ends the program, and resources other modules make do not get hook notifications yet.
- ✅ `node:diagnostics_channel`, with `channel`, `subscribe`, `unsubscribe`, `hasSubscribers`, `tracingChannel`, `boundedChannel` and their classes, as [diagnostics-channel.md](diagnostics-channel.md) explains.
- ✅ `node:events`, with `EventEmitter`, `EventEmitterAsyncResource` and its helpers, which also take an `EventTarget`, and its `MaxListenersExceededWarning`.
- ✅ `node:module`, with `createRequire`, `isBuiltin`, `builtinModules`, `Module` and `findPackageJSON`, which finds the package.json that governs a specifier as node does, without node's "Did you mean to import" hint and without resolving a package's `"exports"` for an empty specifier, as [node-modules.md](node-modules.md) explains.
- ✅ `node:net`, with `Server`, `Socket`, `createServer`, `connect`, the `isIP` family, `BlockList`, `SocketAddress`, `BoundSocket` and the `autoSelectFamily` defaults, over TCP and unix sockets, as [networking.md](networking.md) explains.
- ✅ `node:http`, with `createServer`, `Server`, `IncomingMessage`, `ServerResponse`, `ClientRequest`, `request`, `get`, `Agent`, `globalAgent`, `METHODS`, `STATUS_CODES` and the header checks, over `node:net`, as [http.md](http.md) explains. Proxying from the environment, the diagnostics channels and the performance hooks are not there yet, header and request timeouts run as socket idle timeouts, and the parser does not pause a socket for backpressure.
- ✅ `node:https`, with `Agent`, `globalAgent`, `Server`, `createServer`, `get` and `request`, as [http.md](http.md) explains. TLS is [pending](#pending), so listening and connecting throw `ERR_NOT_IMPLEMENTED`, the server extends `http.Server` where node's extends `tls.Server`, and certificate material is stored without being checked.
- ✅ `node:http2`, with `connect`, `createServer`, `Http2Server`, the session and stream classes, `Http2ServerRequest`, `Http2ServerResponse`, `constants`, `getDefaultSettings`, `getPackedSettings`, `getUnpackedSettings`, `performServerHandshake` and `sensitiveHeaders`, over plain-text TCP (h2c), as [http2.md](http2.md) explains. TLS is [pending](#pending), so `createSecureServer` is not there and `connect` to an `https:` authority throws `ERR_HTTP2_UNSUPPORTED_PROTOCOL`.
- ✅ `node:os`, with the identity functions, the processor, memory and network readings, `userInfo`, the constants tables and process priority, as [node-modules.md](node-modules.md#nodeos) explains.
- ✅ `node:path`, with `node:path/posix` and `node:path/win32`.
- ✅ `node:perf_hooks`, the performance globals above as a module, with the histograms, as [perf-hooks.md](perf-hooks.md) explains.
- ✅ `node:process`, the `process` global as a module.
- ✅ `node:querystring`.
- ✅ `node:readline` and `node:readline/promises`, with `Interface`, `createInterface`, `Readline`, `emitKeypressEvents` and the cursor functions, as [readline.md](readline.md) explains.
- ✅ `node:sea`, as a program that is not a single executable application sees it: `isSea` gives false and the asset functions throw `ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION`.
- ✅ `node:stream`, `node:stream/promises` and `node:stream/consumers`, with `Stream`, `Readable`, `Writable`, `Duplex`, `Transform` and `PassThrough`, `pipeline`, `finished`, `compose`, `duplexPair`, `addAbortSignal`, the iterator helpers and the state checks, as [streams.md](streams.md) explains. The `fromWeb` and `toWeb` functions convert between node streams and web streams, and `node:stream/web` exports the web classes. The process standard streams are not `node:stream` streams yet.
- ✅ `node:sqlite`, with `DatabaseSync`, `StatementSync`, `Session`, `constants` and `backup`, as [sqlite.md](sqlite.md) explains. Native extensions and virtual table modules are refused with `ERR_NOT_IMPLEMENTED`.
- ✅ `node:string_decoder`.
- ✅ `node:test`, with `test`, `describe`, the hooks, `mock` and its timers, `snapshot`, the context assertions, `run` and the spec, tap, dot and junit reporters, as [test.md](test.md) explains. A compiled program holds no registration file or line, `run()` cannot run test files, and the reporter and snapshot switches are environment variables.
- ✅ `node:timers` and `node:timers/promises`.
- ✅ `node:trace_events`, with `createTracing` and `getEnabledCategories`. jsn has no trace agent, so enabled categories record no trace events.
- ✅ `node:v8`, with `cachedDataVersionTag`, `getHeapStatistics`, `getHeapSpaceStatistics`, `getHeapCodeStatistics`, `getCppHeapStatistics`, `setFlagsFromString`, `queryObjects`, `isStringOneByteRepresentation`, `serialize`, `deserialize` and their classes, `getHeapSnapshot`, `writeHeapSnapshot`, `GCProfiler`, `promiseHooks` and `startupSnapshot`, measured on jsn's own heap, as [v8.md](v8.md) explains. `setFlagsFromString` sets nothing, since there are no engine flags. The sampling profilers, coverage and the near-heap-limit functions are [pending](#pending).
- ✅ `node:worker_threads`, with `Worker`, which runs a compiled module of the program in another process of the same executable, as [worker-threads.md](worker-threads.md) explains, and `isMainThread`, `isInternalThread`, `threadId`, `threadName`, `resourceLimits`, `SHARE_ENV`, `parentPort` and `workerData`, `setEnvironmentData` and `getEnvironmentData`, `markAsUncloneable`, `markAsUntransferable` and `isMarkedAsUntransferable`, `receiveMessageOnPort`, `moveMessagePortToContext`, `postMessageToThread`, `locks` and the `MessageChannel`, `MessagePort` and `BroadcastChannel` globals, as [node-modules.md](node-modules.md#nodeworker_threads) explains. `moveMessagePortToContext` finds no context, since `node:vm` is left out.
- ✅ `node:cluster`, both the primary and the worker halves over `child_process.fork`'s IPC channel, without shared server handles, as [worker-threads.md](worker-threads.md#nodecluster) explains.
- ✅ `node:tty`, with `isatty`, `ReadStream` and `WriteStream`, `setRawMode`, `columns` and `rows`, `getWindowSize`, the cursor methods, `getColorDepth` and `hasColors`, as [tty.md](tty.md) explains. The streams sit over `node:stream`'s `Duplex` where node's sit over `net.Socket`, and the process standard streams are not tty streams yet.
- ✅ `node:dns` and `node:dns/promises`, with `lookup`, `lookupService`, `resolve` and the typed queries, `reverse`, `getServers`, `setServers`, the `Resolver` class and the result order functions, as [dns.md](dns.md) explains. Queries run one at a time on the immediate queue, a truncated answer is not retried over TCP, and on Windows the default resolver starts with no servers until `setServers` names some.
- ✅ `node:dgram`, with `createSocket`, the `Socket` class and all its methods but the legacy `sendto`, as [dgram.md](dgram.md) explains. A socket always binds in its own process, since `node:cluster` shares no handles, and `bind({ fd })` cannot adopt an existing descriptor.
- ✅ `node:child_process`, with `spawn`, `exec`, `execFile`, `fork` and their synchronous forms and the `ChildProcess` class, as [child-process.md](child-process.md) explains. A forked jsn program runs the program again, talks to its parent with `process.send` and tells itself apart by its environment, and spawning `process.execPath` with `-e` runs the compiled program again too.
- ✅ `node:zlib`, with the deflate, gzip, brotli and zstd functions in their synchronous, callback and stream forms, `constants`, `codes`, `crc32`, `crc32c` and the ZIP archive classes, as [zlib.md](zlib.md) explains. All but the ZIP classes run on the unmodified zlib, brotli and zstd libraries node bundles. zstd's `ZSTD_c_nbWorkers` parameter is refused, since the library is built without its worker threads.
- ✅ `node:url`, with `domainToASCII`, `domainToUnicode`, `pathToFileURL`, `fileURLToPath`, `fileURLToPathBuffer`, `format` and `urlToHttpOptions`, as [url.md](url.md) explains.
- ✅ `node:util` and `node:util/types`, but these parts:
  - `util.inspect` uses its `depth` and `customInspect` options and calls `util.inspect.custom`, nested values' too. Its other options, such as `showHidden`, `colors`, `compact`, `breakLength` and `sorted`, are read and passed to custom inspect methods, but do not change the text. `%o` in `util.format` shows what `%O` does, without node's hidden properties such as `[length]`.
  - `util.styleText` gives the text without colours when it writes to a stream, because jsn's standard streams are never a colour terminal, and `util.inspect.colors` is there but never used.
  - `getCallSites` validates its arguments as node validates them and gives an empty array, because jsn keeps no source positions for its frames, and `setTraceSigInt` records the flag and writes no trace when SIGINT arrives, because there is no call stack to print. `_errnoException` and `_exceptionWithHostPort` make node's system error objects.
  - `getSystemErrorName`, `getSystemErrorMap` and `getSystemErrorMessage` read libuv's error table from node v26.15.0, with each code as libuv gives it on Linux, macOS or Windows.

## Bun's standard library

jsn is to give all of Bun's standard library too, as Bun 1.4.5 has it: the `Bun` global, the `bun:sqlite`, `bun:test`, `bun:jsc` and `bun:bundle` modules, what Bun adds to the global object, `process` and `import.meta`, and importing the kinds of file Bun imports. None of it is built yet. [bun.md](bun.md) says what the goal covers and where to start, and the [Bun compatibility check](../scripts/check-compat-bun.md) gives the count.

## Left out because Node.js deprecates them

jsn leaves out every Node.js API and behaviour that Node.js v26 deprecates, as [CLAUDE.md](../CLAUDE.md) says. The source is [Node.js's list of deprecations](https://nodejs.org/docs/latest-v26.x/api/deprecations.html), with the stability 0 marks in node's API documentation. The [Node.js compatibility check](../scripts/check-compat-node.md) leaves them out too. These are left out of what jsn gives so far:

| Left out | Node.js deprecation | What jsn does instead |
| --- | --- | --- |
| `ecdh.setPublicKey()` | DEP0031 | Not there, on `ECDH.prototype` or on its handle. `ecdh.setPrivateKey()` sets the public key with the private key, and `ECDH.convertKey()` converts a public key between forms. |
| `node:punycode` | DEP0040 | No module. A program that imports it does not compile, `require("node:punycode")` throws `ERR_UNKNOWN_BUILTIN_MODULE`, and `require("punycode")` throws `MODULE_NOT_FOUND`. `url.domainToASCII` and `url.domainToUnicode` are node's replacements, in `node:url`. |
| `Http2Stream.prototype.priority()` and the `weight` stream option | DEP0194 | Not there; the option is ignored without a warning, as RFC 9113 dropped HTTP/2 priorities. |
| `http2.createServer()`'s top-level `Http1IncomingMessage` and `Http1ServerResponse` options | DEP0201 | Not moved into `http1Options`; give them in `http1Options`. |
| `fs.exists()` | DEP0013 | Not there. `fs.existsSync()` and `fs.access()` do the same. |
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
| Calling `Buffer()` or `new Buffer()` | DEP0005 | It throws a `TypeError` that names `Buffer.alloc()`, `Buffer.allocUnsafe()` and `Buffer.from()`, which do the same. |
| `buf.slice()` | DEP0158 | A Buffer has no `slice` of its own, so `buf.slice()` is `Uint8Array.prototype.slice()`, which copies the bytes where node's gave a view of them. `buf.subarray()` gives the view. |
| `SlowBuffer` and the `noAssert` argument of the read and write methods | DEP0030, DEP0102 | Not there, as in node 26, which removed them. `Buffer.allocUnsafeSlow()` does what `SlowBuffer` did. |
| `constants`, `domain`, `sys`, `_tls_common`, `_tls_wrap` and the `_http_*` modules | DEP0008, DEP0032, DEP0025, DEP0192, DEP0199 | Not in `builtinModules`, and `isBuiltin` gives `false`. jsn does not give the modules either. |
| `url.parse()`, `url.resolve()`, `url.resolveObject()` and the `url.Url` class | DEP0169, DEP0156 | Not there. The `URL` class does the same, as [url.md](url.md) explains. |
| The DeprecationWarning for an ES module found by the main field's extension or index lookup | DEP0151 | `module.findPackageJSON`, the one place jsn resolves a package's main entry at run time, finds the file and emits no warning, as [node-modules.md](node-modules.md#modulefindpackagejson) explains. |

## Left out because Bun deprecates them

jsn leaves out what Bun's own type definitions mark `@deprecated`, as [CLAUDE.md](../CLAUDE.md) says, and the [Bun compatibility check](../scripts/check-compat-bun.md) leaves the same names out by reading those marks. These are the ones in Bun 1.4.5:

| Left out | What Bun gives in its place |
| --- | --- |
| `Bun.readableStreamToBlob`, `Bun.readableStreamToBytes`, `Bun.readableStreamToJSON` and `Bun.readableStreamToText` | The stream's own `blob()`, `bytes()`, `json()` and `text()`. |
| `Bun.postgres` | `Bun.sql`. |
| `Bun.shrink` | Nothing. |
| `hmset` and `substr` of `Bun.RedisClient` | `hset` and `getrange`. |
| `scriptSrc` of a `Bun.FileSystemRouter` match | `src`. |
| `exec` of a `bun:sqlite` `Database` | `run`. |
| `import.meta.resolveSync` | `Bun.resolveSync`. |
| `import.meta.hot.decline` | Nothing. `import.meta.hot` is there only in Bun's development server. |
| `URL`, `CONNECTING`, `OPEN`, `CLOSING` and `CLOSED` on a `WebSocket` instance, where Bun's definitions mark them | `url`, and the constants of the `WebSocket` class. jsn's `WebSocket` is node's, which keeps the instance constants. |
| `BuildError` and `ResolveError` | `BuildMessage` and `ResolveMessage`. |
| `process.assert`, `CustomEvent.prototype.initCustomEvent` and `DOMException.prototype.code`, where Bun's definitions mark them | `node:assert`, the event's constructor and `DOMException.prototype.name`. jsn does what node does for these names. |

## Left out because they are legacy

New work on jsn adds no feature that its own language or platform calls legacy or deprecated, as [CLAUDE.md](../CLAUDE.md) says, and the compatibility checks leave such features out rather than count them as failures. These are left out so far:

| Left out | Why it is legacy | What jsn does instead |
| --- | --- | --- |
| `MessageEvent.prototype.initMessageEvent` | The HTML standard keeps it only for legacy content, as it does `Event.prototype.initEvent`: an event's constructor sets the same fields. | `new MessageEvent(type, init)`, as [event-target.md](event-target.md#errorevent-messageevent-and-closeevent) explains. |
| `Socket.prototype.sendto` of `node:dgram` | node's documentation does not list it, and its source keeps it only "for compatibility with dgram_legacy.js": a thin wrapper around `send` for old code. | `socket.send`, as [dgram.md](dgram.md) explains. The [Node.js compatibility check](../scripts/check-compat-node.md) has no item for it. |
| The Diffie-Hellman groups `modp1`, `modp2` and `modp5` of `crypto.getDiffieHellman` | node's documentation lists them as "still supported but deprecated" and says they may be removed. | `getDiffieHellman` throws node's `ERR_CRYPTO_UNKNOWN_DH_GROUP` for them, as for any unknown name; `modp14` to `modp18` work, as [crypto.md](crypto.md#diffie-hellman) explains. |
| `Function.prototype.caller`, `arguments.caller` and a non-strict function's own `caller` and `arguments` properties | V8's extensions, which TC39 keeps only in its "legacy reflection features" proposal and MDN marks deprecated and non-standard. | A function's `caller` and `arguments` are the accessors ECMA-262 puts on `Function.prototype`, which throw a TypeError. The [JavaScript conformance check](../scripts/check-conformance.md) leaves out the Test262 tests of the `caller` feature. |
| Legacy octal numbers such as `010`, numbers such as `08`, and octal escapes such as `"\01"`, `"\8"` and `"\9"` | ECMA-262 names them LegacyOctalIntegerLiteral, NonOctalDecimalIntegerLiteral and LegacyOctalEscapeSequence, legacy forms kept for old non-strict code. | jsn refuses them in non-strict code as strict mode code does. The [JavaScript conformance check](../scripts/check-conformance.md) leaves out the Test262 tests that use one and expect it to work; the tests that expect strict mode code to refuse one still run. |
| TypeScript's experimental decorators, `experimentalDecorators`, and the type metadata `emitDecoratorMetadata` adds | TypeScript keeps them for code written before ECMAScript's decorators, which TypeScript 5.0 took up in their place. | jsn reads ECMAScript's decorators, as [typescript-decorators.md](typescript-decorators.md) explains, so a program written for the experimental ones runs with ECMAScript's meaning. The [TypeScript compatibility check](../scripts/check-compat-typescript.md) leaves out the tests that set either option. |

Some legacy features were in jsn before this rule and stay, since the rule is for new work: TypeScript's `module` keyword for a namespace, the erasing of decorators on a parameter, and ECMAScript's legacy features that [security.md](security.md) lists, such as `__proto__` and the `RegExp` legacy static accessors.

## Left out of the compatibility checklists

Each compatibility check counts only what jsn means to give, as [compatibility.md](compatibility.md) explains. A check that node v26 fails itself is listed with the note "node v26 fails this too" and left out of the count in every checklist. Beyond that, each checklist leaves out:

| Checklist | What it leaves out |
| --- | --- |
| [ECMAScript](../scripts/check-compat-esm.md) | The tests of the compatibility table that run source text with `eval` or a `Function` constructor, which jsn bans, and its tests past ES2025. Tests that need non-strict mode fail in node too, since every program is a module. |
| [JavaScript standard library](../scripts/check-compat-stdlib.md) | Every entry of MDN's browser compatibility data that is not on the standards track, and every member node v26 does not have, such as one of a proposal node does not ship yet. |
| [Node.js](../scripts/check-compat-node.md) | Every name node itself cannot reach from an ES module, such as `require` and `__dirname`, every API node deprecates, as [Left out because Node.js deprecates them](#left-out-because-nodejs-deprecates-them) lists, and the names of `node:vm`, `node:repl`, `WebAssembly`, `node:wasi` and `module.stripTypeScriptTypes`, which need code made while a program runs, and of `node:ffi`, which is banned; all are [skipped on purpose](#skipped-on-purpose). The run page's completion table counts the checks taken out. |
| [Bun standard library](../scripts/check-compat-bun.md) | Every name node has too, which the other checklists count, every name Bun does not give a running program, every name [Bun deprecates](#left-out-because-bun-deprecates-them), and the names of `bun:ffi`, `Database.setCustomSQLite`, `Database.prototype.loadExtension`, `Bun.build`, `Bun.Transpiler` and `ShadowRealm`, which are banned and [skipped on purpose](#skipped-on-purpose). |
| [TypeScript](../scripts/check-compat-typescript.md) | The conformance tests in which TypeScript's compiler finds a syntax error, that are more than one file, that test JavaScript files, helper libraries or output files, that are plain JavaScript, which measure nothing of TypeScript, and that turn on the experimental decorators, as [Left out because they are legacy](#left-out-because-they-are-legacy) lists, and `additionOperatorWithAnyAndEveryType`, which prints a function's source text, [skipped on purpose](#skipped-on-purpose). |

## What comes next for Node.js

The [Node.js compatibility check](../scripts/check-compat-node.md) gives the count: on 27 December 2026 jsn passed 1581 of its 1685 checks. All that is left is under [Pending](#pending): TLS, the asymmetric half of `node:crypto`, `node:inspector` and six functions of `node:v8`.

`node:vm` and `node:repl` run source text, which jsn bans, so they stay out, as [Skipped on purpose](#skipped-on-purpose) says.

## Pending

Parts of a module that jsn has otherwise, not done yet but planned, unlike the features [Skipped on purpose](#skipped-on-purpose) below. Their compatibility checks still fail.

| Feature | Why it is pending |
| --- | --- |
| TLS: `node:tls`, requests and servers of `node:https`, `http2.createSecureServer`, and `fetch` and `WebSocket` over `https:` and `wss:` | Put off by the maintainer on 23 December 2026, to be picked up later. It is to come from an unmodified OpenSSL. |
| Asymmetric keys in `node:crypto` and the Web Crypto API: key generation, `createPrivateKey`, `createPublicKey`, `sign`, `verify`, public encryption, `X509Certificate`, `encapsulate` and `decapsulate`, with `createMac`, `parsePKCS12` and the rarer ciphers and hashes [crypto.md](crypto.md#what-is-not-implemented-yet) lists | Put off with TLS, since it is to use OpenSSL too. |
| `node:inspector` | Put off by the maintainer on 23 December 2026, to be picked up later. |
| `startCpuProfile`, `startHeapProfile`, `takeCoverage`, `stopCoverage`, `setHeapSnapshotNearHeapLimit` and `setHeapProfileNearHeapLimit` of `node:v8` | Put off by the maintainer on 23 December 2026: they need a sampling profiler and call frames in compiled code, or a heap limit, which jsn does not have, as [v8.md](v8.md) explains. |

## Skipped on purpose

| Feature | Why it is skipped |
| --- | --- |
| `eval` | jsn compiles ahead of time, so there is no compiler at run time to run source text. A direct `eval(...)` is a compile-time error, and the global `eval` throws an `EvalError`. |
| The `Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors | They compile source text at run time, as `eval` does. They throw an `EvalError`. `eval` and these constructors are banned, so the [ESM compatibility check](../scripts/check-compat-esm.md) leaves out the tests that run source text with them. |
| `node:vm` and `node:repl` | They compile and run source text at run time, as `eval` does. |
| Express 4 | Express 4 loads `deprecate.function` from depd as it starts (in `express/lib/request.js`, `express/lib/response.js` and body-parser), which builds each wrapped function from source text with `new Function`, which jsn bans. Express 5 does not call it and runs, as [call-sites.md](call-sites.md) says. |
| Koa | Koa 3.3 loads http-assert, whose own depd 1.1.2 builds its wrapper functions with `eval` as it loads, which jsn bans. |
| `import()` of a module no static import or string-literal `import()` names | A specifier built at run time can name any file, and jsn would have to compile that file while the program runs. A computed specifier finds the modules compiled into the program; for one that is not, jsn gives node's ERR_MODULE_NOT_FOUND when nothing is there, and an `EvalError` when a file or package is there that node would load, as [front-end.md](front-end.md) explains. |
| `WebAssembly` and `node:wasi` | They compile WebAssembly code while a program runs, which would need an interpreter or code written into memory at run time, both banned. |
| `module.stripTypeScriptTypes` | It needs a parser for source text in the runtime, which CLAUDE.md bans along with the features that would use one. |
| `node:ffi` and `process.dlopen` | Loading native libraries and calling into them is banned, as CLAUDE.md says: jsn has no `node:ffi` module, no `process.dlopen`, no dynamic library loading and no native call or callback layer. |
| `bun:ffi`, and `Database.setCustomSQLite` and `Database.prototype.loadExtension` of `bun:sqlite` | They load native libraries and call into them, which is FFI, banned as for `node:ffi`. |
| `Bun.build` and `Bun.Transpiler` | They parse source text and print it again while a program runs, which needs a parser for source text in the runtime, banned by CLAUDE.md. |
| `ShadowRealm` | `evaluate` compiles and runs source text, as `eval` does. Only Bun has it, not node. |
| `require` of a file the compiler cannot see | jsn compiles every module ahead of time, so `require` with a specifier computed at run time finds only a module the program also names with a literal, and never reads a file from disk, as [module-formats.md](module-formats.md) explains. |
| Locale data for languages other than English | It would put large data in every executable. `Intl` and the `toLocaleString` family give node's English (`en-US`) output for every locale, as [intl.md](intl.md) explains. `Intl.Locale`, which only describes tags, knows every locale. |
| `Function.prototype.toString` giving a function's source text | CLAUDE.md bans JavaScript and TypeScript source text in a compiled program, and carrying it would put the text of every function into the executable. It gives a placeholder such as `function name() { [native code] }`, so the 10 Test262 tests under `Function/prototype/toString` that compare source text and the TypeScript test `additionOperatorWithAnyAndEveryType` stay failures. |
| `Atomics.waitAsync` settling in node's order | Node settles a waiter in a task that runs after the due timers, so its promise settles later than jsn's, which settles in a microtask. |
| The depth at which deep recursion overflows | jsn throws the same `RangeError` as node, but its frames are a different size, so it throws after a different number of calls. |
| Node's report of an uncaught error or a crash | It holds the absolute file path, source lines and node's version, so the smoke tests leave it out of the comparison. The exit code is still compared. |
| Windows on aarch64 | Not a target yet. |
| aarch64 executables over 128 MiB | A call on aarch64 reaches 128 MiB at most, and jsn adds no jump islands to go further, so a program whose code passes 128 MiB, about 650,000 calls between modules, fails to compile there with an error. |

The examples of the skipped features that node can run are in `examples/skipped/`, so they are ready when one of them is taken up. No smoke test checks them.

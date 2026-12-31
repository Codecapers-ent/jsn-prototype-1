# Skipped on purpose

Every feature jsn leaves out on purpose on 31 December 2026, what it is and why it is left out. Each is here once, with a link to where the decision is recorded. The reasons are the ones the repository gives, and an entry says so where it gives none.

[issues.md](issues.md) lists the known faults in jsn's existing code, which are not on purpose. [scope.md](docs/scope.md) says what jsn does have. The features [put off for later](#put-off-for-later) have their own section at the end, since they are to come back.

## They run code made from text

jsn compiles every program ahead of time, and [CLAUDE.md](CLAUDE.md#no-dynamically-compiled-code) bans compiling or running code from text while a program runs, along with the parser, interpreter or JIT that it would need.

- **`eval`:** runs a string as code. A direct call is a compile error, and any other call throws an `EvalError`. [scope.md](docs/scope.md#skipped-on-purpose)
- **`Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors:** make a function from strings. They throw an `EvalError`, though `Function()` with no arguments still works. [scope.md](docs/scope.md#skipped-on-purpose)
- **`node:vm`:** compiles and runs source text in contexts of its own. [scope.md](docs/scope.md#skipped-on-purpose)
- **`node:repl`:** a prompt that runs what is typed into it. [scope.md](docs/scope.md#skipped-on-purpose)
- **`WebAssembly` and `node:wasi`:** compile WebAssembly code while the program runs, which needs an interpreter or machine code written into memory, both banned. [scope.md](docs/scope.md#skipped-on-purpose)
- **`import()` of a file that was not compiled in:** a name worked out while the program runs can be any file, which jsn would have to compile then. It finds only modules the program also names in plain text. [scope.md](docs/scope.md#skipped-on-purpose)
- **`require` of a file that was not compiled in:** the same, for CommonJS. [scope.md](docs/scope.md#skipped-on-purpose)
- **`module._compile`:** compiles source text as a CommonJS module. It is absent, since `require` compiles no source text. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **`module.registerHooks` calling its hooks:** node calls them as it finds and loads each module. jsn links every module before the program runs, so it keeps the hooks and never calls them. [node-module-hooks.zig](src/runtime/builtins/node-module-hooks.zig)
- **`module.stripTypeScriptTypes`:** takes the types out of TypeScript source text, which needs a parser in the runtime. [scope.md](docs/scope.md#skipped-on-purpose)
- **`new Worker` with `eval: true`:** starts a worker from source text. It throws an `EvalError`. [worker-threads.md](docs/worker-threads.md#how-a-workers-module-is-found)
- **`-e` for a child started from `process.execPath`:** node runs the text after `-e`. In jsn `process.execPath` is the compiled program, which runs again instead. [child-process.md](docs/child-process.md#differences-from-node)
- **`ShadowRealm`:** its `evaluate` runs source text. Bun has it and node does not. [scope.md](docs/scope.md#skipped-on-purpose)
- **`Bun.build` and `Bun.Transpiler`:** read source text and print it again while the program runs, which needs a parser in the runtime. [scope.md](docs/scope.md#skipped-on-purpose)
- **`bun -e`, `bun -p`, `bun run -` and `bun repl` as `jsn` commands:** they take a program as text. [future-features.md](docs/future-features.md#what-stays-out)
- **Express 4:** loads a version of the `depd` package that builds functions with `new Function`. Express 5 works. [scope.md](docs/scope.md#skipped-on-purpose)
- **Koa:** loads an older `depd` that uses `eval`. [scope.md](docs/scope.md#skipped-on-purpose)
- **Fastify:** makes functions from text as it runs. [getting-started-web.md](docs/getting-started-web.md#packages-and-frameworks)

## They load native libraries

[CLAUDE.md](CLAUDE.md#no-ffi) bans FFI: a program may not load a native library and call into it. It also says that every executable is [one file that needs no other](CLAUDE.md#one-self-contained-binary).

- **`node:ffi`:** node's module for calling native libraries. [scope.md](docs/scope.md#skipped-on-purpose)
- **`process.dlopen`:** loads a native addon by its path. [scope.md](docs/scope.md#skipped-on-purpose)
- **Native addons, `.node` files:** packages with compiled code of their own, such as `better-sqlite3` and Next.js. There is no loader for them. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **`loadExtension` of `node:sqlite`:** loads a SQLite extension. It throws `ERR_NOT_IMPLEMENTED`, since jsn loads no native code into a program. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **`bun:ffi`:** Bun's module for calling native libraries. [scope.md](docs/scope.md#skipped-on-purpose)
- **`Database.setCustomSQLite` and `Database.prototype.loadExtension` of `bun:sqlite`:** load another SQLite library, or an extension. [scope.md](docs/scope.md#skipped-on-purpose)

## They need the program's source text

[CLAUDE.md](CLAUDE.md#no-embedded-javascript-code) bans JavaScript and TypeScript source text in a compiled program.

- **A function's source text from `Function.prototype.toString`:** it gives a placeholder such as `function name() { [native code] }`. Carrying the text would also put every function's source into the executable. [scope.md](docs/scope.md#skipped-on-purpose)
- **The caller's expression in `assert.ok`'s message:** node reads the source file to quote it, and jsn writes `assert.ok(value)`. [node-modules.md](docs/node-modules.md#nodeassert) gives this reason, and also says that the difference is not an accepted one.
- **Node's exact report of an uncaught error or a crash:** it holds the file's absolute path, source lines and node's version, so the smoke tests don't compare it. They still compare the exit code. [scope.md](docs/scope.md#skipped-on-purpose)

## They need large data in every executable

- **Locale data for languages other than English:** `Intl` and the `toLocaleString` methods write English for every locale. The full data would add tens of megabytes to every executable. [intl.md](docs/intl.md#english-only)
- **The system's language in `navigator.language`:** it is always `en-US`. jsn has data for English only, so that is its default locale on every machine. [intl.md](docs/intl.md#english-only)
- **Splitting Thai, Lao, Khmer, Myanmar, Chinese and Japanese into words with `Intl.Segmenter`:** node uses a dictionary for each, and jsn gives each run of such text as one word. [intl.md](docs/intl.md#segmenter)
- **East Asian encodings in `TextDecoder`:** gb18030, gbk, big5, euc-jp, iso-2022-jp, shift_jis and euc-kr throw `ERR_ENCODING_NOT_SUPPORTED`. Node reads them through its full ICU data, which jsn does not hold; no further reason is recorded. [scope.md](docs/scope.md#node-globals)

## Order, limits and platforms

- **`Atomics.waitAsync` settling in node's order:** node settles it in a task after the due timers, and jsn in a microtask, so jsn's promise settles sooner. No reason is recorded for leaving it so. [scope.md](docs/scope.md#skipped-on-purpose)
- **The same depth of recursion before a stack overflow:** jsn throws the same `RangeError`, after a different number of calls, because its stack frames are a different size. [scope.md](docs/scope.md#skipped-on-purpose)
- **aarch64 executables with over 128 MiB of code:** a call on that processor reaches 128 MiB at most, and jsn adds no jumps to go further. Such a program fails to compile. [scope.md](docs/scope.md#skipped-on-purpose)
- **Windows on aarch64:** "Not a target yet" is all that is recorded. [scope.md](docs/scope.md#skipped-on-purpose)

## Work left to other tools

- **Type checking:** jsn takes TypeScript's types out without checking them, as Node.js and Bun do. `tsc` stays the tool that checks them. [getting-started-typescript.md](docs/getting-started-typescript.md)
- **`bun build` with its bundler options, `bun lint`, `bun check`, `bun init`, `bun create` and `bun upgrade` as `jsn` commands:** they are not on the maintainer's list of planned commands. [future-features.md](docs/future-features.md#what-stays-out)
- **`bun --hot`:** reloads code and keeps the process and its globals. The planned `--watch` restarts the program instead. No other reason is recorded, and the choice is still an open question. [future-features.md](docs/future-features.md#what-stays-out)

## Node.js deprecates them

[CLAUDE.md](CLAUDE.md#leave-out-what-nodejs-deprecates) leaves out everything Node.js v26 deprecates. All of these are from [scope.md](docs/scope.md#left-out-because-nodejs-deprecates-them), unless another link is given. The codes are node's own.

- **`node:punycode`:** converts international domain names (DEP0040). `url.domainToASCII` and `url.domainToUnicode` replace it.
- **`constants`, `domain`, `sys`, `_tls_common`, `_tls_wrap` and the `_http_*` modules:** old and internal modules (DEP0008, DEP0032, DEP0025, DEP0192, DEP0199).
- **`Buffer()` and `new Buffer()`:** make a buffer (DEP0005). They throw an error that names `Buffer.alloc`, `Buffer.allocUnsafe` and `Buffer.from`.
- **`buf.slice()` as a view:** node's gives a view of the same bytes (DEP0158). In jsn it copies them, and `buf.subarray()` gives the view.
- **`SlowBuffer` and the `noAssert` argument:** an unpooled buffer, and a way to skip checks (DEP0030, DEP0102). Node 26 has removed them too.
- **`fs.exists()`:** tells whether a file is there (DEP0013). `fs.existsSync()` and `fs.access()` replace it.
- **`path._makeLong()`:** an old name of `path.toNamespacedPath()` (DEP0080).
- **`url.parse()`, `url.resolve()`, `url.resolveObject()` and `url.Url`:** the old URL parser (DEP0169, DEP0156). The `URL` class replaces it.
- **`util.isArray()` and the 14 other `util.is...()` functions:** tell what type a value is (DEP0044 to DEP0058). `Array.isArray`, `typeof`, `instanceof` and `util.types` replace them.
- **`util._extend()`:** copies properties (DEP0060). `Object.assign()` replaces it.
- **`util.toUSVString()`:** repairs a string's broken surrogates (DEP0175). `String.prototype.toWellFormed()` replaces it.
- **`util.types.isNativeError()`:** tells whether a value is an error (DEP0197). `Error.isError()` replaces it.
- **`timers.active()`, `timers.enroll()`, `timers.unenroll()` and `timers._unrefActive()`:** old timer functions (DEP0126, DEP0095, DEP0096, DEP0127). `setTimeout` and a timer's own methods replace them.
- **`require.extensions` and `Module._extensions`:** add loaders for file types (DEP0039). jsn has no loader at run time to extend.
- **`module.parent`:** the module that first required this one (DEP0144). `require.main` and `module.children` are there.
- **`this` as `module.exports` at the top of a CommonJS module:** it is `undefined` in jsn (DEP0092). `exports` and `module.exports` replace it.
- **Falling back to `index.js` when a package's `"main"` names no file:** the package is not found (DEP0128).
- **The warning when `module.findPackageJSON` finds a package's main file by trying names:** the file is found, with no warning (DEP0151).
- **`Http2Stream.prototype.priority()` and the `weight` option:** HTTP/2 priorities, which RFC 9113 dropped (DEP0194).
- **`Http1IncomingMessage` and `Http1ServerResponse` as top-level options of `http2.createServer()`:** they go in `http1Options` (DEP0201).
- **`ecdh.setPublicKey()`:** sets a public key by hand (DEP0031). `ecdh.setPrivateKey()` sets both keys.
- **`crypto.fips`, `crypto.prng`, `crypto.pseudoRandomBytes` and `crypto.rng`:** a setting, and old names for random bytes (DEP0093, DEP0115, DEP0116). [crypto.md](docs/crypto.md#what-it-gives)
- **The Diffie-Hellman groups `modp1`, `modp2` and `modp5`:** node's documentation calls them deprecated and says they may be removed. `modp14` to `modp18` work. [scope.md](docs/scope.md#left-out-because-they-are-legacy)
- **`cluster.isMaster` and `cluster.setupMaster`:** old names of `cluster.isPrimary` and `cluster.setupPrimary`. [worker-threads.md](docs/worker-threads.md#nodecluster)
- **zlib's constants on the module itself:** node's source says these "should be considered deprecated". `zlib.constants` holds them. [zlib.md](docs/zlib.md#what-differs-from-node)
- **The warning for calling a zlib class without `new`:** the call works, with no warning (DEP0184). [zlib.md](docs/zlib.md#what-differs-from-node)

scope.md's table also lists calling `util.promisify` on a function that returns a promise (DEP0174). That still works in jsn and warns as node does, so it is not counted here.

## Bun deprecates them

[CLAUDE.md](CLAUDE.md#whatever-works-in-buns-standard-library-works-the-same-in-jsn) leaves out what Bun's own type definitions mark `@deprecated`. All of these are from [scope.md](docs/scope.md#left-out-because-bun-deprecates-them). None of the rest of Bun's standard library is built yet either, but that is planned.

- **`Bun.readableStreamToBlob`, `Bun.readableStreamToBytes`, `Bun.readableStreamToJSON` and `Bun.readableStreamToText`:** read a whole stream. The stream's own `blob()`, `bytes()`, `json()` and `text()` replace them.
- **`Bun.postgres`:** the old name of `Bun.sql`.
- **`Bun.shrink`:** Bun gives nothing in its place.
- **`hmset` and `substr` of `Bun.RedisClient`:** `hset` and `getrange` replace them.
- **`scriptSrc` of a `Bun.FileSystemRouter` match:** `src` replaces it.
- **`exec` of a `bun:sqlite` `Database`:** `run` replaces it.
- **`import.meta.resolveSync`:** `Bun.resolveSync` replaces it.
- **`import.meta.hot.decline`:** Bun gives nothing in its place, and `import.meta.hot` exists only in Bun's development server.
- **`BuildError` and `ResolveError`:** `BuildMessage` and `ResolveMessage` replace them.
- **Bun's `URL`, `CONNECTING`, `OPEN`, `CLOSING` and `CLOSED` on a `WebSocket` instance:** `url` and the class's constants replace them. jsn's `WebSocket` is node's, which keeps the constants on the instance.
- **Bun's `process.assert`, `initCustomEvent` of `CustomEvent` and `code` of `DOMException`:** `node:assert`, the event's constructor and `name` replace them. For these names jsn does what node does.

## They are legacy

[CLAUDE.md](CLAUDE.md#leave-out-legacy-features) adds no feature that its own language or platform calls legacy. The ones jsn had before that rule stay. These are from [scope.md](docs/scope.md#left-out-because-they-are-legacy), unless another link is given.

- **`MessageEvent.prototype.initMessageEvent`:** fills in an event after it is made. The HTML standard keeps it only for old content, and the constructor does the same.
- **`Socket.prototype.sendto` of `node:dgram`:** an undocumented wrapper that node keeps for old code. `socket.send` does the same.
- **`caller` and `arguments` of a function, and `arguments.caller`:** V8's extensions for seeing who called a function. Reading them on a function throws a `TypeError`.
- **Octal numbers such as `010`, numbers such as `08`, and escapes such as `"\01"` and `"\8"`:** forms the language standard keeps for old non-strict code. jsn refuses them everywhere.
- **TypeScript's `experimentalDecorators` and `emitDecoratorMetadata`:** the decorators TypeScript had before ECMAScript's, which jsn has instead.
- **Compiler options that TypeScript 6 deprecates:** ruled out by name. [CLAUDE.md](CLAUDE.md#leave-out-legacy-features)
- **A call as an assignment target in JavaScript, such as `f() = 1`:** allowed only by the standard's annex for browsers. It is a syntax error in JavaScript files, and works as `tsc` has it in TypeScript files. [HANDOVER.md](docs/HANDOVER.md#the-typescript-checks)
- **The `jsref` accessor on zlib's internal `Zlib` prototype:** node's source calls it "not public API". [zlib.md](docs/zlib.md#what-differs-from-node)

## Left out with no reason recorded

The docs say these are left out and don't say why.

- **Node's internal names on `process`:** `_rawDebug`, `binding`, `_linkedBinding`, `moduleLoadList`, `_events`, `domain`, `_exiting`, `_getActiveHandles`, `_kill`, `reallyExit`, `_fatalException`, `_tickCallback` and the profiler and debug names. [node-modules.md](docs/node-modules.md#the-process-global)
- **The deprecation warnings of `node:crypto`:** for making a `Hash` or `Hmac` directly, and for SHAKE without `outputLength` (DEP0179, DEP0181, DEP0198). [crypto.md](docs/crypto.md#what-differs-from-node)
- **`NODE_DEBUG=http2`:** node's debug log for HTTP/2. [http2.md](docs/http2.md#departures-from-node)

## Put off for later

These were put off on 23 December 2026 rather than skipped for good. [HANDOVER.md](docs/HANDOVER.md#dropped-to-pick-up-later) heads them "Dropped, to pick up later". Their checks still count as failures. They are missing features and not faults in existing code, so [issues.md](issues.md) leaves them out. No reason is recorded for putting them off, beyond what a line says.

- **TLS:** `node:tls`, the requests and servers of `node:https`, `http2.createSecureServer`, and `fetch` and `WebSocket` over `https:` and `wss:`. It is to come from OpenSSL.
- **The rest of `node:crypto`:** public and private keys, signing, certificates, `createMac`, `parsePKCS12` and the others HANDOVER.md names. It is to use OpenSSL too.
- **Moving the crypto code onto OpenSSL:** it replaces code written by hand to match OpenSSL, which the rule on libraries and ports does not allow.
- **Moving `node:sqlite` onto SQLite itself:** its engine is written by hand too.
- **`node:inspector`:** the module debuggers and profilers connect through.
- **Call frames in compiled code:** a record of each call, which gives `error.stack` its function names and places. [Part of it](docs/call-sites.md) has been built since, for `Error.prepareStackTrace`, and the planned [readable errors and call stacks](docs/future-features.md#readable-errors-and-call-stacks) need it.
- **The profiler functions of `node:v8`:** 6 functions, among them `startCpuProfile` and `startHeapProfile`. They need call frames or a heap limit, which jsn does not have.

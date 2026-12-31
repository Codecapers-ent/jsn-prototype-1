# Known faults

Every fault known in jsn's existing code, first gathered on 31 December 2026 from the docs, the audits, the comments in the source and CI. A fault is something jsn has but gets wrong: a wrong result, a crash, an option that is taken and ignored, a break of a rule in [CLAUDE.md](CLAUDE.md) by a test, or a comment that is wrong. Each is here once, with a link to where it was found.

The list was made by reading, not by running programs. A line says "not confirmed" where reading could not show whether the fault is still there.

These are not faults in existing code, so they are not on the list:

- What jsn leaves out on purpose or has put off, which [skipped.md](skipped.md) lists with the reasons, and the planned features in [future-features.md](docs/future-features.md).
- Features jsn doesn't have yet. [scope.md](docs/scope.md), [HANDOVER.md](docs/HANDOVER.md) and each module's own doc say what is missing.
- Code that works but is not a port of its original, which [faithful-port-audit.md](docs/faithful-port-audit.md) lists.
- Checks that don't run in CI, which [remaining-work.md](docs/remaining-work.md#checks-off-in-ci-on-windows-and-the-macs) lists, and the hardening in [TODO.md](TODO.md) and [security.md](docs/security.md).
- Bun's standard library, and the npm packages still to be tested.

## Tests

- **Unit tests that reach outside their process:** 29 test files use real sockets, processes or files of the machine, where a unit test should use a mock. The list comes from reading the tests, on 31 December 2026. None of them contacts an internet host.
  - Real sockets, on the loopback address or in Unix socket pairs: `node-net.test.zig`, `node-http.test.zig`, `node-http2-binding.test.zig`, `node-http2-server.test.zig`, `node-http2-session.test.zig`, `node-undici.test.zig`, `node-websocket.test.zig`, `node-fetch-index.test.zig`, `node-dgram.test.zig`, `node-udp-wrap.test.zig`, `node-ipc-channel.test.zig`, `node-worker.test.zig`, `platform.test.zig`, `platform-linux.test.zig` and `platform-linux-datagram.test.zig`.
  - Real processes, started or forked: `measure.test.zig`, `x86-64-backend.test.zig`, `aarch64-backend.test.zig`, `platform.test.zig`, `platform-macos-network.test.zig` and `node-worker.test.zig`.
  - Real files, most of them in temporary folders: `main.test.zig`, `measure.test.zig`, `platform.test.zig`, `exports-elements.test.zig`, `node-fs.test.zig`, `node-package-json.test.zig`, `node-globals-process.test.zig`, `node-v8.test.zig`, `node-zip.test.zig`, `node-sqlite.test.zig` and `node-http2-stream.test.zig`.
  - The system's own files, such as those in `/proc`: `executable.test.zig`, `platform-linux.test.zig` and `node-fetch-index.test.zig`.

## Compiler and modules

- **Deeply nested code:** nothing limits the depth or checks the stack, so the compiler can run out of stack and crash. [front-end.md](docs/front-end.md#limits)
- **`x += 1` in a strict function inside `with`:** when reading `x` deletes it, jsn always throws, where node does not throw if the strict function itself holds the statement. [strict-mode.md](docs/strict-mode.md#the-with-statement)

## TypeScript

- **Generic arrow functions in `.tsx`:** `<T,>(value: T) => value` is read as an element. [typescript-jsx.md](docs/typescript-jsx.md#not-read-yet)
- **Decorator order:** element decorators run before the class's `extends` expression, where tsc runs `extends` first. [typescript-decorators.md](docs/typescript-decorators.md#where-jsn-differs-from-tsc)
- **A decorated class's own name:** in a computed key or in `extends` it gives `undefined` instead of a `ReferenceError`. [typescript-decorators.md](docs/typescript-decorators.md#where-jsn-differs-from-tsc)
- **`import a = require("m")`:** the error that refuses it says jsn doesn't compile CommonJS modules, which it does. [ts-parse-import-aliases.zig](src/lib/ts-parse-import-aliases.zig)
- **Arrow function in a conditional:** `a ? (b): T => c : d` is a syntax error, where TypeScript reads it. [language.md](docs/language.md)

## Error messages

- **Calling something that is not a function:** the message names the value, "undefined is not a function", where V8 names the call, "obj.flush is not a function". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Module namespace errors:** writing to or deleting from a namespace object gives a general message, not V8's "Cannot assign to property 'x' of [object Module]". [HANDOVER.md](docs/HANDOVER.md#batch-4-import-attributes-and-ordering-fixes)

## JavaScript built-ins

- **Time zone on Linux:** programs always run in UTC, whatever `TZ` or the machine says. [executables.md](docs/executables.md), [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`Intl.DateTimeFormat` with no `timeZone`:** it uses UTC on every system, where node uses the machine's zone. [intl.md](docs/intl.md)
- **`Date.prototype.toString`:** it leaves out the zone's name, such as `(Australian Eastern Daylight Time)`, in every zone but UTC. [builtin-internals.md](docs/builtin-internals.md)
- **Regular expressions that backtrack a lot:** after 50 million steps the attempt gives a wrong "no match" instead of going on. [regexp.md](docs/regexp.md#limits)
- **Many capture groups:** a repeat restores at most 32 groups and a lookaround at most 64, so later groups can keep a wrong value. [regexp.md](docs/regexp.md#limits)
- **Repeated capture groups on long input:** a pattern such as `/(ab)*/` can run out of stack and end the process. [regexp.md](docs/regexp.md#limits)
- **Lookbehind with an unbounded repeat:** `(?<=^x*)` takes time that grows with the square of the input's length. [regexp.md](docs/regexp.md#limits)
- **The `i` flag on wide ranges:** a class range of more than 16,384 characters ignores `i`. [regexp.md](docs/regexp.md#case-insensitive-matching)
- **`Intl.DurationFormat`:** a string field from 2^63 to 2^64 is refused where node wraps it, and a digital duration whose milliseconds overflow prints other seconds than node's. [intl.md](docs/intl.md)
- **`Temporal` and the `era` option:** used alone it writes the date too, and with a time field, or alone on a year-month, it throws, where node gives text. [temporal.md](docs/temporal.md)
- **`WeakRef`:** its target can be collected within the job that read it, where the specification keeps it alive until the job ends. [garbage-collection.md](docs/garbage-collection.md#differences-from-the-specification)
- **Printing deeply nested values:** `inspect` has no stack check, so it can end the process instead of throwing a `RangeError`. [stack-limits.md](docs/stack-limits.md#what-isnt-covered)
- **`structuredClone` of a `Proxy`:** it can't tell the proxy from its target. [scope.md](docs/scope.md#node-globals)
- **`ArrayBuffer.prototype.transfer`:** it doesn't refuse a buffer marked untransferable. [node-modules.md](docs/node-modules.md#globals)
- **`navigator.locks.query`:** it lists held locks in the order they were granted, where node's order is its hash table's. [node-modules.md](docs/node-modules.md#globals)

## Event loop

- **Standard input blocks:** waiting for input stops timers, sockets and everything else. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **Slow work blocks:** file operations, name lookups, compression and slow cryptography run on the program's one thread, and their callbacks run with the immediates. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`unref()` on a server or socket:** it accepts and receives nothing while only a timer keeps the program alive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`unref()` on a child process:** its output and `'exit'` event don't arrive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`immediate.unref()`:** does nothing, so the immediate keeps the program alive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **Signals too early:** they are delivered between two immediates or two timers. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **After an exception in an immediate:** due timers run before the immediates that are left. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`'rejectionHandled'`:** never emitted. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **Child processes and message channels:** checked every millisecond, where node sleeps until one has something to say, so their events can come a turn late. [event-loop.md](docs/event-loop.md#where-it-differs-from-node), [child-process.md](docs/child-process.md#differences-from-node)
- **Order of ready sockets:** events of independent sockets can come in another order than node's on a busy machine. [HANDOVER.md](docs/HANDOVER.md#known-problems)

## The process object

- **Standard streams:** `process.stdin`, `stdout` and `stderr` are not `node:stream` or tty streams, so `process.stdout instanceof Writable` is false, and they have no `columns`, `rows`, `setRawMode` or `resize` event. [HANDOVER.md](docs/HANDOVER.md#known-problems), [tty.md](docs/tty.md#where-it-departs-from-node)
- **Last signal listener removed:** the system's default action is not restored, so the program carries on where node ends. [node-modules.md](docs/node-modules.md#the-process-global)
- **Listener added with `EventEmitter.prototype.on.call(process, ...)`:** it installs no signal handler. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.stdin.read(size)`:** ignores the size and gives the whole chunk. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.stdin.setEncoding`:** a character split between two chunks comes out wrong. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.stdin.pause()` and `pipe`:** a read already waiting still delivers its chunk, `pipe` ignores backpressure, and `unpipe` leaves the pipe's listeners on. [node-modules.md](docs/node-modules.md#the-process-global)
- **`console.log(process.env)`:** prints a `Proxy` and its target, not the variables. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.title`:** setting it doesn't change the name the system shows. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.getActiveResourcesInfo()`:** always an empty array. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.report`:** its stack, library and worker fields are empty, and no report is written on a signal, a fatal error or an uncaught exception. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.config` and `process.allowedNodeEnvironmentFlags`:** they hold less than node's, the second nothing at all. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.execve`:** it doesn't reset the terminal or publish on the `process.execve` diagnostics channel. [node-modules.md](docs/node-modules.md#the-process-global)
- **`node:process` on Windows:** the user and group id names are exports that hold `undefined`, where node has no such exports. [node-modules.md](docs/node-modules.md#the-process-global)

## Files and streams

- **`fs.cp`:** ignores its `filter` and `mode` options. [node-fs.zig](src/runtime/builtins/node-fs.zig) (`op_cp`)
- **The `'as'`, `'sa'`, `'as+'` and `'sa+'` flags:** they open with `O_DSYNC` where node uses `O_SYNC`. [node-fs.zig](src/runtime/builtins/node-fs.zig) (`flags_of_text`)
- **`fs.glob`:** ignores `withFileTypes`, and treats dotfiles and symlinked folders differently. [file-system.md](docs/file-system.md#what-differs-from-node)
- **Invalid arguments:** some reach the callback or reject the promise, where node throws at the call. [file-system.md](docs/file-system.md#what-differs-from-node)
- **Aborting a file operation:** the `signal` is read only before the operation starts, so a later abort does nothing. [file-system.md](docs/file-system.md#what-differs-from-node)
- **`fs.openAsBlob`:** the Blob holds the file as it was when made, where node reads the file each time. [file-system.md](docs/file-system.md#what-differs-from-node)
- **`fs.opendir`:** the entries are read at once, so later changes to the folder don't show. [file-system.md](docs/file-system.md#what-differs-from-node)
- **`fs.watch`:** polls the file's details instead of using the system's file events. [node-modules.md](docs/node-modules.md)
- **`FileHandle.getAsyncId()`:** always 0. [node-fs.zig](src/runtime/builtins/node-fs.zig)
- **Replacing `globalThis.setImmediate`:** it changes how `node:fs` callbacks run. [node-differences.md](docs/audits/node-differences.md#behaviour-differences-found)
- **Order of stream events:** `readable` and `end` at the end of data can come a turn late, and `close` can come in another order around `finish`. [streams.md](docs/streams.md#what-is-not-here-yet)
- **Order of a write after `end()` and of parallel pipelines:** the audit of 17 December 2026 found the `'error'` event late and a `pipeline` with an async generator early. Not confirmed since. [node-differences.md](docs/audits/node-differences.md#behaviour-differences-found)
- **`concurrency` in stream helpers:** `map`, `filter` and the others always run one value at a time. [streams.md](docs/streams.md#what-is-not-here-yet)
- **`Symbol(shapeMode)` on streams:** holds another value than node's `true`. [streams.md](docs/streams.md#what-is-not-here-yet)
- **Web byte streams:** `enqueue` copies the view, so it stays usable where node detaches it, and a BYOB read gives a copy. [streams.md](docs/streams.md#what-is-not-here-yet)
- **Tee of a web stream for `fetch`:** a chunk that is not a view is not cloned for the second branch. [streams.md](docs/streams.md#what-fetch-relies-on)

## Child processes, workers and clusters

- **`cluster`'s named exports:** a name that only the other half has imports as `undefined`, where node fails to link. [node-cluster.zig](src/runtime/builtins/node-cluster.zig)
- **A child's stdio streams:** plain streams, not sockets, so socket properties are missing. [child-process.md](docs/child-process.md#differences-from-node)
- **`stdio` arrays:** refused above 64 entries, where node has no limit. [child-process.md](docs/child-process.md#differences-from-node)
- **The `signal` option of `spawn` and `exec`:** an abort takes effect a step late. [child-process.md](docs/child-process.md#differences-from-node)
- **`SHARE_ENV`:** a worker doesn't share `process.env` with its parent. [node-worker.zig](src/runtime/builtins/node-worker.zig)
- **`resourceLimits`:** passed on and reported, but not enforced. [worker-threads.md](docs/worker-threads.md#worker_threads-worker)
- **`postMessageToThread`:** can't reach another worker's port. [node-modules.md](docs/node-modules.md#nodeworker_threads)
- **Printing a `MessagePort` or `BroadcastChannel`:** node's own form for them is missing. [node-modules.md](docs/node-modules.md#globals)

## Networking

- **`http` client `req.destroy()` before the response:** gives no `'error'` event, where node gives `ECONNRESET`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`http` timeouts:** `headersTimeout` and the server's `timeout` run as idle timeouts, so a slow request can be cut at another moment than node's. [http.md](docs/http.md#differences-from-node)
- **`http` backpressure:** the parser doesn't pause the socket, so a large body can gather in memory. [http.md](docs/http.md#differences-from-node)
- **`net` `lookup` option:** jsn resolves the name itself and only tells the function the answer, so a custom lookup can't replace it. [networking.md](docs/networking.md#differences-from-node)
- **`socket.resetAndDestroy()`:** sends no TCP reset. [networking.md](docs/networking.md#differences-from-node)
- **Order of a socket's own properties:** can differ from node's in the internal names. [networking.md](docs/networking.md#differences-from-node)
- **Named pipes on Windows:** a `\\.\pipe\` path becomes a socket file, so jsn and node programs can't reach each other's pipes. [networking.md](docs/networking.md#differences-from-node)
- **`dgram` link-local addresses:** shown with the interface's number, `fe80::1%2`, where node on Linux and macOS shows its name. [dgram.md](docs/dgram.md#where-jsn-differs-from-node)
- **`dns` answers cut short:** the `resolve` functions don't ask again over TCP, so records can be missing. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`dns` on Windows:** the resolver has no servers until `setServers` names some. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`resolver.setLocalAddress`:** kept but not used. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`http2` rate limits:** they never refill, so a long connection can be cut off for resets node would allow. [http2.md](docs/http2.md#departures-from-node)
- **`http2` exceptions in callbacks:** reported when the binding returns, where node reports them at once. [http2.md](docs/http2.md#departures-from-node)
- **`http2` `maxSessionMemory`:** counts estimates and queued data already read, so the limit is reached at another point than node's. [http2.md](docs/http2.md#departures-from-node)

## Cryptography

- **`createHash` with cSHAKE options:** `functionName` and `customization` are ignored for shake128 and shake256, so the digest is wrong with no error. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`pbkdf2` with no digest:** the error names the argument "algorithm" where node says "digest". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **AES-CTR in Web Crypto:** the `length` option is ignored, so a counter that wraps within fewer bits gives wrong output. [crypto.md](docs/crypto.md#what-differs-from-node)
- **Key brands can be faked:** `util.types.isKeyObject` and `isCryptoKey` read a symbol that any program can set and that shows on the key. [faithful-port-audit.md](docs/faithful-port-audit.md)
- **The global `crypto`:** a plain value, where node's is a getter. [crypto.md](docs/crypto.md#what-differs-from-node)
- **`argon2`'s callback:** called with `this` undefined, where node passes its job object. [crypto.md](docs/crypto.md#primes-and-argon2)

## SQLite

These come from jsn's own SQL engine, which the real SQLite is to replace.

- **Writing the database file:** the whole file is written over in one pass, so a failure part way leaves a broken database. [sqlite.md](docs/sqlite.md)
- **Two connections to one file:** they don't see each other's changes until one reopens, and there is no write-ahead log. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **A file that is not a database:** it fails when opened, where node fails at the first query. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **The authorizer:** it reports fewer actions than node, and `SQLITE_IGNORE` lets the action through. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **Options with no effect:** `deterministic`, `directOnly`, an aggregate's `inverse`, `enableDoubleQuotedStringLiterals`, `enableDefensive`, `timeout` and `limits`. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **`stat` counters:** `sort`, `autoindex`, `reprepare`, `filterHit` and `filterMiss` stay at zero, and the others differ from node's. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **Sessions:** changes come in table and row order, and a table dropped during the session records none. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **The tag store:** two template literals with the same text share one statement, so `size` can be smaller than node's. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **`backup`:** misses changes made while it runs. [sqlite.md](docs/sqlite.md#what-differs-from-node)

## Other Node.js modules

- **`util.inspect` options:** only `depth` and `customInspect` work, so `colors`, `showHidden`, `compact`, `breakLength`, `sorted`, `getters`, `maxArrayLength` and the rest change nothing, and a `Console` with `colorMode: true` prints no colours. [HANDOVER.md](docs/HANDOVER.md#known-problems), [node-modules.md](docs/node-modules.md#nodeconsole)
- **`%o` in `util.format`:** leaves out hidden properties such as `[length]`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Symbol keys in `util.inspect`:** the handover says node prints `[Symbol(k)]` where jsn prints `Symbol(k)`, but the comment in the code says node v26 prints `Symbol(k)` too. Not confirmed. [HANDOVER.md](docs/HANDOVER.md#known-problems), [inspect.zig](src/runtime/inspect.zig)
- **`util.styleText`:** never colours text for a stream, since jsn's standard streams are never a colour terminal. [scope.md](docs/scope.md#node-modules)
- **Deep equality of keys:** `util.isDeepStrictEqual` and `node:assert` lack node's checks for `Buffer`, `KeyObject` and `CryptoKey`. [node-comparisons.zig](src/runtime/builtins/node-comparisons.zig)
- **`console.context()`:** the console it gives lists its methods in another order than node's. [node-modules.md](docs/node-modules.md#nodeconsole)
- **Largest Buffer:** 4 GiB, where node allows 2^53 - 1 bytes. [node-modules.md](docs/node-modules.md)
- **`path.matchesGlob`:** rare patterns such as extglobs can give another answer than node's. [node-modules.md](docs/node-modules.md#nodepath)
- **`path.resolve("C:file")` on Windows:** uses the drive's root, where node uses the drive's own current folder. [node-modules.md](docs/node-modules.md#nodepath)
- **International domain names:** some characters, such as ligatures, can give another label than node's. [url.md](docs/url.md#domains)
- **`URLPattern`:** a regular expression node refuses can fail with the engine's error instead of node's. [url.md](docs/url.md#what-is-left-out)
- **`async_hooks` callbacks that throw:** the error is dropped, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`async_hooks` destroy hooks:** they don't run when a resource is garbage collected. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **Async context:** a `FinalizationRegistry` callback and a signal listener run in the empty context, not the one that registered them. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`runInAsyncScope` on something that is not a resource:** throws `ERR_INVALID_THIS`, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **Replacing a hook's callback while it is enabled:** takes effect only at the next `enable`. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`diagnostics_channel`:** channels are never collected, so an unused channel stays for the life of the program. [diagnostics-channel.md](docs/diagnostics-channel.md#where-it-departs-from-node)
- **`performance.nodeTiming.uvMetricsInfo`:** its counters are always zero. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`monitorEventLoopDelay`:** `samplePerIteration` records nothing, and the handle has no `close`, `ref`, `unref`, `hasRef` or `getAsyncId`. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`structuredClone` of a histogram:** doesn't use node's clone methods. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`readline` character widths:** some combining and wide characters are counted as one column. [node-readline.zig](src/runtime/builtins/node-readline.zig)
- **`readline` async iterator and wrong receivers:** the iterator lacks `Symbol(nodejs.watermarkData)`, and a method called on another object throws `ERR_INVALID_THIS` instead of node's `TypeError`. [readline.md](docs/readline.md#where-it-departs-from-node)
- **`node:tty` streams:** built on `Duplex` instead of `net.Socket`, so they lack a socket's properties, methods and option checks. [tty.md](docs/tty.md#where-it-departs-from-node)
- **zstd's `nbWorkers`, `jobSize` and `overlapLog`:** accepted with no effect, where node compresses on worker threads. [faithful-port-audit.md](docs/faithful-port-audit.md)
- **`CompressionStream` and the ZIP API:** their compressed bytes can differ from node's. [zlib.md](docs/zlib.md#what-differs-from-node)
- **`v8.serialize` of an array that once had a hole:** written in the dense form, where V8 writes the sparse one. [v8.md](docs/v8.md#departures-from-node)
- **`v8.deserialize` of an immutable ArrayBuffer:** gives an ordinary one. [v8.md](docs/v8.md#departures-from-node)
- **`v8.queryObjects`:** can count an object nothing uses any more, and counts the runtime's own objects. [v8.md](docs/v8.md#departures-from-node)
- **`v8.promiseHooks`:** calls for promises that built-ins make can differ from node's. [v8.md](docs/v8.md#departures-from-node)
- **Heap snapshot ids:** not kept from one snapshot to the next. [v8.md](docs/v8.md#departures-from-node)

## Code that differs from its original

All are from [faithful-port-audit.md](docs/faithful-port-audit.md), which names the source each has to match.

- **`node-errors.zig`:** `hideInternalStackFrames` is missing, `ERR_REQUIRE_ASYNC_MODULE` reads the wrong parent, messages that inspect with more options than `depth` differ, and other modules still make coded errors themselves.
- **`node-url-pattern.zig`:** ada's `URLPattern`, whose results did not all match node's when last compared.
- **`node-clone.zig` and `node-dom-exception.zig`:** the clone methods of `DOMException` and `QuotaExceededError`, so that cloning one gives the same class.
- **`process.getBuiltinModule` in `node-globals-process.zig`:** its comment says it throws for a module the program doesn't hold, but a computed name now brings in every built-in module. Not confirmed.

## Asserts and comments that are wrong

- **Asserts that check nothing:** 28 end in `or true`: 18 in `node-fs.zig`, 7 in `node-url-pattern.zig` and 3 in `node-url-parser.zig`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Layout comment in `linker.zig`:** gives the wrong order for what is in the text segment. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Comments in `parser.zig`:** they say the tree holds one item and that an import starts loading while the parser carries on, which is an older design. [front-end.md](docs/front-end.md#limits)
- **Comment in `node-dgram.zig`:** says jsn has no `node:cluster`, which it has. [node-dgram.zig](src/runtime/builtins/node-dgram.zig)

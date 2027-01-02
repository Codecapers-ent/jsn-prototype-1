# Compatibility checklist

Where a program works but jsn does something differently from node or TypeScript, or lacks something they have: valid code that jsn refuses, an option that it ignores, another message, another order of events or a missing name. Each box is ticked once jsn does the same. The places where jsn itself is broken are in [issues.md](issues.md).

These lines were gathered on 31 December 2026 by reading the docs, the audits and the comments in the source, and no program checks them. A line says "not confirmed" where reading could not show whether it still holds. The checklists that programs measure, for node, Bun, the language and TypeScript, are explained in [docs/compatibility.md](docs/compatibility.md). What jsn leaves out on purpose is in [skipped.md](skipped.md).

## TypeScript

- [ ] **A decorated class's own name:** in a computed key or in `extends` it gives `undefined` instead of a `ReferenceError`. [typescript-decorators.md](docs/typescript-decorators.md#where-jsn-differs-from-tsc)
- [ ] **`import a = require("m")`:** the error that refuses it says jsn doesn't compile CommonJS modules, which it does. [ts-parse-import-aliases.zig](src/lib/ts-parse-import-aliases.zig)
- [ ] **Arrow function in a conditional:** `a ? (b): T => c : d` is a syntax error, where TypeScript reads it. [language.md](docs/language.md)

## Error messages

- [ ] **Calling something that is not a function:** the message names the value, "undefined is not a function", where V8 names the call, "obj.flush is not a function". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- [ ] **Module namespace errors:** writing to or deleting from a namespace object gives a general message, not V8's "Cannot assign to property 'x' of [object Module]". [HANDOVER.md](docs/HANDOVER.md#batch-4-import-attributes-and-ordering-fixes)

## JavaScript built-ins

- [ ] **`Date.prototype.toString`:** it leaves out the zone's name, such as `(Australian Eastern Daylight Time)`, in every zone but UTC. [builtin-internals.md](docs/builtin-internals.md)
- [ ] **`Intl.DurationFormat`:** a string field from 2^63 to 2^64 is refused where node wraps it, and a digital duration whose milliseconds overflow prints other seconds than node's. [intl.md](docs/intl.md)
- [ ] **`structuredClone` of a `Proxy`:** it can't tell the proxy from its target. [scope.md](docs/scope.md#node-globals)
- [ ] **`ArrayBuffer.prototype.transfer`:** it doesn't refuse a buffer marked untransferable. [node-modules.md](docs/node-modules.md#globals)
- [ ] **`navigator.locks.query`:** it lists held locks in the order they were granted, where node's order is its hash table's. [node-modules.md](docs/node-modules.md#globals)

## Event loop

- [ ] **Signals too early:** they are delivered between two immediates or two timers. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- [ ] **After an exception in an immediate:** due timers run before the immediates that are left. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- [ ] **`'rejectionHandled'`:** never emitted. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- [ ] **Child processes and message channels:** checked every millisecond, where node sleeps until one has something to say, so their events can come a turn late. [event-loop.md](docs/event-loop.md#where-it-differs-from-node), [child-process.md](docs/child-process.md#differences-from-node)
- [ ] **Order of ready sockets:** events of independent sockets can come in another order than node's on a busy machine. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- [ ] **Slow work blocks:** file operations, name lookups, compression and slow cryptography run on the program's one thread, and their callbacks run with the immediates. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)

## The process object

- [ ] **Standard streams:** `process.stdout` and `stderr` are not `node:stream` or tty streams, so `process.stdout instanceof Writable` is false, and they have no `columns`, `rows`, `setRawMode` or `resize` event. [HANDOVER.md](docs/HANDOVER.md#known-problems), [tty.md](docs/tty.md#where-it-departs-from-node)
- [ ] **`process.stdin` from a pipe:** is a `Readable` and not a `net.Socket`, so it has no `remoteAddress`, `setTimeout` and the like, and a `ReadStream` of a file on Windows is one too. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **Last signal listener removed:** the system's default action is not restored, so the program carries on where node ends. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **Listener added with `EventEmitter.prototype.on.call(process, ...)`:** it installs no signal handler. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`console.log(process.env)`:** prints a `Proxy` and its target, not the variables. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`process.title`:** setting it doesn't change the name the system shows. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`process.getActiveResourcesInfo()`:** always an empty array. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`process.report`:** its stack, library and worker fields are empty, and no report is written on a signal, a fatal error or an uncaught exception. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`process.config` and `process.allowedNodeEnvironmentFlags`:** they hold less than node's, the second nothing at all. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`process.execve`:** it doesn't reset the terminal or publish on the `process.execve` diagnostics channel. [node-modules.md](docs/node-modules.md#the-process-global)
- [ ] **`node:process` on Windows:** the user and group id names are exports that hold `undefined`, where node has no such exports. [node-modules.md](docs/node-modules.md#the-process-global)

## Files and streams

- [ ] **The `'as'`, `'sa'`, `'as+'` and `'sa+'` flags:** they open with `O_DSYNC` where node uses `O_SYNC`. [node-fs.zig](src/runtime/builtins/node-fs.zig) (`flags_of_text`)
- [ ] **`fs.glob`:** ignores `withFileTypes`, and treats dotfiles and symlinked folders differently. [file-system.md](docs/file-system.md#what-differs-from-node)
- [ ] **Invalid arguments:** some reach the callback or reject the promise, where node throws at the call. [file-system.md](docs/file-system.md#what-differs-from-node)
- [ ] **Aborting a file operation:** the `signal` is read only before the operation starts, so a later abort does nothing. [file-system.md](docs/file-system.md#what-differs-from-node)
- [ ] **`fs.openAsBlob`:** the Blob holds the file as it was when made, where node reads the file each time. [file-system.md](docs/file-system.md#what-differs-from-node)
- [ ] **`fs.opendir`:** the entries are read at once, so later changes to the folder don't show. [file-system.md](docs/file-system.md#what-differs-from-node)
- [ ] **`fs.watch`:** polls the file's details instead of using the system's file events. [node-modules.md](docs/node-modules.md)
- [ ] **`FileHandle.getAsyncId()`:** always 0. [node-fs.zig](src/runtime/builtins/node-fs.zig)
- [ ] **Replacing `globalThis.setImmediate`:** it changes how `node:fs` callbacks run. [node-differences.md](docs/audits/node-differences.md#behaviour-differences-found)
- [ ] **Order of stream events:** `readable` and `end` at the end of data can come a turn late, and `close` can come in another order around `finish`. [streams.md](docs/streams.md#what-is-not-here-yet)
- [ ] **Order of a write after `end()` and of parallel pipelines:** the audit of 17 December 2026 found the `'error'` event late and a `pipeline` with an async generator early. Not confirmed since. [node-differences.md](docs/audits/node-differences.md#behaviour-differences-found)
- [ ] **`concurrency` in stream helpers:** `map`, `filter` and the others always run one value at a time. [streams.md](docs/streams.md#what-is-not-here-yet)
- [ ] **`Symbol(shapeMode)` on streams:** holds another value than node's `true`. [streams.md](docs/streams.md#what-is-not-here-yet)
- [ ] **Web byte streams:** `enqueue` copies the view, so it stays usable where node detaches it, and a BYOB read gives a copy. [streams.md](docs/streams.md#what-is-not-here-yet)
- [ ] **Tee of a web stream for `fetch`:** a chunk that is not a view is not cloned for the second branch. [streams.md](docs/streams.md#what-fetch-relies-on)
- [ ] **`fs.cp`:** ignores its `filter` and `mode` options. [node-fs.zig](src/runtime/builtins/node-fs.zig) (`op_cp`)

## Child processes, workers and clusters

- [ ] **Ticks between a child's events:** the events that are ready in one turn come one after another, and the `process.nextTick` callbacks and promise jobs that each queues run after them all, where node runs them before the next event. [node-child-process.zig](src/runtime/builtins/node-child-process.zig) (`poll_child`)
- [ ] **`cluster`'s named exports:** a name that only the other half has imports as `undefined`, where node fails to link. [node-cluster.zig](src/runtime/builtins/node-cluster.zig)
- [ ] **A child's stdio streams:** plain streams, not sockets, so socket properties are missing. [child-process.md](docs/child-process.md#differences-from-node)
- [ ] **`stdio` arrays:** refused above 64 entries, where node has no limit. [child-process.md](docs/child-process.md#differences-from-node)
- [ ] **The `signal` option of `spawn` and `exec`:** an abort takes effect a step late. [child-process.md](docs/child-process.md#differences-from-node)
- [ ] **`SHARE_ENV`:** a worker doesn't share `process.env` with its parent. [node-worker.zig](src/runtime/builtins/node-worker.zig)
- [ ] **`resourceLimits`:** passed on and reported, but not enforced. [worker-threads.md](docs/worker-threads.md#worker_threads-worker)
- [ ] **`postMessageToThread`:** can't reach another worker's port. [node-modules.md](docs/node-modules.md#nodeworker_threads)
- [ ] **Printing a `MessagePort` or `BroadcastChannel`:** node's own form for them is missing. [node-modules.md](docs/node-modules.md#globals)

## Networking

- [ ] **`http` timeouts:** `headersTimeout` and the server's `timeout` run as idle timeouts, so a slow request can be cut at another moment than node's. [http.md](docs/http.md#differences-from-node)
- [ ] **`net` `lookup` option:** jsn resolves the name itself and only tells the function the answer, so a custom lookup can't replace it. [networking.md](docs/networking.md#differences-from-node)
- [ ] **`socket.resetAndDestroy()`:** sends no TCP reset. [networking.md](docs/networking.md#differences-from-node)
- [ ] **Order of a socket's own properties:** can differ from node's in the internal names. [networking.md](docs/networking.md#differences-from-node)
- [ ] **Named pipes on Windows:** a `\\.\pipe\` path becomes a socket file, so jsn and node programs can't reach each other's pipes. [networking.md](docs/networking.md#differences-from-node)
- [ ] **`dgram` link-local addresses:** shown with the interface's number, `fe80::1%2`, where node on Linux and macOS shows its name. [dgram.md](docs/dgram.md#where-jsn-differs-from-node)
- [ ] **`resolver.setLocalAddress`:** kept but not used. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- [ ] **`http2` exceptions in callbacks:** reported when the binding returns, where node reports them at once. [http2.md](docs/http2.md#departures-from-node)
- [ ] **`http2` `maxSessionMemory`:** counts estimates and queued data already read, so the limit is reached at another point than node's. [http2.md](docs/http2.md#departures-from-node)
- [ ] **`http` client `req.destroy()` before the response:** gives no `'error'` event, where node gives `ECONNRESET`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- [ ] **`http` backpressure:** the parser doesn't pause the socket, so a large body can gather in memory. [http.md](docs/http.md#differences-from-node)

## Cryptography

- [ ] **`pbkdf2` with no digest:** the error names the argument "algorithm" where node says "digest". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- [ ] **Key brands can be faked:** `util.types.isKeyObject` and `isCryptoKey` read a symbol that any program can set and that shows on the key. [faithful-port-audit.md](docs/faithful-port-audit.md)
- [ ] **The global `crypto`:** a plain value, where node's is a getter. [crypto.md](docs/crypto.md#what-differs-from-node)
- [ ] **`argon2`'s callback:** called with `this` undefined, where node passes its job object. [crypto.md](docs/crypto.md#primes-and-argon2)

## SQLite

These come from jsn's own SQL engine, which the real SQLite is to replace.

- [ ] **A file that is not a database:** it fails when opened, where node fails at the first query. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- [ ] **Options with no effect:** `deterministic`, `directOnly`, an aggregate's `inverse`, `enableDoubleQuotedStringLiterals`, `enableDefensive`, `timeout` and `limits`. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- [ ] **`stat` counters:** `sort`, `autoindex`, `reprepare`, `filterHit` and `filterMiss` stay at zero, and the others differ from node's. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- [ ] **Sessions:** changes come in table and row order, and a table dropped during the session records none. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- [ ] **The tag store:** two template literals with the same text share one statement, so `size` can be smaller than node's. [sqlite.md](docs/sqlite.md#what-differs-from-node)

## Other Node.js modules

- [ ] **`util.inspect` options:** only `depth` and `customInspect` work, so `colors`, `showHidden`, `compact`, `breakLength`, `sorted`, `getters`, `maxArrayLength` and the rest change nothing, and a `Console` with `colorMode: true` prints no colours. [HANDOVER.md](docs/HANDOVER.md#known-problems), [node-modules.md](docs/node-modules.md#nodeconsole)
- [ ] **`%o` in `util.format`:** leaves out hidden properties such as `[length]`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- [ ] **Symbol keys in `util.inspect`:** the handover says node prints `[Symbol(k)]` where jsn prints `Symbol(k)`, but the comment in the code says node v26 prints `Symbol(k)` too. Not confirmed. [HANDOVER.md](docs/HANDOVER.md#known-problems), [inspect.zig](src/runtime/inspect.zig)
- [ ] **`util.styleText`:** never colours text for a stream, since jsn's standard streams are never a colour terminal. [scope.md](docs/scope.md#node-modules)
- [ ] **`console.context()`:** the console it gives lists its methods in another order than node's. [node-modules.md](docs/node-modules.md#nodeconsole)
- [ ] **Largest Buffer:** 4 GiB, where node allows 2^53 - 1 bytes. [node-modules.md](docs/node-modules.md)
- [ ] **`path.matchesGlob`:** rare patterns such as extglobs can give another answer than node's. [node-modules.md](docs/node-modules.md#nodepath)
- [ ] **`URLPattern`:** a regular expression node refuses can fail with the engine's error instead of node's. [url.md](docs/url.md#what-is-left-out)
- [ ] **`async_hooks` destroy hooks:** they don't run when a resource is garbage collected. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- [ ] **Async context:** a `FinalizationRegistry` callback and a signal listener run in the empty context, not the one that registered them. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- [ ] **`runInAsyncScope` on something that is not a resource:** throws `ERR_INVALID_THIS`, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- [ ] **Replacing a hook's callback while it is enabled:** takes effect only at the next `enable`. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- [ ] **`performance.nodeTiming.uvMetricsInfo`:** its counters are always zero. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- [ ] **`monitorEventLoopDelay`:** `samplePerIteration` records nothing, and the handle has no `close`, `ref`, `unref`, `hasRef` or `getAsyncId`. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- [ ] **`structuredClone` of a histogram:** doesn't use node's clone methods. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- [ ] **`readline` async iterator and wrong receivers:** the iterator lacks `Symbol(nodejs.watermarkData)`, and a method called on another object throws `ERR_INVALID_THIS` instead of node's `TypeError`. [readline.md](docs/readline.md#where-it-departs-from-node)
- [ ] **`node:tty` streams:** built on `Duplex` instead of `net.Socket`, so they lack a socket's properties, methods and option checks. [tty.md](docs/tty.md#where-it-departs-from-node)
- [ ] **zstd's `nbWorkers`, `jobSize` and `overlapLog`:** accepted with no effect, where node compresses on worker threads. [faithful-port-audit.md](docs/faithful-port-audit.md)
- [ ] **`CompressionStream` and the ZIP API:** their compressed bytes can differ from node's. [zlib.md](docs/zlib.md#what-differs-from-node)
- [ ] **`v8.serialize` of an array that once had a hole:** written in the dense form, where V8 writes the sparse one. [v8.md](docs/v8.md#departures-from-node)
- [ ] **`v8.deserialize` of an immutable ArrayBuffer:** gives an ordinary one. [v8.md](docs/v8.md#departures-from-node)
- [ ] **`v8.queryObjects`:** can count an object nothing uses any more, and counts the runtime's own objects. [v8.md](docs/v8.md#departures-from-node)
- [ ] **`v8.promiseHooks`:** calls for promises that built-ins make can differ from node's. [v8.md](docs/v8.md#departures-from-node)
- [ ] **Heap snapshot ids:** not kept from one snapshot to the next. [v8.md](docs/v8.md#departures-from-node)
- [ ] **`async_hooks` callbacks that throw:** the error is dropped, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- [ ] **`diagnostics_channel`:** channels are never collected, so an unused channel stays for the life of the program. [diagnostics-channel.md](docs/diagnostics-channel.md#where-it-departs-from-node)

## Code that differs from its original

All are from [faithful-port-audit.md](docs/faithful-port-audit.md), which names the source each has to match.

- [ ] **`node-errors.zig`:** `hideInternalStackFrames` is missing, `ERR_REQUIRE_ASYNC_MODULE` reads the wrong parent, messages that inspect with more options than `depth` differ, and other modules still make coded errors themselves.
- [ ] **`node-url-pattern.zig`:** ada's `URLPattern`, whose results did not all match node's when last compared.
- [ ] **`node-clone.zig` and `node-dom-exception.zig`:** the clone methods of `DOMException` and `QuotaExceededError`, so that cloning one gives the same class.

## Bun's standard library

- [ ] **Messages of TOML, XML and YAML errors:** they are the library's, not Bun's. [bun-global.md](docs/bun-global.md#differences-from-bun)
- [ ] **Edge cases of TOML, XML, YAML and JSONL:** some documents are refused or read differently. [bun-global.md](docs/bun-global.md#differences-from-bun)
- [ ] **`Bun.markdown`:** md4c and Bun's port of it read a few constructs differently. [bun-markdown.md](docs/bun-markdown.md#differences-from-bun)
- [ ] **`Bun.inspect`:** errors have no source excerpt, and some web classes print in node's form. [bun-global.md](docs/bun-global.md#differences-from-bun)
- [ ] **`library: "libdeflate"`:** zlib does the work, so the compressed bytes differ. [bun-global.md](docs/bun-global.md#differences-from-bun)

# Known faults

Every fault known in jsn on 31 December 2026, at 28f3d33, gathered from the docs, the audits, the comments in the source and CI. A fault is something jsn does wrong, a check that fails, or a break of the rules in [CLAUDE.md](CLAUDE.md). Each is here once, with a link to where it was found.

The list was made by reading, not by running programs. A line says "not confirmed" where reading could not show whether the fault is still there.

These are not faults, so they are left out: what [scope.md](docs/scope.md#skipped-on-purpose) skips on purpose, what CLAUDE.md bans or leaves out as deprecated or legacy, the planned features in [future-features.md](docs/future-features.md), Bun's standard library, and the npm packages still to be tested. That covers two failing checks: the conformance test that needs functions' source text, and `es2020IntlAPIs`, which needs locale data for other languages.

## Failing checks and CI

- **Compiler crash:** 3 JavaScript conformance tests in `language/module-code/top-level-await/syntax` crash the compiler with `panic: @memcpy arguments alias`: `block-await-expr-nested.js`, `export-dft-class-decl-await-expr-nested.js` and `for-await-expr-nested.js`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **TLS is missing:** 42 checks fail, for `node:tls`, `node:https` and `http2.createSecureServer`, and `fetch` and `WebSocket` cannot open `https:` and `wss:` URLs. Put off on 23 December 2026. [HANDOVER.md](docs/HANDOVER.md#dropped-to-pick-up-later)
- **Public-key crypto is missing:** 36 checks fail, for key pairs, signing, X.509 certificates, `createMac` and `parsePKCS12`, which throw `ERR_NOT_IMPLEMENTED`; the Web Crypto operations for such keys reject. Put off on 23 December 2026. [crypto.md](docs/crypto.md#what-is-not-implemented-yet)
- **`node:inspector` is missing:** 20 checks fail. Put off on 23 December 2026. [HANDOVER.md](docs/HANDOVER.md#dropped-to-pick-up-later)
- **V8's profilers, coverage and heap limit functions are missing:** 6 checks of `node:v8` fail. Put off on 23 December 2026. [scope.md](docs/scope.md#pending)
- **Checks off on the Macs:** conformance, the five compatibility checklists and the completion figure don't run in CI on either Mac, because they ran past their time limits. The cause of the slowness is not known. [remaining-work.md](docs/remaining-work.md#checks-off-in-ci-on-windows-and-the-macs)
- **Checks off on Windows:** the five compatibility checklists and the completion figure don't run in CI on Windows, for the same reason. [remaining-work.md](docs/remaining-work.md#checks-off-in-ci-on-windows-and-the-macs)
- **Unit tests too slow on the Apple silicon Mac:** they were stopped at their 1,380 second target, at test 1,761 of 1,877, in the [run for 978c64d](https://github.com/codecapers-ent/jsn-prototype-1/actions/runs/52752160926), though they passed on 576e809. The run for 28f3d33 got no machine, so that commit is untested there. [test-targets.tsv](scripts/test-targets.tsv)

## Compiler and modules

- **Static JSON imports:** `import data from "./data.json"` works without `with { type: "json" }`, where node throws `ERR_IMPORT_ATTRIBUTE_MISSING`, and an attribute other than `type` is not refused. [import-attributes.md](docs/import-attributes.md#departures-from-node)
- **One TypeScript module under two types:** importing it once without a type and once with `type: "json"` runs it once, where node runs it twice. [import-attributes.md](docs/import-attributes.md#departures-from-node)
- **Imports of a module that failed to link:** a later `import()` of one of them has its attributes checked, where node finds the module already loaded. [import-attributes.md](docs/import-attributes.md#departures-from-node)
- **Order of failed imports:** when several broken modules load at once, their rejections can come in another order than node's. [front-end.md](docs/front-end.md#modules-that-cannot-run)
- **Computed `import.source()`:** for a module that only a computed specifier names, one doc says it rejects with a `TypeError` where node gives a `SyntaxError`, and another says it gives node's error. Not confirmed. [runtime-abi.md](docs/runtime-abi.md#import), [front-end.md](docs/front-end.md#modules-that-cannot-run)
- **Symbolic links:** a file reached through a symbolic link and through its real path becomes two modules, where node has one. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **CommonJS named exports:** an export node finds in a few more forms, such as `module.exports = require("./other.js")`, can't be imported by name, so the compile fails. [module-formats.md](docs/module-formats.md#import-of-a-commonjs-module)
- **`file:` and `data:` specifiers:** an import can't name a file by URL. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **`import.meta.resolve`:** a package name throws, where node resolves it through `node_modules`. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **`require.resolve`:** its `paths` option is not supported. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **Computed `require`:** it reads no `package.json`, so it misses a compiled module that is reached through a package's `"exports"` or `"main"`. [module-formats.md](docs/module-formats.md#import-and-computed-specifiers)
- **Compiling on Windows with a relative path:** module paths stay relative to the entry file, and `node_modules` folders and `package.json` files above that folder are not found. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **Deeply nested code:** nothing limits the depth or checks the stack, so the compiler can run out of stack and crash. [front-end.md](docs/front-end.md#limits)
- **`x += 1` in a strict function inside `with`:** when reading `x` deletes it, jsn always throws, where node does not throw if the strict function itself holds the statement. [strict-mode.md](docs/strict-mode.md#the-with-statement)

## TypeScript

- **JSX not read:** fragments, `@jsxFrag`, type arguments on an element, an element as an attribute's value, spread children, HTML entities, and the automatic runtime of `"jsx": "react-jsx"`. [typescript-jsx.md](docs/typescript-jsx.md#not-read-yet)
- **Generic arrow functions in `.tsx`:** `<T,>(value: T) => value` is read as an element. [typescript-jsx.md](docs/typescript-jsx.md#not-read-yet)
- **Decorators refused:** on a default exported class with no name, on a class expression with no name, on an element named by a computed key or a number, with `yield` or `await` in a class expression's decorators, and on a private method that uses `super`. [typescript-decorators.md](docs/typescript-decorators.md#what-jsn-does-not-do-yet)
- **Decorator order:** element decorators run before the class's `extends` expression, where tsc runs `extends` first. [typescript-decorators.md](docs/typescript-decorators.md#where-jsn-differs-from-tsc)
- **A decorated class's own name:** in a computed key or in `extends` it gives `undefined` instead of a `ReferenceError`. [typescript-decorators.md](docs/typescript-decorators.md#where-jsn-differs-from-tsc)
- **`import a = require("m")`:** refused, with a message that says jsn doesn't compile CommonJS modules, which it now does. [ts-parse-import-aliases.zig](src/lib/ts-parse-import-aliases.zig)
- **`in` and `out` on a type parameter:** not read. [language.md](docs/language.md)
- **`accessor` fields:** one with a computed name, or a static one in a class with no name, is refused. [language.md](docs/language.md)
- **Arrow function in a conditional:** `a ? (b): T => c : d` is a syntax error, where TypeScript reads it. [language.md](docs/language.md)

## Executables

- **Fixed load address:** Linux and Windows executables always load at the same address, so they have no address randomization. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Constants can be executed:** read-only data shares the segment that holds the code. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Pointer tables stay writable:** the runtime's tables of pointers can be changed for the whole run. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Source paths in the executable:** each module's full path on the build machine is visible, and the same source built in another folder gives different bytes. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)

## Errors and call stacks

- **Calling something that is not a function:** the message names the value, "undefined is not a function", where V8 names the call, "obj.flush is not a function". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Module namespace errors:** writing to or deleting from a namespace object gives a general message, not V8's "Cannot assign to property 'x' of [object Module]". [HANDOVER.md](docs/HANDOVER.md#batch-4-import-attributes-and-ordering-fixes)
- **No useful `error.stack`:** it holds one `at <anonymous>` line instead of a line for each call, so `console.trace` writes no stack, `util.getCallSites` gives an empty array and `util.setTraceSigInt` writes nothing. Part of the planned call stacks. [call-sites.md](docs/call-sites.md#not-finished), [scope.md](docs/scope.md#node-globals)
- **Missing frames in call sites:** frames of built-in functions, of node's own modules, and of an async function's callers once it has awaited. [call-sites.md](docs/call-sites.md#not-finished)
- **Place of a getter's call:** a call the runtime makes for an operator or a property read reports the place of the call around it. [call-sites.md](docs/call-sites.md#not-finished)

## JavaScript built-ins

- **Time zone on Linux:** programs always run in UTC, whatever `TZ` or the machine says. [executables.md](docs/executables.md), [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`Intl.DateTimeFormat` with no `timeZone`:** it uses UTC on every system, where node uses the machine's zone. [intl.md](docs/intl.md)
- **`Date.prototype.toString`:** it leaves out the zone's name, such as `(Australian Eastern Daylight Time)`, in every zone but UTC. [builtin-internals.md](docs/builtin-internals.md)
- **Regular expressions that backtrack a lot:** after 50 million steps the attempt gives a wrong "no match" instead of going on. [regexp.md](docs/regexp.md#limits)
- **Many capture groups:** a repeat restores at most 32 groups and a lookaround at most 64, so later groups can keep a wrong value. [regexp.md](docs/regexp.md#limits)
- **Repeated capture groups on long input:** a pattern such as `/(ab)*/` can run out of stack and end the process. [regexp.md](docs/regexp.md#limits)
- **Lookbehind with an unbounded repeat:** `(?<=^x*)` takes time that grows with the square of the input's length. [regexp.md](docs/regexp.md#limits)
- **The `i` flag on wide ranges:** a class range of more than 16,384 characters ignores `i`. [regexp.md](docs/regexp.md#case-insensitive-matching)
- **`Intl.Segmenter`:** it can't split Thai, Lao, Khmer, Myanmar, Chinese or Japanese text into words, so each run is one word. [intl.md](docs/intl.md)
- **`Intl.DurationFormat`:** a string field from 2^63 to 2^64 is refused where node wraps it, and a digital duration whose milliseconds overflow prints other seconds than node's. [intl.md](docs/intl.md)
- **`Temporal` calendars:** only `iso8601` works, and node's others, such as `gregory` and `japanese`, throw. [temporal.md](docs/temporal.md)
- **`Temporal` and the `era` option:** used alone it writes the date too, and with a time field, or alone on a year-month, it throws, where node gives text. [temporal.md](docs/temporal.md)
- **`WeakRef`:** its target can be collected within the job that read it, where the specification keeps it alive until the job ends. [garbage-collection.md](docs/garbage-collection.md#differences-from-the-specification)
- **Printing deeply nested values:** `inspect` has no stack check, so it can end the process instead of throwing a `RangeError`. [stack-limits.md](docs/stack-limits.md#what-isnt-covered)
- **`structuredClone` transfers:** only ArrayBuffers can be transferred, not a `MessagePort`, an `AbortSignal` or node's other transferable objects. [node-modules.md](docs/node-modules.md#globals), [abort.md](docs/abort.md#departure)
- **`structuredClone` of a `Proxy`:** it can't tell the proxy from its target. [scope.md](docs/scope.md#node-globals)
- **`ArrayBuffer.prototype.transfer`:** it doesn't refuse a buffer marked untransferable. [node-modules.md](docs/node-modules.md#globals)
- **`navigator.language`:** always `en-US`, where node reads the system's locale. [node-modules.md](docs/node-modules.md#globals)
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
- **`fs.Stats`:** has no `atimeInstant` or related Temporal getters. [file-system.md](docs/file-system.md#what-differs-from-node)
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

- **Handles can't be sent:** `send` with a socket or server throws `ERR_INVALID_HANDLE_TYPE`. [worker-threads.md](docs/worker-threads.md#the-ipc-channel)
- **`node:cluster` shares no servers:** each worker listens on its own socket, `exclusive` changes nothing, and a `BoundSocket` can't move to a worker. [worker-threads.md](docs/worker-threads.md#nodecluster), [networking.md](docs/networking.md#differences-from-node)
- **`cluster`'s named exports:** a name that only the other half has imports as `undefined`, where node fails to link. [node-cluster.zig](src/runtime/builtins/node-cluster.zig)
- **A child's stdio streams:** plain streams, not sockets, so socket properties are missing. [child-process.md](docs/child-process.md#differences-from-node)
- **`stdio` arrays:** refused above 64 entries, where node has no limit. [child-process.md](docs/child-process.md#differences-from-node)
- **The `signal` option of `spawn` and `exec`:** an abort takes effect a step late. [child-process.md](docs/child-process.md#differences-from-node)
- **Shared memory:** a `Worker` is a process, so `SharedArrayBuffer` and `Atomics` are not shared with it. [worker-threads.md](docs/worker-threads.md#worker_threads-worker)
- **`SHARE_ENV`:** a worker doesn't share `process.env` with its parent. [node-worker.zig](src/runtime/builtins/node-worker.zig)
- **`resourceLimits`:** passed on and reported, but not enforced. [worker-threads.md](docs/worker-threads.md#worker_threads-worker)
- **`worker.getHeapSnapshot`, `startCpuProfile` and `startHeapProfile`:** reject with `ERR_NOT_IMPLEMENTED`. [node-worker.zig](src/runtime/builtins/node-worker.zig)
- **`postMessageToThread`:** can't reach another worker's port, and its rejection comes before timers and immediates that node runs first. [node-modules.md](docs/node-modules.md#nodeworker_threads)
- **Printing a `MessagePort` or `BroadcastChannel`:** node's own form for them is missing. [node-modules.md](docs/node-modules.md#globals)

## Networking

- **`http` client `req.destroy()` before the response:** gives no `'error'` event, where node gives `ECONNRESET`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`http` proxies:** `setGlobalProxyFromEnv` does nothing, and agents ignore proxy settings. [http.md](docs/http.md#differences-from-node)
- **`http` timeouts:** `headersTimeout` and the server's `timeout` run as idle timeouts, so a slow request can be cut at another moment than node's. [http.md](docs/http.md#differences-from-node)
- **`http` backpressure:** the parser doesn't pause the socket, so a large body can gather in memory. [http.md](docs/http.md#differences-from-node)
- **`http` diagnostics channels:** `http.server.request.start` and the related channels are not published. [http.md](docs/http.md#differences-from-node)
- **`fetch` over HTTP/2:** not supported. [fetch.md](docs/fetch.md)
- **`net` `lookup` option:** jsn resolves the name itself and only tells the function the answer, so a custom lookup can't replace it. [networking.md](docs/networking.md#differences-from-node)
- **`socket.resetAndDestroy()`:** sends no TCP reset. [networking.md](docs/networking.md#differences-from-node)
- **`net._createServerHandle`:** its handle lacks node's reading and writing methods. [networking.md](docs/networking.md#differences-from-node)
- **Order of a socket's own properties:** can differ from node's in the internal names. [networking.md](docs/networking.md#differences-from-node)
- **Named pipes on Windows:** a `\\.\pipe\` path becomes a socket file, so jsn and node programs can't reach each other's pipes. [networking.md](docs/networking.md#differences-from-node)
- **`dgram` `bind({ fd })`:** always throws `ERR_INVALID_FD_TYPE`. [dgram.md](docs/dgram.md#where-jsn-differs-from-node)
- **`dgram` link-local addresses:** shown with the interface's number, `fe80::1%2`, where node on Linux and macOS shows its name. [dgram.md](docs/dgram.md#where-jsn-differs-from-node)
- **`dns.lookup` on Linux:** reads only the hosts file and DNS, so names from mDNS or LDAP are not found. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`dns` answers cut short:** the `resolve` functions don't ask again over TCP, so records can be missing. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`dns` on Windows:** the resolver has no servers until `setServers` names some. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`resolver.setLocalAddress`:** kept but not used. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`http2` sockets without a stream handle:** a session over a stream that is not a `node:net` socket throws `ERR_INVALID_ARG_TYPE`. [http2.md](docs/http2.md#departures-from-node)
- **`http2` `respondWithFD`:** refuses an `fs/promises` FileHandle. [http2.md](docs/http2.md#departures-from-node)
- **`http2` rate limits:** they never refill, so a long connection can be cut off for resets node would allow. [http2.md](docs/http2.md#departures-from-node)
- **`http2` exceptions in callbacks:** reported when the binding returns, where node reports them at once. [http2.md](docs/http2.md#departures-from-node)
- **`http2` `maxSessionMemory`:** counts estimates and queued data already read, so the limit is reached at another point than node's. [http2.md](docs/http2.md#departures-from-node)

## Cryptography

- **`createHash` with cSHAKE options:** `functionName` and `customization` are ignored for shake128 and shake256, so the digest is wrong with no error. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`pbkdf2` with no digest:** the error names the argument "algorithm" where node says "digest". [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **AES-CTR in Web Crypto:** the `length` option is ignored, so a counter that wraps within fewer bits gives wrong output. [crypto.md](docs/crypto.md#what-differs-from-node)
- **Ciphers that throw:** ARIA, Camellia, DES, SM4 and the AES wrap, SIV, OCB, XTS and CTS forms are listed by `getCiphers` but throw `ERR_NOT_IMPLEMENTED`. [crypto.md](docs/crypto.md#what-is-not-implemented-yet)
- **Hashes that throw:** SM3, the Keccak forms, `md5-sha1` and some truncated SHA-2 forms are listed by `getHashes` but fail. [crypto.md](docs/crypto.md#what-is-not-implemented-yet)
- **ECDH is not hardened:** jsn's own curve arithmetic branches on rare cases and hides less about the private key than OpenSSL's. [security.md](docs/security.md#ecdhs-curve-arithmetic-is-not-hardened-like-openssls)
- **Key brands can be faked:** `util.types.isKeyObject` and `isCryptoKey` read a symbol that any program can set and that shows on the key. [faithful-port-audit.md](docs/faithful-port-audit.md)
- **The global `crypto`:** a plain value, where node's is a getter. [crypto.md](docs/crypto.md#what-differs-from-node)
- **`argon2`'s callback:** called with `this` undefined, where node passes its job object. [crypto.md](docs/crypto.md#primes-and-argon2)

## SQLite

These come from jsn's own SQL engine, which the real SQLite is to replace.

- **Missing SQL:** triggers, JSON functions, window functions and `SET (a, b) = (SELECT ...)`. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **`createModule`:** throws `ERR_NOT_IMPLEMENTED`, and there are no virtual tables. [sqlite.md](docs/sqlite.md#what-differs-from-node)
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
- **`assert.ok` with no message:** the error says `assert.ok(value)` where node quotes the caller's own expression. The doc calls it a difference that is not accepted, though quoting needs source text, which CLAUDE.md bans. [node-modules.md](docs/node-modules.md)
- **Deep equality of keys:** `util.isDeepStrictEqual` and `node:assert` lack node's checks for `Buffer`, `KeyObject` and `CryptoKey`. [node-comparisons.zig](src/runtime/builtins/node-comparisons.zig)
- **`console.context()`:** the console it gives lists its methods in another order than node's. [node-modules.md](docs/node-modules.md#nodeconsole)
- **Largest Buffer:** 4 GiB, where node allows 2^53 - 1 bytes. [node-modules.md](docs/node-modules.md)
- **`path.matchesGlob`:** rare patterns such as extglobs can give another answer than node's. [node-modules.md](docs/node-modules.md#nodepath)
- **`path.resolve("C:file")` on Windows:** uses the drive's root, where node uses the drive's own current folder. [node-modules.md](docs/node-modules.md#nodepath)
- **International domain names:** some characters, such as ligatures, can give another label than node's. [url.md](docs/url.md#domains)
- **`URLPattern`:** a regular expression node refuses can fail with the engine's error instead of node's. [url.md](docs/url.md#what-is-left-out)
- **`module.registerHooks`:** the hooks are kept but never called. [node-module-hooks.zig](src/runtime/builtins/node-module-hooks.zig)
- **`module.findPackageJSON`:** gives no "Did you mean to import" hint, and throws `ERR_NOT_IMPLEMENTED` for an empty specifier that reaches a package with `"exports"`. [node-modules.md](docs/node-modules.md)
- **`node:trace_events`:** an enabled category records nothing and writes no file. [node-modules.md](docs/node-modules.md)
- **`async_hooks` callbacks that throw:** the error is dropped, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`async_hooks` for other modules:** files, sockets and other handles get no async ids and no notifications. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`async_hooks` destroy hooks:** they don't run when a resource is garbage collected. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **Async context:** a `FinalizationRegistry` callback and a signal listener run in the empty context, not the one that registered them. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`runInAsyncScope` on something that is not a resource:** throws `ERR_INVALID_THIS`, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **Replacing a hook's callback while it is enabled:** takes effect only at the next `enable`. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`diagnostics_channel`:** channels are never collected, so an unused channel stays for the life of the program. [diagnostics-channel.md](docs/diagnostics-channel.md#where-it-departs-from-node)
- **`perf_hooks` entries:** none are made for garbage collection, HTTP, HTTP/2, network or DNS. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`performance.nodeTiming.uvMetricsInfo`:** its counters are always zero. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`monitorEventLoopDelay`:** `samplePerIteration` records nothing, and the handle has no `close`, `ref`, `unref`, `hasRef` or `getAsyncId`. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`structuredClone` of a histogram:** doesn't use node's clone methods. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)
- **`readline` history files:** never read or written, with no error. [readline.md](docs/readline.md#where-it-departs-from-node)
- **`readline` character widths:** some combining and wide characters are counted as one column. [node-readline.zig](src/runtime/builtins/node-readline.zig)
- **`readline` async iterator and wrong receivers:** the iterator lacks `Symbol(nodejs.watermarkData)`, and a method called on another object throws `ERR_INVALID_THIS` instead of node's `TypeError`. [readline.md](docs/readline.md#where-it-departs-from-node)
- **`node:tty` streams:** built on `Duplex` instead of `net.Socket`, so they lack a socket's properties, methods and option checks. [tty.md](docs/tty.md#where-it-departs-from-node)
- **`node:test` places:** failing tests are reported with no file or line. [test.md](docs/test.md#departures-from-node)
- **zstd's `nbWorkers`, `jobSize` and `overlapLog`:** accepted with no effect, where node compresses on worker threads. [faithful-port-audit.md](docs/faithful-port-audit.md)
- **`CompressionStream` and the ZIP API:** their compressed bytes can differ from node's. [zlib.md](docs/zlib.md#what-differs-from-node)
- **`v8.serialize` of an array that once had a hole:** written in the dense form, where V8 writes the sparse one. [v8.md](docs/v8.md#departures-from-node)
- **`v8.deserialize` of an immutable ArrayBuffer:** gives an ordinary one. [v8.md](docs/v8.md#departures-from-node)
- **`v8.queryObjects`:** can count an object nothing uses any more, and counts the runtime's own objects. [v8.md](docs/v8.md#departures-from-node)
- **`v8.promiseHooks`:** calls for promises that built-ins make can differ from node's. [v8.md](docs/v8.md#departures-from-node)
- **Heap snapshot ids:** not kept from one snapshot to the next. [v8.md](docs/v8.md#departures-from-node)

## Code that is not a faithful port

CLAUDE.md allows only an unmodified library or a faithful port of the original, and these are neither. All are from [faithful-port-audit.md](docs/faithful-port-audit.md), which names the source each has to match. Its open entries for behaviour already listed above are not repeated.

### Whole files to translate again or replace

- **`node-errors.zig`:** `hideInternalStackFrames` is missing, `ERR_REQUIRE_ASYNC_MODULE` reads the wrong parent, messages that inspect with more options than `depth` differ, and other modules still make coded errors themselves.
- **`node-web-streams.zig`:** Web Streams, `Blob` and `File`.
- **`node-url.zig`:** `URL` and `node:url`.
- **`node-url-parser.zig`:** node's URL parser, ada.
- **`node-url-pattern.zig`:** ada's `URLPattern`, whose results did not all match node's when last compared.
- **`node-globals-process.zig`:** the process object.
- **`node-process.zig`:** the process object's native functions.
- **`node-perf-hooks.zig`:** translated but for the parts listed above.
- **`node-clone.zig`:** `structuredClone`.
- **`node-clone.zig` and `node-dom-exception.zig`:** the clone methods of `DOMException` and `QuotaExceededError`, so that cloning one gives the same class.
- **`transcode` in `node-buffer.zig`:** written to give ICU's results instead of using ICU.
- **`node-zlib.zig`:** the ZIP API and `CompressionStream`.
- **`node-zlib-core.zig`:** jsn's own zlib and zstd code, still used by the ZIP API and `CompressionStream`.
- **`node-brotli-core.zig`:** jsn's own brotli code.
- **`node-zip-core.zig`:** ZIP archives.
- **`node-net-core.zig`:** libuv's TCP and pipes.
- **`node-udp-wrap.zig`:** libuv's UDP.
- **`node-dns-core.zig`:** c-ares.
- **`node-crypto.zig`:** `node:crypto` and Web Crypto.
- **`node-sqlite.zig`:** node's side of `node:sqlite`.
- **`node-stream.zig`:** `node:stream`.
- **`inspect.zig`:** `util.inspect`.
- **`ClonedAbortSignal` and the transfer methods in `node-abort.zig`:** `transferableAbortSignal` and `transferableAbortController` give ordinary ones.
- **`report_uncaught` in `runtime.zig`:** an uncaught error is not printed as node prints it, so an unhandled `'error'` event lacks "Emitted 'error' event at".
- **`node-crypto-core.zig`:** hand-written RIPEMD-160, AES-192 and AES modes, to be replaced by OpenSSL.
- **`node-crypto-ec.zig`:** to be replaced by OpenSSL.
- **`node-crypto-ec-curves.zig`:** to be replaced by OpenSSL.
- **`node-crypto-bignum.zig`:** to be replaced by OpenSSL.
- **`node-sqlite-core.zig`:** jsn's own SQL engine, to be replaced by SQLite.
- **`defaultCipherList` and `setEngine` in `node-crypto.zig`:** they give a fixed list and a fixed error, since there is no OpenSSL to ask.
- **`process.getBuiltinModule` in `node-globals-process.zig`:** its comment says it throws for a module the program doesn't hold, but a computed name now brings in every built-in module. Not confirmed.
- **Four departures that read as node's own behaviour:** two in `node-web-streams.zig` and one each in `node-net-core.zig` and `node-zip-core.zig`. The audit still has them open. Not confirmed.
- **The regular expression engine, `Intl` and `Temporal`:** jsn's own code for what V8 and ICU do. Whether the rule covers them is still to be decided, so this one may not be a fault. [remaining-work.md](docs/remaining-work.md#decisions-for-the-maintainer)
- **The `SQLTagStore` constructor in `node-sqlite.zig`:** noted as a departure without saying how it differs. Not confirmed.

### Files with functions of node's that are missing

Each count is of node's functions whose names the file doesn't have, out of all of them. Some may live in another file or belong to a missing part such as TLS, so none is confirmed as missing until it is checked.

- **`node-http2.zig`:** 108 of 118.
- **`node-buffer-binding.zig`:** 96 of 111.
- **`node-http2-stream.zig`:** 61 of 106.
- **`node-http2-server.zig`:** 58 of 81.
- **`node-util.zig`:** 50 of 70.
- **`node-async-hooks.zig`:** 41 of 45.
- **`node-webstorage.zig`:** 41 of 41.
- **`node-http2-session.zig`:** 32 of 81.
- **`node-net.zig`:** 32 of 47.
- **`node-ipc-channel.zig`:** 31 of 37.
- **`node-fs.zig`:** 26 of 121.
- **`node-child-process.zig`:** 24 of 37.
- **`node-compile-cache.zig`:** 23 of 25.
- **`node-crypto-ecdh.zig`:** 21 of 29.
- **`node-crypto-prime.zig`:** 20 of 27.
- **`node-package-json.zig`:** 19 of 36.
- **`node-assert.zig`:** 17 of 24. It is translated, but messages that inspect with `compact`, `sorted` or `getters` wait on `inspect.zig`.
- **`node-http2-util.zig`:** 15 of 34.
- **`node-ipc-serdes.zig`:** 14 of 17.
- **`node-dns.zig`:** 11 of 24.
- **`node-messaging.zig`:** no count, and `createWorkerStdio` and `lazyMessageEvent` are among them.
- **`node-module-hooks.zig`:** 11 of 12.
- **`node-zlib-stream.zig`:** 10 of 43.
- **`node-v8.zig`:** 8 of 38.
- **`node-worker-threads.zig`:** 8 of 15.
- **`node-http.zig`:** 7 of 16.
- **`node-dgram.zig`:** 6 of 31.
- **`node-primordials.zig`:** 4 of 5.
- **`node-worker.zig`:** 3 of 9.
- **`node-crypto-dh.zig`:** 2 of 13.
- **`node-crypto-argon2.zig`:** 2 of 5.

## Checks, comments and docs that are wrong

- **Asserts that check nothing:** 28 end in `or true`: 18 in `node-fs.zig`, 7 in `node-url-pattern.zig` and 3 in `node-url-parser.zig`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Layout comment in `linker.zig`:** gives the wrong order for what is in the text segment. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Comments in `parser.zig`:** they say the tree holds one item and that an import starts loading while the parser carries on, which is an older design. [front-end.md](docs/front-end.md#limits)
- **Comment in `node-dgram.zig`:** says jsn has no `node:cluster`, which it has. [node-dgram.zig](src/runtime/builtins/node-dgram.zig)
- **HANDOVER.md:** says `Error.prepareStackTrace` is never called, which was fixed on 28 December 2026. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **node-modules.md on `process`:** says `getgroups` gives one group, `setgroups` and `initgroups` are missing and a user name can't be looked up, but the code does all of these. [node-modules.md](docs/node-modules.md#the-process-global)
- **node-modules.md on `node:buffer`:** says `Blob`, `File` and `resolveObjectURL` are missing, but they are there. [node-modules.md](docs/node-modules.md)
- **module-formats.md:** says a syntax or link error in a file that only `require` or `import()` names fails the compile, but it now fails when the call runs. [module-formats.md](docs/module-formats.md#what-jsn-cannot-do)
- **language.md on recursion:** says endless recursion ends the program with `SIGSEGV`, but it throws a `RangeError`. [language.md](docs/language.md#meaning)
- **language.md and builtin-internals.md on locales:** they say `Number.prototype.toLocaleString` ignores its options and `localeCompare` compares by code unit, but both go through `Intl`. [language.md](docs/language.md#meaning), [builtin-internals.md](docs/builtin-internals.md)
- **scope.md and zlib.md:** they say zstd's `nbWorkers` is refused, but the code accepts it. [zlib.md](docs/zlib.md#what-differs-from-node)
- **dns.md:** says search domains are not added to a short name, but `dns.lookup` on Linux adds them. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **perf-hooks.md:** says `fetch` marks no resource timing, but the code does. [perf-hooks.md](docs/perf-hooks.md#where-it-departs-from-node)

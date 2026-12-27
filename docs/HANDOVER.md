# Handover

This file is for the next agent who picks up jsn's work toward 100% completion. It is updated in the same commit as every batch, so read it first and trust the repository over anything older.

## Where things stand

As of 22 December 2026:

- **Tree shaking, 27 December 2026:** the linker keeps only the runtime nodes a program reaches. `build.zig` makes a runtime package per processor (`src/pack-runtime.zig`, format in `src/lib/runtime-pack.zig`), `link_program` shakes it (`src/lib/runtime-shake.zig`) and writes the kept runs as patched parts, each Node.js module has its own runtime function, and `jsn --runtime-parts` lists the parts and why each is there. Hello world fell from 14.4 MB to 16.2 MB to 3.3 MB to 3.7 MB. [tree-shaking.md](tree-shaking.md) has the details and the stages left: startup still creates every ECMAScript built-in, which is most of what is left.
- **Pushed earlier:** d3eab87, which added the what-changed pre-commit hook; 56d205b, which turned it off and added the bans on skipping tests; d6c6da0, batch 1, described below; 4274de4, which brought AGENTS.md in step with CLAUDE.md (the maintainer's 8b088a4 asks for the two files to be changed together); c083b04, which made CI green on all 17 jobs; 65144eb, batch 2, described below; and d51023a, batch 3, described below, whose CI run was green on all 17 jobs.
- **The pre-commit hook is on again,** at the maintainer's word on 21 December 2026. `.githooks/pre-commit` runs `scripts/run-changed.sh`, which runs every build and test target whose files changed since it last passed, as [what-changed.md](what-changed.md) explains. `mise.toml` pins what-changed 0.0.8, the first release with builds for Linux and Windows on ARM, so CI's aarch64 Linux jobs can install it, which 0.0.6 could not. Set it up in each clone with `mise install` and `scripts/install-hooks.sh`. The hook runs only what changed, so still run every test in full before a push, as CLAUDE.md says. Since 23 December 2026 `run-changed.sh` runs the targets in parallel and fails fast, as what-changed's AI quick reference and the maintainer expect; before, it ran them one after another, which made a full run take about 75 minutes.
- **Batch 4,** of about 100 items, is 1746e24, and 9b89000 made node:net run ticks after each socket callback as node does; CI on 9b89000 was green on all 17 jobs, the two aarch64 macOS jobs after a re-run, since GitHub had no runner for them the first time.
- **Batch 5,** of 200 items at the maintainer's word, is fe28bf7: non-strict mode for CommonJS modules, described below. Its CI run was green on all 25 jobs, the aarch64 macOS smoke job after six re-runs: the first failed on the http2 ordering race below, and GitHub found no Apple silicon runner for four of the re-runs.
- **Batch 6,** the start of a batch of 500 at the maintainer's word, is 1194fe3, described below: 59 more JavaScript conformance tests and 51 more TypeScript checks, with no loss. Only about 430 items fail in all now, and most of the rest wait on the maintainer's calls or on large work (see the next steps), so this part was pushed once batch 5's CI had passed.
- **Batch 7,** the second part of the batch of 500, is f92a8c6, described below. Its CI failed on Windows, where the new computed `import()` code named a missing module with slashes and read a leading slash for a file, and on Apple silicon macOS, where the http2 example compared an order node on macOS gives either way; 1fedda7, 25a4ac8 and 97394f2 fixed those, and their CI was green on every job but the aarch64 macOS smoke job, which GitHub had no runner for. Batch 6 is 1194fe3, whose CI run was green on all 26 jobs.
- **Batch 8,** the third part, is 3797af2: node:crypto's Diffie-Hellman, described below.
- **Leak checks,** at the maintainer's word on 23 December 2026, are 3a2bd32, described below: every unit test now runs on Zig's debug allocator, the runtime's and the compiler workers' own memory included, and every leak this found is fixed. Its CI passed every job that ran; GitHub found no runner for the two aarch64 macOS jobs, which were re-run.
- **Batch 9,** pushed when the leaks were fixed, is node:crypto's ECDH and the parallel hook runner, described below, with the release build overlapping the other hook targets and two rules the maintainer gave on 23 December 2026, now in CLAUDE.md: use the Zig standard library or an unmodified third-party library compatible with node, or else port the original code faithfully, never code written to match; and ship one self-contained binary.
- **CI on Apple silicon macOS:** since the leak checks (3a2bd32) the aarch64 macOS unit tests crashed in the Array.fromAsync test and then hung printing the crash. Zig's stack unwinder on Darwin read the zero frame pointer below a coroutine's first frame and overflowed when the debug allocator took a stack trace on a coroutine. `start_trampoline` in `coroutine.zig` now enters the entry function with a return address of 0, which ends every unwinder there, and `coroutine.test.zig` takes a stack trace on a coroutine. `scripts/test-unit.sh` now prints each test as it runs, which is how the crash was found.
- **The faithful-port audit,** at the maintainer's word on 23 December 2026, is under way: [faithful-port-audit.md](faithful-port-audit.md) is the checklist of every place found so far that is not a faithful port of its upstream source, with the file and function each has to match. Tick each item in the commit that re-translates it. EventTarget is done: `node-event-target.zig` is now node's `lib/internal/event_target.js` translated function by function, with `NodeEventTarget` moved there from `node-messaging.zig`, and node:events takes `isEventTarget`, `kEvents` and `kResistStopPropagation` from it through `register_event_target`, as [event-target.md](event-target.md) explains. AbortController is done too: `node-abort.zig` is `abort_controller.js` translated, with `node:util` taking `aborted` and the transferable helpers from it, and the runtime's errors follow `Error.stackTraceLimit` as V8's do, as [abort.md](abort.md) explains. Since 24 December 2026, at the maintainer's word, the audit goes in batches of 10 items, each ticked in the list as it lands, and a batch is pushed only once CI on main is green. The first batch is AbortController and nine of node:events' functions (emit with `kEmitting`, `_addListener`, `_onceWrap`, `arrayClone`, `cloneEventListenerArray`, `ensureMutableListenerArray`, `getUnhandledErrorException`, `enhanceStackTrace` and `_getMaxListeners`), with `removeListener` brought into line as the copies need, as [events.md](events.md) explains. The second batch finishes node:events: `node-events.zig` is now the whole of `lib/events.js` translated, its statics in node's order, `on` rebuilt on the new node:internal/fixed_queue (`node-internal-fixed-queue.zig`, `lib/internal/fixed_queue.js`), `once`, `addAbortListener` from `internal/events/abort_listener.js` and `EventEmitterAsyncResource` made lazily, with `register_event_target` now handing over the event-target module's whole state, as [events.md](events.md) explains. It also moves undici's ErrorEvent, MessageEvent and CloseEvent into `node-undici-websocket-events.zig`, translated from undici's `lib/web/websocket/events.js` with `createFastMessageEvent`, which node-messaging now uses as io.js's `lazyMessageEvent` does, and translates DOMException from `per_context/domexception.js`; `node-internal-webidl.zig` gained node's `convertToInt`, which `performance.setResourceTimingBufferSize` uses. The audit list gained three items found on the way: V8's messages for a failed strict write or delete in `exports.zig`, a timer's start time, which node reads afresh with `uv_update_time`, and DOMException's clone methods, which wait on node-clone. The third batch, on 26 December 2026, gives V8's messages for a failed strict write or delete (`throw_read_only_assignment` and `throw_delete_failure` in `errors.zig`, as [strict-mode.md](strict-mode.md) explains); starts each timer at the clock's time when it is set, as `getLibuvNow` does, with a test clock in `platform.zig` for the event-loop tests ([async.md](async.md)); checks node-uv-errors against libuv's headers, fixing ENODATA's Windows code, and node-zlib-constants against `DefineZlibConstants`; puts util.types' checks in node's order with node's attributes for `isKeyObject` and `isCryptoKey`; makes node:process's named exports the process's own keys, so `import { on } from "node:process"` fails to link as in node; and ports libuv's `uv_get_constrained_memory`, `uv_get_available_memory`, `uv_get_free_memory` and `uv_get_total_memory` into the platform layer, with macOS now importing `host_statistics` in place of `host_statistics64`, and `getrlimit` and `sysconf` ([node-modules.md](node-modules.md#the-process-global)). It found one item, `isKeyObject` and `isCryptoKey` reading a brand node:crypto sets, now listed under node:crypto. The fourth batch translates node:internal/process/warning (`node-warnings.zig`, `lib/internal/process/warning.js`), which is now `process.emitWarning` and the process's own 'warning' listener, added unless `NODE_NO_WARNINGS` is `1`; brings `util.deprecate`'s emitter, webstorage and promisify onto `process.emitWarning`; translates node:internal/process/finalization (`node-process-finalization.zig`), so `process.finalization` holds objects weakly and calls back with the object and the event through `exit` and `beforeExit` listeners; gives navigator locks node's four `publishLockRequest*` functions; and checks node:mime's `isHTTPWhitespace` and node:os's `getCheckedFunction`, as [node-modules.md](node-modules.md) explains. The fifth batch translates TextEncoder and TextDecoder: node:internal/encoding is now `lib/internal/encoding.js` translated (`node-encoding.zig`), with node:internal/encoding/single-byte and node:internal/encoding/util as two new modules, the encoding binding's `encodeInto`, `encodeUtf8String` and `decodeUTF8` in `node-encoding-binding.zig`, and the ICU binding's converters in `node-i18n.zig`, ported from ICU for UTF-16BE and UTF-16LE. TextDecoder now reads the 27 legacy single-byte encodings, x-user-defined and UTF-16BE as node does. `atob` and `btoa` moved to node:buffer and its binding (`node-buffer-base64.zig`), as node has them, and node:internal/globals/buffer defines their globals; node:internal/globals/encoding now only defines TextEncoder and TextDecoder from node:internal/encoding, which web streams and fetch import. On the way, `buf.latin1Slice()` and the other slices with no end read the whole buffer, as node's do, node:internal/errors exports `kValidateObjectAllowObjectsAndNull`, and node:util takes TextDecoder and TextEncoder from node:internal/encoding, as util.js does, as [encoding.md](encoding.md) explains. It found one item, porting simdutf's base64 for `_atob` and `_btoa`. The next batch takes the next ten unticked items: internal/errors from errors.js is large, so it may be a batch of its own. `dispatchBufferFull` in node-performance waits on node-perf-hooks' re-translation, since jsn keeps one entry buffer where node keeps one for each entry type.
- **Values native code keeps in system memory,** found on 26 December 2026 while checking the fifth audit batch: its conformance run crashed in `built-ins/RegExp/character-class-escape-non-whitespace.js`, though only when the compiled program's path was 97 to 104 characters long. `RegExp.prototype[Symbol.replace]` kept its matches in a `std.ArrayList` in system memory, which the collector does not scan, so a collection between two matches could free one, and only a stale copy left on the native stack had kept the test passing. Native functions now register such lists and slices as roots for as long as they run, with `runtime_state.root_values` and `unroot_values`, which `mark_roots` scans, as [garbage-collection.md](garbage-collection.md#two-kinds-of-memory) explains. Every list or slice of values in system memory was checked, and the 30 that were held across an allocation are now roots: replace's matches, captures and replacer arguments, inspect's `seen` and `circular`, JSON.stringify's stack, console.table's keys and properties, the zip archives' entries and holders in node:zlib, http2's headers and origins, node:net's emit arguments, poll owners and normalized arguments, node:events' and async_hooks' spread arguments, the arguments node:process applies a callback to, node:errors' message templates, node:assert's message arguments and own keys, node:sqlite's callback arguments, node:util's debug arguments, v8's `queryObjects` matches and its heap snapshot's values. The two in `string.zig`'s rope flattening allocate nothing while they hold values, and v8 serdes' Map and Set copy is kept in an array too, so they stay as they were.
- **The audit batch of 27 December 2026,** wrapped up at the maintainer's word with the items that were complete: node:zlib's module.exports, classes and convenience methods re-translated from zlib.js over the unmodified zlib, zstd and brotli libraries; node:internal/errors re-translated from errors.js and validators.js with every one of node's 318 codes (`node-errors-codes.zig`, `node-errors-messages.zig`), so a coded error has node's own properties in node's order, the `constructor` getter, `[kIsNodeError]`, the `HideStackFramesError` variants and the `Name [CODE]: message` stack header (`stack_header_text` in `src/runtime/errors.zig`), and other modules make coded errors with `node_errors.make_code` and `throw_code`; node:assert and node:internal/util/diff re-translated; node:internal/histogram on HdrHistogram_c 0.12.0 and node:perf_hooks re-translated. [faithful-port-audit.md](faithful-port-audit.md) has the counts at its top and, for each open item that was worked on, what is still missing. Every difference from node now needs the maintainer's acceptance first, with the reason (CLAUDE.md). Tree shaking is called off.
- **The next audit items:** the modules that still make coded errors themselves move onto `node_errors.make_code` as each is re-translated; the URL modules (node-url, node-url-parser on ada, node-url-pattern) were re-translated in a separate worktree but left out of the batch until their URLPattern probe matches node; zstd's `ZSTD_MULTITHREAD` with real threads for nbWorkers comes last.
- **jsn is one self-contained file,** since 27 December 2026: both runtime images are built into the compiler (`src/runtime-libraries.zig`, `add_runtime_libraries` in `build.zig`), so `zig-out/bin/jsn` copied alone into any folder compiles for every target. Before, the compiler read its runtime from a `lib` folder beside its own, and a copy of jsn alone stopped with "Cannot read the runtime library". `scripts/test-self-contained-compiler.sh` is the smoke test, and the audit batch waits until this is on main with CI green. The linker lets go of each page of the built-in image once it has read it (`release_read_bytes` in `src/lib/executable.zig`), so a compile's peak memory does not grow by the image; on macOS neither `madvise(MADV_DONTNEED)` nor `msync(MS_INVALIDATE)` lowered the resident size in CI, so there the linker reads the image through `mach_vm_read` into a buffer (`copy_built_in` in `src/lib/executable.zig`) and never maps its pages in place.
- **Dropped at the maintainer's word on 23 December 2026, to pick up later:** the move to OpenSSL, the rest of node:crypto, TLS, node:inspector, and, at 19:25 UTC, recording call frames in compiled code and the v8 profiler's 6 items. See [Dropped, to pick up later](#dropped-to-pick-up-later). `process.report.writeReport` and WebSocket (2 items) are done, so every item not dropped, banned or left out passes but the one known gap below.
- **TypeScript checks,** at the maintainer's word on 23 December 2026, are d3542af, described below: 2271 of 2272 TypeScript checks pass, up from 2256, pushed and counted so by CI's checklist. The one left, `es2020IntlAPIs`, needs locale data for German, Spanish, Chinese and Indonesian, which [scope.md](scope.md) lists as skipped on purpose; see [The TypeScript checks](#the-typescript-checks).
- **Bun's standard library is a goal too,** at the maintainer's word on 27 December 2026: all of it but dynamic code, deprecated features and what CLAUDE.md bans. The checklist is [check-compat-bun.sh](../scripts/check-compat-bun.md), about 1,460 checks against Bun 1.4.5, and `check-completion.sh` counts it, so the completion percentage fell when it was added. None of the API is built yet. [bun.md](bun.md) lists what is in and out, the open questions and where to start.
- **The one known gap:** the JavaScript conformance test `built-ins/Function/prototype/toString/method-computed-property-name.js` fails and stays failing. It uses a method's source text as a property key, so it passes only if a compiled program carries its functions' source text, which CLAUDE.md's ban on embedded JavaScript code rules out. It is neither skipped nor filtered.
- **With batch 7:** ESM 933 of 933, Stdlib 909 of 909, Node 1557 of 1685, TypeScript 2256 of 2272 and JavaScript conformance 45132 of 45133, now that the import() tests that need a module compiled at run time count as banned and the legacy features' tests are left out.
- **Completion with batch 6:** 99.1% (50567 of 51001 checks), up from 98.9% (50457 of 51005) with batch 5. Two checks left the count as banned: `process.dlopen`, which loads a native library, is FFI, and three conformance tests that call the Function constructor through a `_FIXTURE` module they import.

| Checklist | Passed |
| --- | --- |
| ESM | 933 of 933 |
| Stdlib | 909 of 909 |
| Node | 1551 of 1685 |
| JavaScript conformance | 44918 of 45202 |
| TypeScript | 2256 of 2272 |

### The TypeScript checks

Fifteen of the sixteen TypeScript checks that failed now pass, with no loss: the TypeScript checklist gives 2271 of 2272, pushed in d3542af, and CI's run gives the same. Each fix matches what tsc's `transpileModule` emits, and where node and tsc differ, what node does wins. What changed, all in the TypeScript front end:

- **Import aliases and imports nothing reads (5 checks):** the new `ts-parse-elision.zig` resolves each reference the parser reads to the innermost declaration of its name and leaves out an import alias nothing reads as a value, as tsc does; an import none of whose bindings is read as a value is left out only when its module does not exist (`__compile_erase_missing_imports` in `compiler.zig`), since node loads an existing one for its side effects. [language.md](language.md) explains it.
- **A call as an assignment target (2 checks):** the TypeScript parser reads `f() = 1`, `f()++` and `for (f() in o)` as tsc's parser does, and the lowering runs the call and throws V8's ReferenceError (`lower_call_target` in `lower-references.zig`). The JavaScript parser keeps refusing it, since ECMA-262 allows it only in Annex B.
- **Decorated class expressions (1 check):** `const C = @d class {}` and `using U = @d class {}` are built in an arrow function, as [typescript-decorators.md](typescript-decorators.md#decorated-class-expressions) explains.
- **Smaller parser fixes (7 checks):** a number as an enum member's name, a reserved word as a type's name, an initializer in a signature's parameter, a TypeScript declaration as the body of a statement, a function overload signature counting as code in a namespace, an exported variable or alias in a namespace declaring no local name, and a namespace's name read again after its body, which can move the tree's strings.
- **Left:** `es2020IntlAPIs` formats dates and numbers for `de-DE`, relative times for `es`, region names for `zh-Hant` and asks `supportedLocalesOf` about `id` and `ban`. jsn has locale data for English only, a choice [scope.md](scope.md) records under "Skipped on purpose". Passing it means adding locale data generated from ICU, as `scripts/gen-intl-*.mjs` generate English's, for those services.
- **A flaky unit test:** `event-loop.test.zig`'s "the loop records its start and counts timer waits as idle" can fail when the machine is loaded, as it was once under the hook's parallel targets; it passes alone.

### WebSocket and zlib streams that give output on each flush

- **undici's WebSocket (2 Node items, Globals and node:http):** `node-websocket.zig` (websocket.js, constants.js, util.js), `node-websocket-connection.zig` (connection.js) and `node-websocket-receiver.zig` (receiver.js, sender.js, frame.js, permessage-deflate.js), translated from undici 8.14.1 as node v26.15.0 bundles it. [fetch.md](fetch.md#websocket) explains it. `node-websocket.test.zig` runs a WebSocket against a `node:http` server that answers the upgrade and sends every kind of frame, a compressed one included, and the log matches node's line for line.
- **node:http's WebSocket** is the same class, through a getter as node's `http.js` has it: node:internal/globals/fetch stores it in node:http's state and named export (`set_dependency_export` in `node-modules.zig`), and node:http's `global_modules` mask makes the compiler add node:internal/globals/fetch to every program that imports node:http.
- **node:zlib's seven zlib modes are node's own code now:** zlib 1.3.1 is an unmodified dependency in `build.zig.zon`, built with `Z_SOLO` into each runtime image (`link_zlib` in `build.zig`). `node-zlib-binding.zig` ports node_zlib.cc's ZlibContext and CompressionStream, and `node-zlib-stream.zig` translates lib/zlib.js's ZlibBase, Zlib, the seven classes and createConvenienceMethod (zlibBuffer, zlibBufferSync, zlibBufferSyncWithDefaults). Output comes on every flush, `finishFlush` and every other option act as node's, and errors carry zlib's own messages. [zlib.md](zlib.md) explains it. Brotli and zstd keep the earlier gathering streams.
- **Brought into line with node on the way:** node:stream's Transform runs `_final` through its prefinish hook, as node's does, and a zero-length write reaches `_write`, as node's writeOrBuffer has no special case; the old zlib tests now expect node's bytes and errors (gzip's extra flags, an 8-bit window taken as 9, `Z_BUF_ERROR` for a truncated stream, the `{ buffer, engine }` info result, `deflate(42, cb)` throwing).

### Batch 9: ECDH and the parallel hook runner

- **node:crypto's ECDH (8 Node items):** `createECDH`, the `ECDH` class and `ECDH.convertKey`, in the new `node-crypto-ecdh.zig` (node's `diffiehellman.js` and `crypto_ec.cc`) over `node-crypto-ec.zig`, jsn's own elliptic curve arithmetic for all 82 curves `getCurves` lists, prime and binary, and `node-crypto-ec-curves.zig`, which `scripts/generate-ec-curves.py` writes from OpenSSL 3.5.10's source. [crypto.md](crypto.md#ecdh) explains it. Keys, every encoding and a secret match node on every curve (`node-crypto-ec.test.zig`), and `examples/node/crypto/ecdh.js` matches node line for line.
- **Left out as deprecated:** `ecdh.setPublicKey` (DEP0031), listed in [scope.md](scope.md).
- **A call made without asking:** the curve arithmetic is jsn's own, with a constant-step ladder, not OpenSSL's hardened code; [security.md](security.md#ecdhs-curve-arithmetic-is-not-hardened-like-openssls) records where it falls short, so the maintainer can overrule it.
- **Brought into line with node:** `DiffieHellman` and `DiffieHellmanGroup` now make a new object only when `this` is not one of theirs, as node's `instanceof` checks do, instead of whenever they are called without `new`; `getCurves` reads its names from the curve table.
- **The hook runner runs in parallel and fails fast** (`scripts/run-changed.sh`, [run-changed.md](../scripts/run-changed.md)): shared builds and tools first, then every target side by side, unit tests and coverage in one lane, the performance tests alone at the end.
- **Next in node:crypto:** KeyObject's asymmetric keys (EC keys can reuse `node-crypto-ec.zig`), sign and verify, RSA and X.509.

### Leak checks: every unit test on the debug allocator

The maintainer's rule: every test uses the debug allocator and every leak is fixed. [testing.md](testing.md#every-test-is-checked-for-leaks) explains how the checks work. What changed:

- **The runtime's memory** goes through `std.testing.allocator` in test builds (`system_memory.check_with_debug_allocator`). Before, about 180 runtime test files ran on the runtime's own allocator and every test threw its count of leaked blocks away.
- **The compiler's workers** pass every block to `std.testing.allocator` in test builds, and the test of `frees_modules` off frees what `compile` leaves through the new `KeptModules`. The compiler tests read the runtime library in each test and free it, and the Intl and platform tests use no arena or page allocator.
- **Native resources** (`native-resource.zig`, [garbage-collection.md](garbage-collection.md#native-resources)): the collector now frees memory a built-in keeps outside the heap for an object when it frees the object, and the runtime frees every one still live when it ends. Crypto's hash, HMAC and cipher state (the cipher's buffers were never freed), SQLite's databases, statements and sessions, both HTTP/1 parsers, HTTP/2's sessions and streams (whose FinalizationRegistry never ran at shutdown) and a running `GCProfiler` moved onto them.
- **Messages being built:** every error message a runtime function builds is now freed with `defer` by the function that declared it (about 245 places), so a call that throws halfway through leaks nothing; `throw_built`, `message_value`, webidl's `exception` and `throw_coded_type_error` no longer free the caller's message.
- **Other leaks fixed:** `node:test`'s string helpers returned a list's items without its capacity, package.json lookup dropped a subpath, fs and zlib checks of a view leaked the copy they made, cipher update and final freed a shorter slice than they allocated, SQLite freed a key list it did not own, zlib's archive entries leaked on a bad entry, fs leaked an option's name in its error, and the `in` operator, v8's serializer and the console tests leaked their texts.

### Batch 8: Diffie-Hellman

- **node:crypto's Diffie-Hellman (13 Node items):** `createDiffieHellman`, `createDiffieHellmanGroup`, `getDiffieHellman` and the `DiffieHellman` and `DiffieHellmanGroup` classes with their eight methods, in the new `node-crypto-dh.zig`, translated from node's `diffiehellman.js`, `crypto_dh.cc`, ncrypto's `DHPointer` and the OpenSSL 3.5 code they call. [crypto.md](crypto.md#diffie-hellman) explains it. Every case checked gives node's output, `util.inspect` included, and `examples/node/crypto/diffie-hellman.js` checks it in the smoke tests.
- **Left out as deprecated:** the groups `modp1`, `modp2` and `modp5`, which node's documentation calls deprecated; [scope.md](scope.md) lists them.
- **OpenSSL's error queue:** node reports the oldest error on OpenSSL's queue, so an error a failed `createDiffieHellman(100)` leaves there is what the next OpenSSL error reports. The module keeps a copy of the queue for its Diffie-Hellman errors. Other node:crypto errors may need the same once they come from OpenSSL.
- **Old tests changed:** `node-crypto.test.zig` no longer lists the Diffie-Hellman functions and classes among the ones that throw ERR_NOT_IMPLEMENTED.
- **Next in node:crypto:** ECDH needs elliptic curve arithmetic for all 82 curves `getCurves` lists, the binary field ones included; the curve parameters are in OpenSSL's `crypto/ec/ec_curve.c`. Then KeyObject's asymmetric keys, sign and verify, RSA and X.509.

### Batch 7: the `with` statement, module loading fixes, primes and Argon2

The second part of the batch of 500. Three calls were made here without asking, as the maintainer asked; each is recorded in [scope.md](scope.md) and the docs named below, so the maintainer can overrule it:

- **The `with` statement is in.** Node runs it in non-strict code, and ECMA-262 does not call it legacy (it is in the main grammar, not Annex B), so it falls under "whatever works in node". [strict-mode.md](strict-mode.md#the-with-statement) explains it.
- **`Function.prototype.caller` and legacy octal numbers are left out as legacy.** `caller` is V8's, kept only in TC39's legacy reflection proposal; legacy octal numbers and escapes are ECMA-262's Legacy… productions. Their Test262 tests are left out as legacy, listed in [scope.md](scope.md#left-out-because-they-are-legacy).
- **A computed `import()` of a module jsn did not compile is banned.** It would need the module compiled while the program runs. jsn gives node's ERR_MODULE_NOT_FOUND when nothing is there, and an `EvalError` when a file node would load is there; the conformance check leaves out the tests that fail with that `EvalError`. [front-end.md](front-end.md) explains it.

What changed:

- **`with` (238 conformance tests in a targeted run):** both parsers read it in non-strict code and refuse it in strict mode code; `analyse_with` in `scope-analysis.zig` marks the names a `with` body looks up; `lower_with_lookup` in `lower-references.zig` and the `jsn_with_*` exports in `exports.zig` look a name up on the object first, minding `Symbol.unscopables`.
- **Module loading (9 conformance tests):** a JSON module that is not JSON fails to load, as JSON.parse refuses it, and a `"__proto__"` key in one is an own property (`json_text_error` and `json_module_bracket_proto_keys` in `compiler.zig`); `import()` evaluates its module in a job after the call (`__dynamic_import_start` in `module-records.zig`); a module with top-level await that rejects rejects its own promise before its parents'.
- **Computed `import()`:** `find_unloadable`, `reject_unloadable` and `reject_unloadable_source` in `exports-elements.zig`; `examples/modules/dynamic-import-errors/computed-specifiers.js` checks the errors against node.
- **node:crypto primes and Argon2 (6 Node items):** `checkPrime`, `checkPrimeSync`, `generatePrime`, `generatePrimeSync`, `argon2` and `argon2Sync`, translated from node's `random.js` and `argon2.js`, over the new `node-crypto-bignum.zig`. [crypto.md](crypto.md#primes-and-argon2) explains them.
- **Old tests changed:** `node-crypto.test.zig` no longer lists those six functions among the ones that throw ERR_NOT_IMPLEMENTED; the parser tests' line "jsn does not support the with statement yet" became a test that non-strict code reads a `with` statement and strict mode code refuses one. Many helpers in `node-crypto.test.zig` became `pub` so the new crypto test files can use them.
- **Left:** `built-ins/Function/prototype/toString/method-computed-property-name.js` needs a method's source text, which jsn does not embed, as CLAUDE.md requires.

### Batch 6: the rest of non-strict mode, and TypeScript syntax

Each item counted is a check that failed on fe28bf7 and passes now, and no check that passed fails: a run of the whole conformance checklist gave 59 gains and no losses against fe28bf7's.

- **Mapped arguments objects (25 tests):** a non-strict function with a simple parameter list gets an arguments object whose indexes alias its parameters, as ECMAScript's CreateMappedArgumentsObject and node do. Code: `src/runtime/arguments-object.zig` (`ArgumentsObject` in `object-layout.zig`, `jsn_arguments_create_mapped`), `emit_mapped_arguments` in `lower-functions.zig` and `capture_mapped_parameters` in `scope-analysis.zig`. [strict-mode.md](strict-mode.md) explains it.
- **Duplicate parameter names, `await` as a name and how `arguments` binds (about 20 tests):** both parsers take `function f(a, a)` in non-strict code with a simple parameter list, and `await` as a name in a CommonJS module outside async functions and static blocks; `var arguments` and a parameter or function named `arguments` bind as node does (`declare_name` and `resolve_reference` in `scope-analysis.zig`); a function declaration that shares a parameter's name replaces it at the function's start (`is_function_declaration_binding` in `lower-statements.zig`); `super.x = v` in non-strict code fails quietly where strict code throws (`jsn_set_super_property_non_strict`).
- **`Function.prototype.toString` (9 tests):** every function, class or built-in gives `function name() { [native code] }`, the form ECMAScript allows when there is no source text, with the name only when it is an identifier or a bracketed symbol name; jsn embeds no source text, as CLAUDE.md requires. [builtin-internals.md](builtin-internals.md) explains it.
- **TypeScript (51 checks):** `import("m").T` types, `typeof import("m")`, `?.` in `implements` and interface `extends`, parameter modifiers outside constructors (erased, as TypeScript does), overloads of `export default function`, decorators after `export` or `export default`, template literal enum members, `let x!: T`, `export =`, `export import`, and a namespace whose body declares the namespace's own name, which gets a new parameter name such as `A_1`, as TypeScript's emit does (`__rename_namespace_object` in `ts-parse-namespaces.zig`). [language.md](language.md) and [typescript-decorators.md](typescript-decorators.md) explain them. `add_remembered_members` in `ts-parse-scopes.zig` now copies the owner's name before it adds strings to the tree, because adding them can move the tree's strings; the namespace rename added enough strings to show that bug in `examples/typescript/namespaces`.
- **Banned, not skipped:** `check-compat-node.sh` lists `process.dlopen` with the banned `node:ffi`, and `check-conformance.sh` counts a test as banned when a `_FIXTURE` module it imports calls the Function constructor, as it already did for the test's own code. [scope.md](scope.md), [check-compat-node.md](../scripts/check-compat-node.md) and [check-conformance.md](../scripts/check-conformance.md) say so.
- **Tests:** unit tests beside each change (`arguments-object.test.zig`, `scope-analysis.test.zig`, `lower-fixture.test.zig`, `parser.test.zig`, `ts-parser.test.zig`, `ts-parse-types.test.zig`, `ts-parse-namespaces.test.zig`, `ts-parse-scopes.test.zig`, `function.test.zig`, `exports-elements.test.zig`), and `examples/module-formats/non-strict` checks the behaviour against node. Old tests that expected the earlier errors changed: in `ts-parse-functions.test.zig` an overload of `export default function` parses, `(public a)` outside a constructor is erased, and in `ts-parse-decorators.test.zig` `@a export @b class C {}` fails where both decorator positions meet; `ts-parse-enums.test.zig` counts `` `a${b}` `` as a string member, as TypeScript does.

### Batch 5: non-strict mode for CommonJS modules

Each item counted is a JavaScript conformance test that failed on 9b89000 and passes now, and no test that passed fails. The maintainer named the mode: call it non-strict mode, ECMAScript's name, never "sloppy mode".

- **Non-strict mode (468 tests):** a CommonJS module's code is non-strict code unless it says "use strict", as node runs it. The parsers track strictness (`Context.is_strict`, `Parser.commonjs_body`), mark each function `is_non_strict`, and the lowering calls non-strict runtime functions where the modes differ: `this` in a plain call, an assignment to an undeclared name, failed writes and deletes, `delete` of a name, a function expression's own name and `arguments.callee`. [strict-mode.md](strict-mode.md) explains both modes, with what is not done yet: `with`, a mapped arguments object, duplicate parameter names and `await` as a name in a CommonJS module.
- **Tests:** `parser.test.zig` and `ts-parser.test.zig` check what each mode parses, `lower-references.test.zig` and `lower-context.test.zig` check the lowering, `exports.test.zig` and `exports-elements.test.zig` check the runtime functions, and `examples/module-formats/non-strict` checks the behaviour against node. One existing test changed its expectation: `function_info_blob lays out the record of runtime-abi.md` in `lower-context.test.zig` now passes the `is_strict` flag itself, because the record holds the flags it is given instead of always adding `is_strict`, so a non-strict function's record can leave it out.
- **A faster CI run:** at the maintainer's word on 22 December 2026, the Test Compiler workflow runs the JavaScript conformance checklist as eight jobs at once, `JavaScript conformance (x86_64-linux, share n of 8)`, each running every eighth test with `CONFORMANCE_SHARD`, and a `Project completion` job merges them with `check-conformance.sh --merge` and works out the completion. The merge writes the same checklist one run of every test does. [test-compiler.md](workflows/test-compiler.md) and [check-conformance.md](../scripts/check-conformance.md) explain it.

### Batch 4: import() attributes and ordering fixes

Each item counted is a JavaScript conformance test that failed on d51023a and passes now, and no test that passed fails, counted or not: a run of the whole checklist gave 44391, 96 more than 44295. The strict-mode failures are now nearly all gone; what is left is mostly non-strict mode (see the next items).

- **import() attributes (7 tests):** `import(specifier, options)` checks its second argument as V8 does, then node's `validateAttributes` runs the first time a module is loaded with a given `type`, as node's load cache does, with node's `ERR_IMPORT_ATTRIBUTE_*` errors. Code: `src/runtime/import-attributes.zig`, `dynamic_import_with` in `module-records.zig`. [import-attributes.md](import-attributes.md) explains it, with its departures. The example moved from `examples/skipped` to `examples/modules/dynamic-import-errors/import-attribute-errors.js`.
- **Iterator close after a generator's return (16 tests):** a destructuring pattern or `for-of` loop left by a generator's `return()` throws what the iterator's `return` throws, as IteratorClose does for a return completion (`jsn_iterator_close_completion`).
- **`using` in loop heads (20 tests):** `for (using x = ...; ;)`, `for (using x of ...)` and `for (await using x of ...)` parse in both parsers and dispose of their values at the loop's end or at each turn's end. [using-declarations.md](using-declarations.md) explains it, and `examples/language/block-scope/using-in-loops.js` checks it.
- **Property keys and base checks (about 45 tests):** a property access with a computed key checks the base for null or undefined before it converts the key, as V8 does, naming the key as V8 does when it can without running code. A compound assignment, an update or a logical assignment converts the key at the read and again at the write, as node does; the specification converts it once, so the 12 `topropertykey-once` tests and a few like them fail in jsn as in node, and are not counted. [code-generation.md](code-generation.md#calls-and-operators) explains it.
- **Map and WeakMap calls inside built-in modules (7 tests):** `call_map` and `call_weak_map` in `node-shared.zig` call the native methods directly, as node's primordials do, so a program that replaces `Map.prototype.set` no longer breaks them.
- **Smaller fixes (9 tests):** `super()` binds `this` before it runs field initializers (`jsn_initialize_fields`), and its message matches V8's; `(f) = function () {}` names no function; `(a?.b)()` keeps `a` as `this` (`__lower_callee_chain`); a namespace finds an export named like an array index; `import * as ns; export { ns }` resolves to the namespace it names, so two such re-exports through `export *` are not ambiguous; `for await` over a sync iterator takes the async-from-sync iterator's turns (`__step_sync_as_async` in `iteration.zig`); an async generator's `return value` awaits where the statement stands, and a bare `return` awaits nothing. [async.md](async.md), [front-end.md](front-end.md) and [code-generation.md](code-generation.md) explain them.
- **Tests:** each change has unit tests beside its code and an example checked against node: `examples/language/optional-chaining/parenthesized-calls.js`, `examples/language/class-semantics/super-call-order.js`, `examples/async/async-generator-edges/return-awaits.js`, `examples/async/async-iteration/sync-iterator-turns.js` and `examples/language/modules/namespace-reexports`. One existing test changed its expectation: `__compile_load_order and __compile_link_failures find the modules that cannot run` in `compiler.test.zig` now expects `node:internal/errors` in the load plan of a program that calls `import()`, because the runtime builds node's `ERR_IMPORT_ATTRIBUTE_*` errors from that module's error classes, as node's loader does, so the compiler loads it for every module that uses `import()` (`__compile_load_import_errors`); the plan's other modules and failures are as before.
- **Matching node over the specification:** at the maintainer's word on 22 December 2026, CLAUDE.md now says that whatever works in node, besides banned features, must work the same in jsn, and that commits are titled by what they change, never by a batch name. Two places where this batch first followed the specification now follow node: the key conversion above, and `for await` over a sync iterator, which closes the sync iterator when its `next` throws, gives no object, or a `done` or `value` getter throws, as V8 does. Known gaps: writing to or deleting from a module namespace object gives jsn's general message, not V8's "Cannot assign to property 'x' of [object Module]", and a static `import ... with { type: "json" }` is still not checked (see [import-attributes.md](import-attributes.md)).
- **Ticks and the close phase in node:net:** the poll hook runs the tick queue and the microtasks after each socket callback, and a destroyed socket emits 'close' in the event loop's close phase, newest first, as node and libuv do. This came from the macOS CI failure of `examples/node/http2/request.js`; [networking.md](networking.md) explains it.

### Batch 3: modules that cannot run, and source phase imports

Each item counted is a JavaScript conformance test that failed on 65144eb and passes now, and no test that passed fails: a run of the whole checklist gave 44295, 101 more than 44194.

- **Modules that cannot run (49 tests):** a module that only `import()` or `require` reaches, and that fails to load (a syntax error, a static import of a missing file) or to link (a missing, ambiguous or circular export), made the compile fail. Node rejects the `import()` when it runs, so jsn now does too. [front-end.md](front-end.md#modules-that-cannot-run) and [runtime-abi.md](runtime-abi.md#modules-that-cannot-run) explain it.
- **Source phase imports (52 tests):** `import source name from "m"` and `import.source("m")`, which node v26 parses and refuses for a JavaScript module with `ERR_SOURCE_PHASE_NOT_DEFINED`. [front-end.md](front-end.md#source-phase-imports) explains it.
- **TypeScript count on a small machine:** the TypeScript test `iteratorSpreadInArray5` spreads an endless iterator. Node ends it with a RangeError on a machine with enough memory, and fails it in CI, so a local run can count one more TypeScript check than CI. jsn runs out of time on it either way.

### Batch 2: generators bind their parameters at the call

A generator, async generator, generator method or async generator method evaluated its parameters at its first `next()`, because the runtime started its coroutine there. The specification's EvaluateGeneratorBody and EvaluateAsyncGeneratorBody bind the parameters first, so an error in a default or a destructuring pattern is thrown by the call, and the call reads the function's `prototype` after them. That one difference failed 829 JavaScript conformance tests, nearly all the `dstr` and `dflt-params` tests of generator and async generator methods, functions and expressions in `language/expressions` and `language/statements`.

- **Code:** `binds_parameters_at_call` in `lower-functions.zig` ends the prologue of such a function whose parameter list is not simple with a call of `jsn_generator_start`. `create_generator` in `generator.zig` starts the coroutine at the call for those functions, in the new `starting` state, and throws what the prologue throws; `generator_start` suspends at the end of the prologue; `__complete_unstarted` gives back the stack of one that gets `throw()` or `return()` first. A simple parameter list binds nothing anyone could see, so those generators still start nothing at the call. [async.md](async.md) explains it.
- **Tests:** `generator.test.zig` runs each case on a hand-made FunctionInfo, `lower-functions.test.zig` checks where the compiler puts the call, and `examples/language/generators/parameters-at-call.js` checks the behaviour against node.
- **No item was counted that does not behave like node:** the 829 are the conformance tests that failed on c083b04 and pass now, and no test that passed fails.

### Next steps, in order

1. Check that the CI run on the batch 6 commit is green on every job, the Apple silicon macOS jobs included; re-run a job GitHub found no runner for.
2. The maintainer has three calls to make, asked on 22 December 2026, before the largest groups left can be done or left out: whether to add the `with` statement (about 195 conformance tests; ECMA-262 does not call it legacy, MDN marks it deprecated), whether `Function.prototype.caller` and `arguments` on functions, a V8 extension (23 tests), are left out as legacy, and whether `import()` of a computed path that names a module the compiler never saw (about 50 tests) is left out, since it needs a module chosen at run time.
3. Go on with the batch of 500: node's `import()` timing (a new module evaluates a turn later, after the static graph, as node's loader does), crypto's `checkPrime` and `generatePrime`, then the node items below.

### Batch 1

fetch, the Request global and undici's dispatcher, translated from undici 8.14.1:

- **Code:** `node-fetch-index.zig`, `node-fetch-request.zig`, `node-fetch-sri.zig` and the `node-undici*.zig` files. These cover util, request, timers, connect, Client, the HTTP/1.1 client, Pool, Agent, compose, the legacy handler wrapper and the error classes. [fetch.md](fetch.md) explains them.
- **Node items now passing:** `fetch`, `Request`, "Behaviour: fetch, Response and Blob" and "Behaviour: an HTTP server and client".
- **Fixes to other modules, each faithful to node:**
  - streams: `'readable'` and `'data'` listener rules, end scheduling, and `finished` on web streams;
  - net: end of input;
  - timers: a timeout refreshed from its own callback fires again;
  - http: a set-cookie array goes out one line per value;
  - zlib: a stream's flush finishes in a later turn;
  - web streams: erroring a byte stream rejects its waiting reads.

## The rules for every batch

- **Size:** a batch is the number of checklist items the maintainer sets: 10 until 21 December 2026, then 100 from batch 2, 200 for batch 5 and 500 for batch 6. One fix that passes more checks than that still counts in full. Do one batch at a time; the next may start locally while one is in CI, but push none of it until that CI run has passed.
- **Before each commit:** run the full unit suite with `scripts/test-unit.sh tmp/unit-tests` and coverage with `CI=true scripts/test-coverage.sh tmp/coverage`, which must print `PASS: Coverage` (at least 90%).
- **Testing before a push:** the pre-commit hook runs the targets whose files changed at each commit; run every test in full as well before each push (the list is in CLAUDE.md, "Run every test before every push"). Never push with a test failing or not run.
- **Pushing:** work on main only, with no branches, no pull requests and a flat history. Run `git fetch origin main && git rebase origin/main`, then `git push origin HEAD:main`. Never merge, force-push or use git revert.
- **After pushing:** watch the CI run until every job is green, then update this file in the next batch's commit.
- **Commit messages** end with the `Co-Authored-By` line that the session's instructions give.
- **Workflows:** never change anything in `.github/workflows` without the maintainer's word. If a CI fix seems to need a workflow change, stop and ask instead. The maintainer asked for the split of the conformance job on 22 December 2026.
- **Making things pass:** fix the code, never the tests or the checks. No hacks, workarounds or faked results.
- **The method and the bans:** follow the method of working and every ban below.

## Method of working

Work through one batch at a time, in these steps. Do not skip or shorten any of them.

1. **Pick the batch.** Take the next failing items from the checklist results (`tmp/compat-node/results.tsv` and `tmp/compat-conformance/failures.txt` after a local run, or the list under "The next items" below), as many as the batch size. Look for causes many failures share: one fix can pass hundreds of conformance tests. Write them down in this file before starting.
2. **Read the source you are translating.** For a node module, that is node v26.15.0's own JavaScript in `lib/`, and for fetch and WebSocket it is undici 8.14.1. Where that code calls into C++ (`internalBinding`), read what the C++ does.
3. **Translate it faithfully into Zig**, as CLAUDE.md says:
   - Keep each function's branches, argument checks, conversions and defaults in the same order.
   - Use the same error classes, codes and messages, and emit the same events, warnings and callbacks in the same order.
   - Don't simplify, skip, reorder or approximate anything, don't write a module from the documentation, and don't silently ignore an option.
   - Where a rule in CLAUDE.md forces a departure, note it in a comment at that place and in the module's doc.
4. **Check the behaviour against real node:**
   - Write a small reference program that covers the items' normal cases, error cases and edge cases, and run it with node v26.15.0.
   - Compile the same program with `zig-out/bin/jsn prog.mjs out`, run `./out`, and compare the output line for line.
   - Fix jsn until the two outputs match, and never change the program to hide a difference.
   - A difference that comes from another module (streams, net, http, zlib and so on) is a bug in that module: fix it there, faithfully to node's source, with its own test.
5. **Write unit tests**, with the expected output taken from node's run:
   - Put them in the module's `*.test.zig`.
   - Import each new test file from its module with `test { _ = @import(...); }`.
   - Cover the new code well enough that the total stays at 90% or more.
6. **Document it.** Add the feature to `docs/`, explaining how it works, where the code is and what to know before changing it, and link it from [how-it-works.md](how-it-works.md) or [runtime.md](runtime.md). Diagrams are Mermaid.
7. **Run everything before committing.** While you work, you may test single files with `zig build test-file`. Before the commit you must run, in full:
   - the full unit suite: `scripts/test-unit.sh tmp/unit-tests`, which must print `PASS`;
   - coverage: `CI=true scripts/test-coverage.sh tmp/coverage`, which must print `PASS: Coverage`;
   - the smoke tests, the performance tests, the parser check, the compatibility checklists and conformance.
   A quick or partial run is never enough before a push.
8. **Update this file** with the new completion figures, what the batch did, the next items and any new known problems.
9. **Commit** through the pre-commit hook, which runs every target whose files changed and refuses the commit when one fails. Never use `--no-verify`. If a run failed, fix the code and run it again before committing.
10. **Push** with `git fetch origin main && git rebase origin/main`, then `git push origin HEAD:main`.
11. **Watch CI** until every job on every platform is green. If a job fails, fix the cause in a new commit, run every test again, and push again. Don't start the next batch until CI is green.

## What is banned

[CLAUDE.md](../CLAUDE.md) is the source for the rules on the code, and this list must stay in step with it. If the two ever differ, CLAUDE.md wins: fix this file.

From CLAUDE.md:

- **Dynamically compiled code:** no `eval`, no `Function` or `new Function` with code strings, and no `AsyncFunction`, `GeneratorFunction` or `AsyncGeneratorFunction` constructors. That also rules out any interpreter, JIT, run-time parser, writing machine code into memory, making memory executable, or importing functions for that. Each such call stays an error, and its compatibility checks are left out.
- **FFI:** no `node:ffi`, no `dlopen`, `dlsym` or `LoadLibrary` layer, no native call or callback trampolines, and no dynamically linked executables, not even as groundwork. `process.dlopen` falls under this.
- **Embedded JavaScript:** no JavaScript or TypeScript source text built into the compiler, the runtime or a compiled program. That means no `@embedFile` of `.js` or `.ts` files and no string literals holding source to parse. Everything is written in Zig or compiled ahead of time to native code.
- **Compiler code in a generated binary:** none. The runtime in `src/runtime/` must never import from `src/main.zig` or `src/lib/`.
- **Files beside the compiler:** none. `jsn` is one self-contained file with both runtime images built into it; it reads no library or data file at compile time, and `scripts/test-self-contained-compiler.sh` checks that a copy of it alone works.
- **Deprecated Node.js APIs:** anything Node.js v26 deprecates is left out (for example `node:punycode`, `module.parent` and `require.extensions`). Such items are listed in `docs/scope.md`.
- **Legacy features:** no new legacy or deprecated features of any language jsn compiles, such as Annex B additions, TypeScript's `experimentalDecorators`, parameter decorators and the `module` keyword for namespaces. Such items are listed in `docs/scope.md`.
- **Unfaithful translations:** a Node.js module is never written from the documentation, simplified or approximated.
- **Parsers out of step:** never change one of the two parsers without the other when the change fits both.
- **Undocumented features:** never add a feature without documenting it in `docs/`.
- **Skipping tests:** never skip a test to make a run pass. That rules out marking a test skipped or disabling it, filtering failures out of a checklist or a suite, and taking a test, a check or a hook target out of a run. Fix the code it tests. The direct-eval Test262 files are banned tests, not skipped ones, because direct eval itself is banned.
- **Pushing untested work:** never push before every test has run in full and passed. The pre-commit hook runs the targets whose files changed; never bypass it with `--no-verify`, and never capture a what-changed baseline by hand.

From the maintainer, for this project:

- **Workflows:** never change anything in `.github/workflows` without the maintainer's word. If a CI fix seems to need a workflow change, stop and ask.
- **Hacks:** no hacks, workarounds, faked results or tests changed to pass. Fix the code, never the tests or the checks.
- **Branches and history:** no branches and no pull requests. Push to main only, keep the history flat, and never merge, force-push or `git revert`.
- **Unready pushes:** never push code you know fails, and never leave finished work unpushed.
- **Batch size:** a batch is the size the maintainer sets (100 from batch 2, 200 for batch 5, 500 for batch 6). Never do more than one batch at a time. The next batch may start locally while one is in CI, at the maintainer's word on 22 December 2026, but nothing of it is pushed until that CI run has passed on every job.
- **Coverage:** never push without the full unit suite passing and coverage at 90% or more.
- **Questions:** don't stop to ask questions that can be settled from the repository, this file or CLAUDE.md. Decide and keep going.

## Setting up a clone

1. Run `mise install`, which installs Zig and what-changed, the tools `mise.toml` pins.
2. Install node v26.15.0 and put it on the PATH. The checklists and the conformance run compare against it.
3. Run `zig build`.
4. Run `scripts/install-hooks.sh` to turn on the pre-commit hook, which needs the what-changed that `mise install` put on the PATH. Its first commit in a clone runs every target, since none has passed there yet: about an hour and a half, since conformance alone takes about 25 minutes on four CPUs.

`scripts/check-completion.sh` runs the six checklists and prints the completion percentage with one command. The README points people to it, so keep it working when a checklist's script or arguments change.

Run every test before every push, as CLAUDE.md says.

## The parser check and the banned eval tests

The parser check, `scripts/check-test262-parser.sh`, used to fail on 527 Test262 files that call eval directly. Direct eval is banned in jsn, so those files are **banned tests**: the maintainer's ruling is that they are banned, not skipped. They don't break the ban on skipping tests.

- A file that must be accepted counts as a banned test only when jsn's one error is its exact message, `<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time`.
- Any other error, or a second line of output, still fails.
- So does an eval refusal in a file that must be rejected.
- The banned tests are listed in `banned.txt` in the result directory and counted in their own column.

[check-test262-parser.md](../scripts/check-test262-parser.md) explains it.

## How to work

- **Test one file while you work on it:** `zig build test-file -Dtest-file=<path>` or `-Dtest-files=a,b`, with `-Dtest-filter=<text>` for one test.
  - Under `zig build`, any output a test writes to stderr marks the step " w" even when every test passed.
  - `scripts/test-unit.sh` runs the binaries directly and is the real check.
- **Check a translation against node:** write a reference program and run it with node, then compile the same program with `zig-out/bin/jsn prog.mjs out` and run `./out`.
  - For undici internals, `require` the npm undici 8.14.1 package in node.
  - The dispatcher tests reach jsn's internal classes through the fetch module's state.
- **Every new `*.test.zig`** has to be imported from its module with `test { _ = @import(...); }`, or the runtime test binary and the coverage run never run it.
- **The coverage margin is thin**, at about 100 lines over 90%. Write tests for the new code in the same batch.
- **On loopback in containers,** listen on `127.0.0.1`. A bare `listen(0)` can fail there with EAFNOSUPPORT.

## The next items

The batch 1 handover listed these 10 Node items as next; batches 2 and 3 took conformance root causes first, so they are still open. They come from `tmp/compat-node/results.tsv`, with the checklist and item for each:

1. ~~Globals: `WebSocket`~~ (done)
2. ~~node:http: `WebSocket`~~ (done)
3. node:inspector: `import "node:inspector"`
4. node:inspector: `inspector.Session`
5. node:inspector: `session.connect`
6. node:inspector: `session.connectToMainThread`
7. node:inspector: `session.disconnect`
8. node:inspector: `session.post`
9. node:inspector: `inspector.close`
10. node:inspector: `inspector.open`

After the WebSocket and inspector items, the rest of the failing node items are:

- node:crypto's asymmetric keys (Sign, Verify, X509Certificate and key generation);
- node:tls, https and `http2.createSecureServer`, which need TLS;
- node:inspector's Network events;
- v8's profiler functions;

`process.dlopen` loads native addons, which is FFI, so it is listed with `node:ffi` as banned in `docs/scope.md`, and `check-compat-node.sh` leaves it out.

## Dropped, to pick up later

The maintainer dropped these on 23 December 2026, to be picked up later. Their checks stay in the checklists and still count as failures: none is filtered out or skipped, since CLAUDE.md bans that.

- **The move to OpenSSL.** Under the rule on libraries and faithful ports, node:crypto's code that was written to match OpenSSL rather than ported is to move onto OpenSSL 3.5.10, the release node v26.15.0 bundles, linked unmodified and statically into the runtime library. The code it would replace: `node-crypto-ec.zig` and `node-crypto-ec-curves.zig` (ECDH's curve arithmetic), `node-crypto-bignum.zig` (the prime test and generator under `node-crypto-prime.zig` and `node-crypto-dh.zig`), the Diffie-Hellman maths in `node-crypto-dh.zig`, and the parts of `node-crypto-core.zig` written by hand: RIPEMD-160, AES-192 and the AES modes (GCM, CCM, OCB and the rest). The unfinished work is saved in the project folder, in `.task-notes/cmsg_015KDsEXoY1oTK2v4sFxAyRYFCMpq2GRXwvXFTWiCb7rFF/openssl-dropped/`: `tracked-changes.patch` (build.zig, build.zig.zon, runtime.zig), `untracked-files.tar.gz` (the new files) and the three changed files whole. It holds `scripts/generate-openssl-config.py`, which runs OpenSSL's Configure with node's options (`no-tests no-shared no-afalgeng enable-ssl-trace`) and the freestanding ones and writes the generated headers and the list of 1,036 C files per configuration; build.zig's `link_openssl`, which built all of OpenSSL into both runtime images; and a C library for the freestanding image (`src/runtime/libc.zig`, `src/runtime/libc/`) made of Zig's own libc and musl's sources unmodified, with musl's system calls answered through the platform layer. When it stopped, the image link still lacked six symbols (`__fsmu8`, `__mmap`, `__munmap`, `__month_to_secs`, `__year_to_secs`, `sysconf`), all musl files to add, and the unit tests did not link OpenSSL yet. The tarball also holds faithful ports of OpenSSL's error queue (err.c), ASN.1 decoder (tasn_dec.c), PEM reader (pem_lib.c) and a BIO, checked against OpenSSL built locally, which linking OpenSSL makes unneeded.
- **The rest of node:crypto:** KeyObject's asymmetric keys, `createPublicKey`, `createPrivateKey`, `generateKeyPair`, `sign`, `verify`, `Sign`, `Verify`, `publicEncrypt`, `privateDecrypt` and the other two, `diffieHellman()`, `X509Certificate`, `Certificate`, `createMac`, `parsePKCS12`, `encapsulate` and `decapsulate`.
- **TLS:** node:tls, https and `http2.createSecureServer`.
- **node:inspector:** its 20 items.
- **Call frames in compiled code,** dropped at the maintainer's word on 23 December 2026 ("Can recording and profile stuff is stuck off"): recording a call frame for each call in compiled code, as V8's stack frames hold them, which would also give `Error.stack` its function names and places in place of `at <anonymous>`.
- **The v8 profiler's 6 items,** dropped at the same word: the CPU and heap profiler functions of `node:v8`, which need those call frames.
- **node:sqlite:** its engine, `node-sqlite-core.zig`, is written by hand too, so under the same rule it is to move onto upstream SQLite, unmodified and statically linked.

## Known problems

- **zlib:** brotli and zstd streams still give their output only when they end, and their encoders give stored blocks. [zlib.md](zlib.md) records both.
- **http:** a client `req.destroy()` before the response sometimes gives no 'error' event.
- **fetch:** `https:` URLs fail with NotSupportedError until node:tls exists, and HTTP/2 connections are not supported yet. [fetch.md](fetch.md) lists the departures.
- **Conformance:** 284 JavaScript conformance tests fail. `tmp/compat-conformance/failures.txt` lists them by area after a local run. The groups on 22 December 2026, after batch 6:
  - 137 in `language/statements/with` need the `with` statement, which waits on the maintainer's call (see the next steps). Non-strict mode is otherwise done;
  - 64 in `language/expressions/dynamic-import` import a module through a computed specifier that names a module the compiler never saw, which also waits on the maintainer's call;
  - the tests of `Function.prototype.caller` and `arguments` on a function, a V8 extension, wait on the maintainer's call too;
  - 11 in `language/expressions/compound-assignment` and a few others in `language/statements/function` and `language/literals` are single causes still to look at;
  - `language/module-code/verify-dfs.js` and `top-level-await/rejection-order.js` need `import()` to evaluate a module a turn later, after the static graph, as node's loader does (see the rejection order below);
  - `language/import/import-attributes` checks a static import's attributes, which jsn does not check yet.
- **http2 smoke test on macOS:** node on macOS emits the server's 'session' and the client's 'connect' in either order, since both sockets become ready together; on f92a8c6's CI it printed the client first, where earlier runs printed the server first, while jsn on macOS keeps the Linux order (`loopback_settle`). `examples/node/http2/request.js` now prints those two lines in a fixed order once the response arrives, so it checks the events and not node's race. The order of other independent sockets' events can still differ between node and jsn on a busy machine, because jsn's event loop polls sockets with `poll`, which reports ready sockets in no order of readiness.
- **Rejection order:** node loads the modules of an `import()` asynchronously, so when several broken modules are loaded at once its rejections can come in another order than jsn's, which rejects them in the order of the calls. [front-end.md](front-end.md#modules-that-cannot-run) records it.

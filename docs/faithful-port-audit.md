# Faithful-port audit

The maintainer asked on 23 December 2026: "When ci is fixed do a full audit to make sure all code ported to zig is a faithful port of the original code." CLAUDE.md asks that every part of jsn that does what another project's code does is either that project's code, used unmodified as a library, or a faithful port of it, function by function. This checklist lists every place found so far that is neither, with the upstream file and function it has to match. An item is ticked in the commit that re-translates it from that source.

The audit goes on, so the list grows as more is found.

On 28 December 2026: 75 items done, 96 open. Each open item that was worked on says what is still missing.

## Modules written to match node, not translated

These files cite no upstream source in their header and read as written from node's behaviour. Each is to be re-translated from the source given.

- [x] `src/runtime/builtins/node-abort.zig`: re-translate from lib/internal/abort_controller.js.
- [x] `src/runtime/builtins/node-events.zig`: re-translate from lib/events.js of v26.
- [x] `src/runtime/builtins/node-event-target.zig`: re-translate from lib/internal/event_target.js.
- [x] `src/runtime/builtins/node-event-target.zig`: ErrorEvent, MessageEvent and CloseEvent: re-translate from undici's lib/web/websocket/events.js into a file of their own.
- [ ] `src/runtime/builtins/node-errors.zig`: re-translate from lib/internal/errors.js. Still missing: errors.js and validators.js are translated, with all 318 codes. Open: hideInternalStackFrames (ERR_REQUIRE_ESM, ERR_TEST_FAILURE) and Error.prepareStackTrace need call sites, which jsn's stacks do not have; ERR_REQUIRE_ASYNC_MODULE reads a module's parent where node reads kFirstModuleParent; and the other modules still make many coded errors themselves instead of through these codes, each to move when its module is re-translated.
- [x] `src/runtime/builtins/node-dom-exception.zig`: re-translate from lib/internal/per_context/domexception.js.
- [x] `src/runtime/builtins/node-warnings.zig`: re-translate from lib/internal/process/warning.js. Done on 26 December 2026: the module is node:internal/process/warning, warning.js translated function by function, with process.emitWarning, onWarning added as setupWarningHandler adds it, and util.deprecate's getDeprecationWarningEmitter, webstorage and promisify warning through process.emitWarning.
- [x] `src/runtime/builtins/node-encoding.zig`: re-translate from lib/internal/encoding.js and src/encoding_binding.cc. Done on 26 December 2026: the module is node:internal/encoding, encoding.js translated, with its helpers, bindings and atob and btoa as the section below lists.
- [x] `src/runtime/builtins/node-util-types.zig`: re-translate from lib/internal/util/types.js and src/node_types.cc. Checked on 26 December 2026: the checks object now holds node's order and isKeyObject and isCryptoKey are neither writable nor configurable; their brand reading stays as a new item under node:crypto.
- [x] `src/runtime/builtins/node-diff.zig`: re-translate from lib/internal/assert/myers_diff.js and lib/internal/util/diff.js. Done on 27 December 2026: myers_diff.js and util/diff.js translated function by function, working on values as the JavaScript does.
- [ ] `src/runtime/builtins/node-web-streams.zig`: re-translate from lib/internal/webstreams/*.js, lib/internal/blob.js and lib/internal/file.js.
- [ ] `src/runtime/builtins/node-url.zig`: re-translate from lib/internal/url.js and lib/url.js.
- [ ] `src/runtime/builtins/node-url-parser.zig`: re-translate from ada (deps/ada), used unmodified as a library or ported.
- [ ] `src/runtime/builtins/node-url-pattern.zig`: re-translate from ada's URLPattern (deps/ada).
- [ ] `src/runtime/builtins/node-globals-process.zig`: re-translate from lib/internal/process/*.js, lib/internal/bootstrap/node.js and src/node_process_methods.cc.
- [x] `src/runtime/builtins/node-process-module.zig`: re-translate from lib/process.js. Done on 26 December 2026: the named exports are the process's own enumerable keys read with getOwn, with no EventEmitter methods.
- [ ] `src/runtime/builtins/node-process.zig`: re-translate from src/node_process_methods.cc.
- [ ] `src/runtime/builtins/node-perf-hooks.zig`: re-translate from lib/perf_hooks.js, lib/internal/perf/*.js and src/node_perf.cc. Still missing: perf_hooks.js and internal/perf/*.js are translated, but the event loop delay handle's HandleWrap methods (close, ref, unref, hasRef, getAsyncId), samplePerIteration and markTransferMode are not, and no garbage-collection, HTTP, network or DNS entries are made.
- [ ] `src/runtime/builtins/node-clone.zig`: re-translate from src/node_messaging.cc and V8's ValueSerializer.
- [ ] `src/runtime/builtins/node-clone.zig` and `node-dom-exception.zig`: DOMException's and QuotaExceededError's `[messaging_clone_symbol]` and `[messaging_deserialize_symbol]` and their `transfer_mode_private_symbol` of `kCloneable`, which node's host object serialization reads, so `structuredClone` of a DOMException gives a DOMException.
- [x] `src/runtime/builtins/node-buffer.zig`: re-translate from src/node_buffer.cc. Done on 26 December 2026: node_buffer.cc's binding methods are ported in `node-buffer-binding.zig`, string_bytes.cc and ParseEncoding in `node-string-bytes.zig`, and the simdutf, nbytes and V8 code they call in `simdutf.zig`, `nbytes.zig` and `v8-unicode.zig`, as [string-bytes.md](string-bytes.md) explains; the hand-written codecs in `node-buffer.zig` are gone, and 661 Buffer, TextEncoder and TextDecoder results match node v26.
- [ ] `transcode` in `src/runtime/builtins/node-buffer.zig`: port `Transcode` of src/node_i18n.cc, with ICU used unmodified as a library; it is written to give ICU's results.
- [x] `src/runtime/builtins/node-encoding-binding.zig`: its simdutf and V8 helpers were written to match; they are now calls into `simdutf.zig` and `v8-unicode.zig`, and `decodeUTF8` uses `StringBytes::Encode` and `EncodeValidUtf8` as node's does, copying a SharedArrayBuffer's bytes first.
- [x] `parse_encoding` in `node-http2-binding.zig` and `parse_transcode_encoding` in `node-buffer-module.zig`: both now call the port of node's `ParseEncoding`, and http2's string writes size their storage with `StringBytes::StorageSize` and write with `StringBytes::Write`.
- [ ] `src/runtime/builtins/node-zlib.zig`: re-translate from lib/zlib.js: the brotli and zstd paths and the ZIP API. Still missing: zlib.js's module.exports, classes and convenience methods are translated; zstd is built without ZSTD_MULTITHREAD, so nbWorkers, jobSize and overlapLog are accepted and have no effect where node compresses on worker threads, and the ZIP API (internal/zip/*.js) and CompressionStream are not translated yet.
- [ ] `src/runtime/builtins/node-zlib-core.zig`: re-translate from zlib and zstd, used unmodified as libraries.
- [x] `src/runtime/builtins/node-zlib-constants.zig`: re-translate from src/node_zlib.cc's constants. Checked on 26 December 2026: every name and value matches DefineZlibConstants and node's zlib.constants.
- [ ] `src/runtime/builtins/node-brotli-core.zig`: re-translate from brotli (deps/brotli), used unmodified as a library.
- [ ] `src/runtime/builtins/node-zip-core.zig`: re-translate from node's ZIP archive code in lib/zlib.js and its native binding.
- [ ] `src/runtime/builtins/node-net-core.zig`: re-translate from libuv (deps/uv) tcp and pipe, src/tcp_wrap.cc and src/pipe_wrap.cc.
- [ ] `src/runtime/builtins/node-udp-wrap.zig`: re-translate from src/udp_wrap.cc and libuv udp.
- [x] `src/runtime/builtins/node-uv-errors.zig`: re-translate from deps/uv/include/uv/errno.h and src/uv.cc. Checked on 26 December 2026 against uv.h and uv/errno.h: ENODATA's Windows code was FreeBSD's and is now -4024.
- [ ] `src/runtime/builtins/node-dns-core.zig`: re-translate from c-ares (deps/cares).
- [ ] `src/runtime/builtins/node-crypto.zig`: re-translate from lib/crypto.js and lib/internal/crypto/*.js.
- [ ] `node-util-types.zig` `isKeyObject` and `isCryptoKey`: node's types.js returns false when `process.versions.openssl` is not set and otherwise calls `isKeyObject` and `isCryptoKey` of lib/internal/crypto/keys.js; jsn reads a `Symbol.for` brand that node:crypto puts on its keys, which any program can also set.
- [ ] `src/runtime/builtins/node-sqlite.zig`: re-translate from src/node_sqlite.cc.
- [ ] `src/runtime/builtins/node-stream.zig`: re-translate from lib/internal/streams/*.js, lib/stream.js, lib/stream/promises.js and lib/stream/consumers.js. Found on 28 December 2026: it was written from node's API, as [the audit of 17 December](audits/node-differences.md) records, and keeps each stream's state in a record of its own in a WeakMap.
- [ ] `src/runtime/inspect.zig`: re-translate from lib/internal/util/inspect.js. Found on 28 December 2026: it was written to give inspect's default output, so only the `depth` and `customInspect` options work, and a symbol key prints as `Symbol(k)` where node prints `[Symbol(k)]`.

## Specific spots

### AbortController and AbortSignal (`node-abort.zig`, lib/internal/abort_controller.js)

- [x] `AbortSignal.any`: `validateAbortSignalArray`, the composite signal (`kComposite`), the sources as WeakRefs in `kSourceSignals`, composite sources flattened, and `kDependantSignals` as a set of WeakRefs.
- [x] `kNewListener` and `kRemoveListener`, which keep composite signals in `gcPersistentSignals`.
- [x] `abortSignal(signal, reason)`: the 'abort' event, then each dependant aborted from its WeakRef and removed, then `runAbort`.
- [x] `AbortSignal.timeout`, through `setWeakAbortSignalTimeout`, holding the signal by a WeakRef.
- [x] `refreshCompositeSignal`, `followCompositeSignal`, `customInspect`, `validateThisAbortSignal` and `createDefaultAbortReason`.
- [ ] `ClonedAbortSignal`, `kTransfer`, `kTransferList` and `kDeserialize`, `transferableAbortSignal`, `transferableAbortController` and `aborted(signal, resource)`.
- [x] `onabort`, through event_target.js's `defineEventHandler`.

### node:events (`node-events.zig`, lib/events.js of v26)

- [x] `EventEmitter.prototype.emit`: count `handler[kEmitting]` around the listener loop and read the live array, where jsn copies it with `slice()` as an older events.js did; call `this.emit(kErrorMonitor, ...args)`; throw `getUnhandledErrorException(this, args)`.
- [x] `lazyEventEmitterAsyncResource`: translate its v26 body, under its own name, in node's order.
- [x] `emitUnhandledRejectionOrErr`: translate its v26 body, under its own name, in node's order.
- [x] `_getMaxListeners`: translate its v26 body, under its own name, in node's order.
- [x] `enhanceStackTrace`: translate its v26 body, under its own name, in node's order.
- [x] `getUnhandledErrorException`: translate its v26 body, under its own name, in node's order.
- [x] `_addListener`: translate its v26 body, under its own name, in node's order.
- [x] `_onceWrap`: translate its v26 body, under its own name, in node's order.
- [x] `arrayClone`: translate its v26 body, under its own name, in node's order.
- [x] `cloneEventListenerArray`: translate its v26 body, under its own name, in node's order.
- [x] `ensureMutableListenerArray`: translate its v26 body, under its own name, in node's order.
- [x] `unwrapListeners`: translate its v26 body, under its own name, in node's order.
- [x] `createIterResult`: translate its v26 body, under its own name, in node's order.
- [x] `eventTargetAgnosticRemoveListener`: translate its v26 body, under its own name, in node's order.
- [x] `eventTargetAgnosticAddListener`: translate its v26 body, under its own name, in node's order.
- [x] `listenersController`: translate its v26 body, under its own name, in node's order.

### The fatal exception report (`src/runtime/runtime.zig`)

- [ ] `report_uncaught`: print a fatal exception as node's `TriggerUncaughtException` and `PrintException` (src/node_errors.cc) do, calling `fatalExceptionStackEnhancers.beforeInspector` and `afterInspector` of lib/internal/errors.js, so an unhandled `'error'` event shows `Emitted 'error' event ... at:`.

### Strict writes and deletes (`src/runtime/exports.zig`)

- [x] `__set_property` and `__delete_property`: V8's messages for a strict write or delete that fails, from V8's message templates (src/common/message-template.h): "Cannot create property 'x' on string 's'" for a new property of a primitive, "Cannot assign to read only property 'length' of string 's'" with the primitive shown as V8 shows it, and "Cannot delete property 'x' of #<Object>". jsn gives "Cannot assign to read only property 'x' of \"s\"" and "Cannot delete property 'x'". node-events.zig's `set_key` and `delete_key` give the same, so they follow.

### Timers (`src/runtime/event-loop.zig`)

- [x] `insert_timer` and its callers: start a timer at `getLibuvNow()`, which reads `Environment::GetNowUint64` (src/env.cc), and that calls `uv_update_time` before `uv_now`, so each new timer starts at the clock's time when it is set; jsn starts every timer set in one turn at the loop time read at the turn's start. Found on 24 December 2026, when a loaded macOS runner made node itself print `examples/builtins/promise/async-await.js`'s 210 ms worker before its 110 ms one.

### Process warnings and finalization (found while translating warning.js)

- [x] `process.emitWarning` in `node-globals-process.zig`: is now warning.js's emitWarning, which takes `ctor`, captures the stack from it, sets `Error.stackTraceLimit` to 0 while it makes the error and honours `noDeprecation` and `throwDeprecation`.
- [x] The process's own 'warning' listener: onWarning, added unless `NODE_NO_WARNINGS` is `1`, which skips what is not an Error, uses the warning's `toString`, prints the stack under `traceProcessWarnings` and reads `console.error` when it first prints.
- [x] `util.deprecate` in `node-util.zig`: getDeprecationWarningEmitter's order, warning only while `process.noDeprecation` is unset, passing the deprecated function as the constructor, adding the code after the warning.
- [x] webstorage's localStorage warning and promisify's DEP0174 warn through `process.emitWarning`, as node's do.

### TextEncoder, TextDecoder, atob and btoa (found while translating encoding.js)

- [x] encoding.js's label map, all 228 labels in its order, and `getEncodingFromLabel`, which tries the label as it is and then `label.toLowerCase()` with only ASCII whitespace trimmed by `trimAsciiWhitespace`.
- [x] `TextEncoder` and `TextDecoder` as encoding.js's classes: the constructor's checks in its order, the state under ten symbols, `validateDecoder` reading `[kDecoder]`, the shared getters, the inspect methods with internal/util's `getConstructorOf`, and `getUtf8Decoder`.
- [x] lib/internal/encoding/single-byte.js as node:internal/encoding/single-byte (`node-encoding-single-byte.zig`): its 27 tables in its own form, `getEncoding`, `isSinglebyteEncoding` and the cached decoders of `createSinglebyteDecoder`.
- [x] lib/internal/encoding/util.js as node:internal/encoding/util (`node-encoding-util.zig`): `unfinishedBytesUtf8` and `mergePrefixUtf8`, with decode's UTF-8 fast path streaming through them.
- [x] src/encoding_binding.cc's `EncodeInto` with `findBestFit` (`node-encoding-binding.zig`), which stops where node stops, counting U+0400 to U+07FF as three bytes near the end and a Latin-1 byte as a C++ `char`.
- [x] src/encoding_binding.cc's `EncodeUtf8String` and `DecodeUTF8`, with node's C++ errors as plain TypeErrors with a code.
- [x] src/node_i18n.cc's `ConverterObject::Create` and `Decode` (`node-i18n.zig`), with ICU's UTF-16BE and UTF-16LE converters ported from ucnv_u16.cpp and ucnv_toUnicode's callback loop from ucnv.cpp, so `utf-16be` decodes and unmatched or cut-off surrogates give what ICU gives.
- [x] `atob` and `btoa` where node has them: lib/buffer.js's wrappers over the binding's `_atob` and `_btoa` (`node-buffer-base64.zig`), exported by node:internal/buffer-binding and node:buffer, with the globals defined from node:buffer.
- [x] `buffer_slice` in `node-buffer.zig` (now `string_slice` in `node-buffer-binding.zig`): an end that is undefined is the buffer's length, as `StringSlice`'s `ParseArrayIndex` gives it, so `buf.latin1Slice()` reads the whole buffer.
- [x] validators.js's `kValidateObjectAllowObjectsAndNull`, exported by node:internal/errors for `TextDecoder`'s option checks.
- [x] util.js's `TextDecoder` and `TextEncoder`, which `defineLazyProperties` takes from internal/encoding: `node-util.zig` now reads them from node:internal/encoding, not from globalThis.
- [x] `_atob` and `_btoa` in `node-buffer-base64.zig`: now ports of node_buffer.cc's `Atob` and `Btoa` over the simdutf port's `base64_to_binary`, `maximal_binary_length_from_base64`, `convert_utf16_to_latin1` and `binary_to_base64`.

## Departures the code says it makes

Each line is a comment in the code that says jsn does something other than what node does. Each is to be made node's behaviour, from the source of its module above.

- [x] `node-perf-hooks.zig:2636`: "alone, which node does not convert at all and measures from the time" Done on 27 December 2026 with the re-translation of node-perf-hooks.zig.
- [x] `node-perf-hooks.zig:6803`: "where node's bytes hold its bucket counts in its own form, so a" Done on 27 December 2026: the histogram exports node's CBOR form, translated from src/histogram.cc.
- [ ] `node-perf-hooks.zig:7159`: "structuredClone in jsn, as docs/perf-hooks.md explains." Still missing: markTransferMode of internal/worker/js_transferable.js, so structuredClone of a histogram uses node's [kClone] and [kDeserialize].
- [ ] `node-perf-hooks.zig:7401`: "the delay with an interval timer where node counts it in the loop, so the" Still missing: samplePerIteration, whose IterationHistogram records in the event loop's prepare and check phases with uv_backend_timeout, which event-loop.zig does not have yet.
- [ ] `node-globals-process.zig:302`: "listener, where node restores the system's default action."
- [x] `node-globals-process.zig:600`: "and the parts jsn does not give yet, such as loadEnvFile and execve, are left out," Done: the comment was out of date, since loadEnvFile and execve are given.
- [ ] `node-globals-process.zig:1860`: "it shows a Proxy, where node shows the variables, because jsn's inspect reads a"
- [x] `node-globals-process.zig:2458`: "layer does not read, so it gives 0 where node gives the system's figure." Done on 26 December 2026: constrainedMemory and availableMemory are libuv's, ported in the platform layer.
- [ ] `node-globals-process.zig:2468`: "jsn does not track them by kind, so it gives an empty array where node lists"
- [ ] `node-globals-process.zig:3560`: "getBuiltinModule("...") or require("...") brings in. Where node would load a built-in"
- [x] `node-globals-process.zig:3915`: "objects alive until then, where node holds them weakly." Done on 26 December 2026: process.finalization is lib/internal/process/finalization.js translated in node-process-finalization.zig, holding objects by WeakRef and calling back with the object and the event through exit and beforeExit listeners.
- [ ] `node-globals-process.zig:4808`: "timers and other work wait with it, where node's stdin is read by the event"
- [ ] `node-globals-process.zig:5183`: "where node's decoder holds it."
- [ ] `node-globals-process.zig:5354`: "whole, where node's read gives at most size bytes."
- [ ] `node-web-streams.zig:1154`: "Settles a stream's closedPromise record where node's readableStreamClose and"
- [ ] `node-web-streams.zig:5063`: "argument, refusing a format node does not give with its"
- [x] `node-event-target.zig:917`: "when a target passes its maximum listeners; jsn does not warn yet, so the method does"
- [ ] `node-errors.zig:1921`: "number is how many levels of nested objects are shown in full instead of node's" Still missing: the module's inspect reads only the depth and customInspect options, so messages node inspects with compact, sorted or getters show jsn's compact form.
- [ ] `node-clone.zig:12`: "other transferable host objects, which jsn does not have yet, so they are refused as"
- [x] `node-diff.zig:412`: "converts as ToNumber converts it, which runs an object's valueOf once here where node" Done on 27 December 2026 with the re-translation of node-diff.zig.
- [x] `node-diff.zig:541`: "where node reads undefined: an index that is not a whole number inside the array. A" Done on 27 December 2026 with the re-translation of node-diff.zig.
- [x] `node-diff.zig:595`: "Returns the value array entry at an index, as a number, or NaN where node reads undefined" Done on 27 December 2026 with the re-translation of node-diff.zig.
- [x] `node-diff.zig:954`: "color throws where node throws." Done on 27 December 2026 with the re-translation of node-diff.zig.
- [ ] `node-crypto.zig:9`: "X.509 and the rest) are not implemented yet: their functions and classes"
- [ ] `node-crypto.zig:487`: "errors.append_text(rt, &message, " is not implemented in jsn yet");"
- [ ] `node-crypto.zig:986`: "non-string gives ERR_INVALID_ARG_TYPE, and a name jsn does not implement"
- [ ] `node-crypto.zig:1884`: "Returns whether 'name' is a cipher node lists that jsn does not implement"
- [ ] `node-crypto.zig:3164`: "names jsn does not implement (sm3, the keccak forms, md5-sha1) throw"
- [ ] `node-crypto.zig:3238`: "is not implemented yet."
- [ ] `node-crypto.zig:5286`: "The subtle operations jsn does not implement yet, getPublicKey and the"
- [ ] `node-crypto.zig:5815`: "The defaultCipherList getter: the core cipher list, which jsn does not"
- [ ] `node-crypto.zig:5879`: "crypto.setEngine(id, flags): node's error for an engine jsn does not"
- [ ] `node-crypto.zig:5904`: "The body of a crypto function jsn does not implement yet: throws"
- [ ] `node-crypto.zig:5917`: "Makes a function jsn does not implement yet, with node's name and length,"
- [ ] `node-crypto.zig:5942`: "Makes a class jsn does not implement yet, with node's name, length,"
- [ ] `node-crypto.zig:6001`: "Defines a prototype method jsn does not implement yet on 'prototype'."
- [ ] `node-crypto.zig:6023`: "methods are not implemented yet."
- [ ] `node-crypto.zig:6057`: "Defines a function jsn does not implement yet on the crypto object, with"
- [ ] `node-crypto.zig:6155`: "classes jsn does not implement yet."
- [ ] `node-sqlite.zig:4046`: ""loadExtension is not implemented in jsn yet","
- [ ] `node-sqlite.zig:4118`: ""createModule is not implemented in jsn yet","
- [ ] `node-sqlite.zig:5752`: "cache is keyed by the SQL text, where node keys it by the template"
- [ ] `node-sqlite.zig:5882`: "The SQLTagStore constructor, which node does not export and refuses to"
- [ ] `node-net-core.zig:1370`: "rule, or returns null where node refuses the text in addCIDR. The"
- [ ] `node-zip-core.zig:713`: "the length of a self-extracting stub for one that carries a stub."
- [x] `node-uv-errors.zig:103`: ".{ .name = "ENOSYS", .message = "function not implemented", .linux = -38, .macos = -78, .windows = -4054 }," Checked: "function not implemented" is libuv's own text for ENOSYS, not a departure.
- [x] `node-process-module.zig:6`: "method on the process, as the JavaScript module's arrow functions did, where node's"
- [x] `node-zlib.zig:1108`: "stream in jsn, so a flush validates its kind and calls back on the" Done on 27 December 2026 with the re-translation of zlib.js: `flush` is `base_flush` in `node-zlib-stream.zig`, for the brotli and zstd streams too.
- [x] `node-brotli-core.zig:4760`: ""lculatedsimplifiedle"," Checked: it is text of brotli's own dictionary, not a departure.

## Files that cite node's source: functions with no counterpart

For each file that names node's lib/ files in its header, the top-level functions of those files whose name appears nowhere in it. Some live in another jsn file that shares the source, and some are in dropped or banned parts, such as TLS, the inspector and the profiler. Each is to be checked, then translated or marked with where it lives.

- [ ] `src/runtime/builtins/node-http2.zig` (internal/http2/compat.js,internal/http2/util.js,http2.js,internal/http2/core.js): 108/118 with no counterpart, among them `addCustomSettingsToObj`, `afterOpen`, `afterShutdown`, `buildNgHeaderString`, `callStreamClose`, `callTimeout`, `cleanupSession`, `closeAllSessions`, `closeSession`, `closeStream`, `connectionHeaderMessageWarn`, `connectionListener`.
- [ ] `src/runtime/builtins/node-buffer-binding.zig` (buffer.js,internal/buffer.js): 96/111 with no counterpart, among them `_copyActual`, `addBufferPrototypeMethods`, `adjustOffset`, `alignPool`, `alignmentPadding`, `allocate`, `allocateAligned`, `base64ByteLength`, `bidirectionalIndexOf`, `boundsError`, `checkBounds`, `checkInt`.
- [ ] `src/runtime/builtins/node-http2-stream.zig` (internal/stream_base_commons.js,internal/timers.js,internal/http2/core.js): 61/106 with no counterpart, among them `active`, `cleanImmediate`, `cleanTimer`, `cleanupSession`, `closeAllSessions`, `closeSession`, `compareTimersLists`, `connectionListener`, `createSecureServer`, `decRefCount`, `emitClose`, `emitStream`.
- [ ] `src/runtime/builtins/node-http2-server.zig` (http2.js,internal/http2/core.js): 58/81 with no counterpart, among them `afterOpen`, `afterShutdown`, `callStreamClose`, `callTimeout`, `cleanupSession`, `closeSession`, `closeStream`, `debugSession`, `debugSessionObj`, `debugStream`, `debugStreamObj`, `doSendFD`.
- [ ] `src/runtime/builtins/node-util.zig` (internal/util.js,util.js): 50/70 with no counterpart, among them `SideEffectFreeRegExpPrototypeExec`, `SideEffectFreeRegExpPrototypeSymbolReplace`, `SideEffectFreeRegExpPrototypeSymbolSplit`, `assertCrypto`, `assertTypeScript`, `assignFunctionName`, `cachedResult`, `convertToValidSignal`, `countBinaryOnes`, `decorateErrorStack`, `defineOperation`, `defineReplaceableLazyAttribute`.
- [ ] `src/runtime/builtins/node-async-hooks.zig` (async_hooks.js,internal/async_hooks.js): 41/45 with no counterpart, among them `afterHooksExist`, `callbackTrampoline`, `clearDefaultTriggerAsyncId`, `copyHooks`, `defaultTriggerAsyncIdScope`, `destroyHooksExist`, `destroyTracking`, `disableHooks`, `disablePromiseHookIfNecessary`, `emitAfterScript`, `emitBeforeScript`, `emitDestroyScript`.
- [ ] `src/runtime/builtins/node-webstorage.zig` (internal/webstorage.js,internal/process/pre_execution.js): 41/41 with no counterpart, among them `addReadOnlyProcessAlias`, `finishVfsMounts`, `getHeapSnapshotFilename`, `getInspectorStorage`, `getVfsLoadRoot`, `initializeClusterIPC`, `initializeDeprecations`, `initializeFrozenIntrinsics`, `initializeHeapSnapshotSignalHandlers`, `initializeModuleLoaders`, `initializePermission`, `initializeReport`.
- [ ] `src/runtime/builtins/node-http2-session.zig` (internal/http2/core.js): 32/81 with no counterpart, among them `afterOpen`, `afterShutdown`, `callStreamClose`, `closeAllSessions`, `connectionListener`, `createSecureServer`, `doSendFD`, `doSendFileFD`, `endCheckNT`, `finishCloseStream`, `finishSendTrailers`, `finishWrite`.
- [ ] `src/runtime/builtins/node-net.zig` (net.js): 32/47 with no counterpart, among them `addClientAbortSignalOption`, `addServerAbortSignalOption`, `afterConnect`, `afterConnectMultiple`, `afterShutdown`, `assertTransferableServer`, `assertTransferableSocket`, `checkBindError`, `connectErrorNT`, `createConnectionError`, `createHandle`, `emitCloseNT`.
- [ ] `src/runtime/builtins/node-ipc-channel.zig` (internal/child_process.js,child_process.js): 31/37 with no counterpart, among them `abortChildProcess`, `checkExecSyncError`, `closeHandleAfterAck`, `closePendingHandle`, `copyPermissionModelFlagsToEnv`, `copyProcessEnvToEnv`, `createSocket`, `dedupeWindowsEnvPairs`, `exec`, `execFile`, `execFileSync`, `execSync`.
- [ ] `src/runtime/builtins/node-fs.zig` (fs.js): 26/121 with no counterpart, among them `bindSignalToReq`, `checkAborted`, `defaultCloseCallback`, `isFileType`, `joinRealpathLink`, `joinRealpathRemainder`, `lazyLoadCp`, `lazyLoadRimraf`, `lazyLoadStreams`, `lazyLoadUtf8Stream`, `makeCallback`, `makeStatsCallback`.
- [ ] `src/runtime/builtins/node-child-process.zig` (internal/child_process.js,child_process.js): 24/37 with no counterpart, among them `abortChildProcess`, `checkExecSyncError`, `closeHandleAfterAck`, `closePendingHandle`, `copyPermissionModelFlagsToEnv`, `copyProcessEnvToEnv`, `createSocket`, `dedupeWindowsEnvPairs`, `flushStdio`, `getHandleWrapType`, `getPermissionModelFlagsToCopy`, `getSocketList`.
- [ ] `src/runtime/builtins/node-compile-cache.zig` (internal/modules/helpers.js): 23/25 with no counterpart, among them `addBuiltinLibsToObject`, `assertBufferSource`, `cleanForVfsPrefix`, `enableWorkerCondition`, `getBuiltinModule`, `getCjsConditions`, `getCjsConditionsArray`, `getRequireStack`, `hasWorkerCondition`, `initializeCjsConditions`, `isSEABuiltinWarningNeeded`, `lazyModule`.
- [ ] `src/runtime/builtins/node-crypto-ecdh.zig` (crypto.js,internal/crypto/diffiehellman.js): 21/29 with no counterpart, among them `DiffieHellmanGroup`, `createCipheriv`, `createDecipheriv`, `createDiffieHellman`, `createDiffieHellmanGroup`, `createHash`, `createHmac`, `createMac`, `createSign`, `createVerify`, `dhComputeSecret`, `dhGetGenerator`.
- [ ] `src/runtime/builtins/node-crypto-prime.zig` (internal/crypto/random.js): 20/27 with no counterpart, among them `assertOffset`, `assertSize`, `asyncRefillRandomIntCache`, `getBufferedUUID`, `getBufferedUUIDv7`, `getByteLength`, `getElementSize`, `getHexBytes`, `getRandomValues`, `getUnbufferedUUID`, `getUnbufferedUUIDv7`, `onJobDone`.
- [ ] `src/runtime/builtins/node-package-json.zig` (internal/modules/esm/resolve.js,internal/modules/package_json_reader.js): 19/36 with no counterpart, among them `decorateErrorWithCommonJSHints`, `emitInvalidSegmentDeprecation`, `emitLegacyIndexDeprecation`, `emitTrailingSlashPatternDeprecation`, `exportsNotFound`, `getPackageType`, `getRootPackageJSON`, `importNotDefined`, `invalidPackageTarget`, `isArrayIndex`, `isBareSpecifier`, `isConditionalExportsMainSugar`.
- [ ] `src/runtime/builtins/node-assert.zig` (assert.js,internal/assert/assertion_error.js): 17/24 with no counterpart, among them `addEllipsis`, `checkIsPromise`, `checkOperator`, `compareExceptionKey`, `copyError`, `createErrDiff`, `expectsError`, `expectsNoError`, `getColoredMyersDiff`, `getErrorMessage`, `getSimpleDiff`, `getStackedDiff`. Still missing: assert.js, assertion_error.js and assert/utils.js are translated; the messages that inspect with compact, sorted or getters wait on the inspect item above.
- [ ] `src/runtime/builtins/node-http2-util.zig` (internal/validators.js,internal/http/common.js,internal/http2/util.js): 15/34 with no counterpart, among them `calculateLenientFlags`, `checkInvalidHeaderChar`, `cleanParser`, `closeParserInstance`, `freeParser`, `isInt32`, `isLenient`, `parseFileMode`, `parserOnBody`, `parserOnHeaders`, `parserOnHeadersComplete`, `parserOnMessageComplete`.
- [ ] `src/runtime/builtins/node-ipc-serdes.zig` (internal/child_process/serialization.js,v8.js): 14/17 with no counterpart, among them `arrayBufferViewIndexToType`, `getCppHeapStatistics`, `getHeapCodeStatistics`, `getHeapSnapshot`, `getHeapSpaceStatistics`, `getHeapStatistics`, `getX509Serialization`, `isStringOneByteRepresentation`, `setFlagsFromString`, `setHeapProfileNearHeapLimit`, `setHeapSnapshotNearHeapLimit`, `startCpuProfile`.
- [ ] `src/runtime/builtins/node-dns.zig` (internal/dns/utils.js,internal/dns/promises.js,dns.js,internal/dns/callback_resolver.js): 11/24 with no counterpart, among them `createLookupPromise`, `createLookupServicePromise`, `createResolverPromise`, `getDefaultResolver`, `initializeDns`, `lazyBinding`, `onlookupall`, `setDefaultResolver`, `validateMaxTimeout`, `validateTimeout`, `validateTries`.
- [ ] `src/runtime/builtins/node-messaging.zig` (internal/worker/io.js): NodeEventTarget now comes from node-event-target.zig; the rest has no counterpart for `createWorkerStdio` and `lazyMessageEvent`, among others, and is to be checked against io.js.
- [ ] `src/runtime/builtins/node-module-hooks.zig` (internal/modules/customization_hooks.js): 11/12 with no counterpart, among them `buildHooks`, `convertCJSFilenameToURL`, `convertURLToCJSFilename`, `loadWithHooks`, `resolveWithHooks`, `validateFormat`, `validateLoadSloppy`, `validateLoadStrict`, `validateResolve`, `validateSourcePermissive`, `validateSourceStrict`.
- [ ] `src/runtime/builtins/node-zlib-stream.zig` (zlib.js): 10/43 with no counterpart, among them `BrotliCompress`, `BrotliDecompress`, `crc32`, `crc32c`, `createProperty`, `defaultFinishFlush`, `emitZipExperimentalWarning`, `experimentalZipFunction`, `experimentalZipProperty`, `withPledgedSrcSize`.
- [ ] `src/runtime/builtins/node-v8.zig` (internal/heap_utils.js,internal/v8/startup_snapshot.js,v8.js,internal/promise_hooks.js): 8/38 with no counterpart, among them `addAfterUserSerializeCallback`, `addBeforeUserDeserializeCallback`, `addDeserializeCallbackImpl`, `getX509Serialization`, `initializeCallbacks`, `runDeserializeCallbacks`, `runSerializeCallbacks`, `throwIfBuildingSnapshot`.
- [ ] `src/runtime/builtins/node-worker-threads.zig` (internal/worker/messaging.js,worker_threads.js,internal/worker.js): 8/15 with no counterpart, among them `assignEnvironmentData`, `createMainThreadPort`, `destroyMainThreadPort`, `eventLoopUtilization`, `handleMessageFromMainThread`, `parseResourceLimits`, `pipeWithoutWarning`, `setupMainThreadPort`.
- [ ] `src/runtime/builtins/node-http.zig` (http.js,https.js): 7/16 with no counterpart, among them `establishTunnel`, `getKeyMaterialAgentKey`, `getTlsOptionKey`, `getTunnelConfigForProxiedHttps`, `hasAgentCheckServerIdentity`, `lazyUndici`, `maskKeyToUint32`.
- [ ] `src/runtime/builtins/node-dgram.zig` (internal/dgram.js,dgram.js): 6/31 with no counterpart, among them `_createSocketHandle`, `bindServerHandle`, `clearQueue`, `lazyLoadBlockList`, `lazyLoadCluster`, `replaceHandle`.
- [x] `src/runtime/builtins/node-navigator.zig` (internal/navigator.js,internal/locks.js): 4/7 with no counterpart, among them `publishLockRequestEnd`, `publishLockRequestGrant`, `publishLockRequestMiss`, `publishLockRequestStart`. Done on 26 December 2026: they are publish_lock_request_start, grant, miss and end, each building its message only once its channel has subscribers.
- [ ] `src/runtime/builtins/node-primordials.zig` (internal/per_context/primordials.js): 4/5 with no counterpart, among them `copyPropsRenamed`, `copyPropsRenamedBound`, `copyPrototype`, `getNewKey`.
- [ ] `src/runtime/builtins/node-worker.zig` (internal/main/worker_thread.js,internal/worker.js): 3/9 with no counterpart, among them `getEnvironmentData`, `runWebWorkerScript`, `setEnvironmentData`.
- [x] `src/runtime/builtins/node-buffer-module.zig` (buffer.js): 2/30 with no counterpart, among them `_copyActual`, `showFlaggedDeprecation`. `copyImpl` is now v26's, with `_copyActual` beside it as `copy_actual`, and the binding's `_copy` is `SlowCopy` and `CopyImpl` of node_buffer.cc with V8's `CopyArrayBufferBytes`. `showFlaggedDeprecation` belongs to `Buffer()` and `new Buffer()`, which jsn leaves out as DEP0005.
- [ ] `src/runtime/builtins/node-crypto-dh.zig` (internal/crypto/diffiehellman.js): 2/13 with no counterpart, among them `ecdhDeriveBits`, `getFormat`.
- [x] `src/runtime/builtins/node-histogram.zig` (internal/histogram.js): 2/8 with no counterpart, among them `ClonedHistogram`, `createRecordableHistogram`. Done on 27 December 2026: histogram.js, the binding classes of src/histogram.cc and its native Histogram translated, over HdrHistogram_c 0.12.0 used unmodified.
- [ ] `src/runtime/builtins/node-crypto-argon2.zig` (internal/crypto/argon2.js): 2/5 with no counterpart, among them `argon2DeriveBits`, `validateArgon2DeriveBitsLength`.
- [x] `src/runtime/builtins/node-os.zig` (os.js): 1/11 with no counterpart, among them `getCheckedFunction`. Checked: getCheckedFunction is make_wrapped_function, whose bodies throw ERR_SYSTEM_ERROR as checkError does.
- [x] `src/runtime/builtins/node-mime.zig` (internal/mime.js): 1/6 with no counterpart, among them `isHTTPWhitespace`. Checked: isHTTPWhitespace is is_http_whitespace, with node's four code units.
- [x] `src/runtime/builtins/node-performance.zig` (perf_hooks.js,internal/perf/performance.js): 1/2 with no counterpart, among them `dispatchBufferFull`. Done on 27 December 2026: dispatchBufferFull is translated in node-perf-hooks.zig.

## Under dropped work, audited last

- [ ] `src/runtime/builtins/node-crypto-core.zig`: to move onto OpenSSL, unmodified, as the dropped work in HANDOVER.md says.
- [ ] `src/runtime/builtins/node-crypto-ec.zig`: to move onto OpenSSL, unmodified, as the dropped work in HANDOVER.md says.
- [ ] `src/runtime/builtins/node-crypto-ec-curves.zig`: to move onto OpenSSL, unmodified, as the dropped work in HANDOVER.md says.
- [ ] `src/runtime/builtins/node-crypto-bignum.zig`: to move onto OpenSSL, unmodified, as the dropped work in HANDOVER.md says.
- [ ] `src/runtime/builtins/node-sqlite-core.zig`: to move onto SQLite, unmodified, as the dropped work in HANDOVER.md says.

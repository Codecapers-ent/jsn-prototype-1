# Built-in internals

Most built-ins are short Zig functions that follow the specification's steps. They are part of the runtime and standard library, which are compiled on their own into one library image per processor, built into the compiler and linked into a generated binary when jsn compiles a program. This doc lists every area, then explains what someone about to change one needs to know first: the console, errors, strings, Math, the global functions, arrays, JSON, functions, symbols and iterator helpers, the Map and Set tables, Proxy, typed arrays and buffers, Date and local time, number formatting and `inspect`. [regexp.md](regexp.md) covers regular expressions, [async.md](async.md) promises and timers, [values-and-objects.md](values-and-objects.md) the values and objects every area works on, and [garbage-collection.md](garbage-collection.md) how WeakMap, WeakSet, WeakRef and FinalizationRegistry are traced.

## How a built-in function works

A built-in function is a Zig function in the runtime, wrapped in a JavaScript function object. Compiled JavaScript calls it the same way it calls a compiled function, and it returns a value or throws. The same mechanism gives a program the ECMAScript built-ins, such as `Array.prototype.map`, node's globals, such as `setTimeout`, and the functions of a native Node.js module, such as `node:timers`.

```mermaid
flowchart LR
    body["Zig native body<br/>fn (rt, call) Thrown!Value"] --> wrap["define.native_code<br/>compiled-function signature"]
    wrap --> object["function object<br/>name, length, prototype"]
    object --> install["installed on a prototype,<br/>the global object or a module export"]
    call["compiled JavaScript calls it<br/>this, arguments, new.target"] --> object
    object --> result["a value, or the exception marker<br/>with the thrown value pending"]
```

### Defining one

Each area of built-ins is one file in `src/runtime/builtins`. A native body is a Zig function of the runtime and one `NativeCall` — the function object called, `this`, the arguments and `new.target`, which is `undefined` for a plain call — that returns `Thrown!Value`, so a throw is a Zig error and a return is the call's value. `define.argument` reads an argument, giving `undefined` when the call passed fewer. A body that keeps state, such as a closure the specification makes, keeps it in the three slots of its function object, read with `define.slots_of`.

`define.zig` turns a body into a function object:

- `create_function` makes a plain function, with no [[Construct]] and no `prototype` property, as a method or an arrow function has. Calling it with `new` throws, as node's built-in methods do.
- `create_constructor` makes a constructor: [[Construct]] reaches the body with `new.target` set, its `prototype` property is non-writable, non-enumerable and non-configurable, the prototype's `constructor` points back, and its own [[Prototype]] is `Function.prototype` or a parent constructor, as a subclass has.
- Both give the function its `name` and `length` as non-writable, configurable properties, in that order of definition the specification gives, and `Function.prototype` as its [[Prototype]] unless a parent is given. A getter or setter is named `get x` or `set x`, and a symbol method `[Symbol.x]`, as the specification names them.
- `Function.prototype.toString` gives `function name() { [native code] }` for one, because its function object carries no source text.

### Installing one

Where a function sits decides how a program reaches it, and each place gives it the attributes node's or the specification's function has there:

- **On a prototype or a constructor**, with `define.method` (or `define_method` where the code needs the function it makes) or `define.symbol_method`, which defines a method keyed by a well-known symbol only when the executable keeps it, as `define.method` does, and `define_symbol_method` where the code needs the function it makes. Runtime code that looks a property up by a well-known symbol gets it from `runtime_state.well_known_symbol`, which names the symbol so the methods keyed by it are kept, and code that only defines a property keyed by it gets it from `well_known_symbol_value`. `define.method` defines the method only when the executable keeps it, which it does when the program or kept runtime code uses its name ([tree-shaking.md](tree-shaking.md)), so runtime code that looks a method up names it by a string literal, as `key_of(rt, "toJSON")` does. Its last argument is `@src()`, which tells its slot apart from those of other methods of the same name. Either way the method is a non-enumerable, writable, configurable data property, as built-in methods are. `define.accessor` makes an accessor property named by text, kept as a method is, with its getter and setter, and `define_getter` makes one for a key known only at run time, such as a symbol, and `define.named_value` (or `define_value` for a name known only at run time) puts a constant or an object with the attributes given, such as a constructor's non-writable constants.
- **On the global object**, with `global_object.define_global`: writable, configurable and not enumerable, as `Array` and `setTimeout` are. A global a Node.js module defines, such as `Buffer`, is defined the same way when that module runs, as [node-modules.md](node-modules.md#globals) explains.
- **As a module export**, when a native Node.js module fills its export cells, as the next section explains. The export binding holds the function object itself, so an import, a namespace property and a `require` result all give the one function.

The ECMAScript areas install at startup: each area file has an `install` function, and `registry.zig` calls every one in an order where each finds the intrinsics it builds on, the fundamental objects first, constructors after `Function.prototype`, iterators after `%IteratorPrototype%`. An area stores the objects other code needs, such as its prototype, as intrinsics with `define.set_intrinsic`, so the runtime reaches them without a property lookup a program could change.

An object class of its own, such as a Map's entries or a Date's time, goes in `object_layout.ObjectClass` with a layout struct after the four common object words. Its extra words may only be values, raw heap pointers or integers, so the collector needs no new tracing (see [garbage-collection.md](garbage-collection.md#objects)).

### Calling one

Compiled code and the runtime call every function through one signature, `CompiledFunction`, which [runtime-abi.md](runtime-abi.md#the-function-signature) gives: the runtime, the callee, `this`, the argument count and values, and `new.target`, all NaN-boxed words in registers. `define.native_code` wraps a native body into that signature at compile time: it gathers the call into a `NativeCall`, runs the body, and turns its result into the returned word, a thrown value becoming the exception marker with the value kept pending in the runtime, which compiled code checks after every call that can throw. So a built-in needs no entry in the runtime export table and no special case in compiled code: a call site reads the function object, and `invoke_code` runs the code address the object holds, a native body's wrapper or a compiled function's machine code. The stack check in [stack-limits.md](stack-limits.md) covers both, and a body that calls back into JavaScript, such as `Array.prototype.map` calling its callback, does so through `function.call`, which runs the same path again.

The runtime functions compiled code calls directly, such as `jsn_add` or `jsn_get_property`, are a different thing: they are not JavaScript functions, have no function object, and are named in the runtime image's symbol table for the linker, as [runtime-abi.md](runtime-abi.md#calling-the-runtime) explains.

### A Node.js module's functions

A native Node.js module, such as `node:timers` or `node:path/posix`, is implemented in Zig in `builtins/node-modules.zig`, and [node-modules.md](node-modules.md#native-modules) explains the module mechanism in full. Its functions reach a program as module exports: the module table in `src/lib/node-modules.zig` describes the module by its export names and dependencies, the compiler builds a module with one program cell per export, and when the module runs, its implementation fills each cell, with a function object it made with `define.zig`, a value from a dependency module, or a global function, as `node:timers` gives the global timer functions themselves. Because the cells are the module's bindings, a static import, a dynamic `import()` namespace and `require` all give the same function object, `node:timers` and `timers` are the one module, and an internal module stays reachable only from built-in modules. Embedded JavaScript is banned and none remains: every built-in module is native.

### Adding one

`registry.zig` lists the steps for adding an area. In short: write the native bodies in the area's file in `src/runtime/builtins`, make and install their functions with `define.zig` in its `install`, store intrinsics other code needs, and add its entry to `installers` in `registry.zig` after the areas it builds on, with its global names in `globals`, the areas that put properties on its objects in `requires`, and its intrinsics in `runtime_state.area_of`; `registry.test.zig` prints what to add when one is missing ([tree-shaking.md](tree-shaking.md)). A function for a Node.js module goes in `builtins/node-modules.zig` with its module's description in the table, as [node-modules.md](node-modules.md#adding-a-module) explains. Every function is unit tested in the `<area>.test.zig` beside its file, through the realm a test runtime builds, and covered by an example whose smoke test compares its output with node's, with the docs updated in the same change.

## Every area

| File in `src/runtime/builtins` | What it installs |
| --- | --- |
| `registry.zig` | Nothing of its own: `install_builtins` calls the `install` of each area the executable keeps, in order. |
| `define.zig` | Nothing of its own: the helpers every area makes functions and properties with. |
| `fundamental.zig` | `Object.prototype`, `Function.prototype`, the global object and `%ThrowTypeError%`, before anything else. |
| `global-object.zig` | `globalThis`, `NaN`, `Infinity` and `undefined`, and `define_global`, which puts each area's names on the global object. |
| `object.zig` | `Object`, its static functions and `Object.prototype`, with the `__proto__` accessor. |
| `function.zig` | `Function` and `Function.prototype`: `call`, `apply`, `bind`, `toString` and `Symbol.hasInstance`. |
| `eval.zig` | The global `eval`, which throws. |
| `symbol.zig` | `Symbol`, its registry, the well-known symbols and `Symbol.prototype`. |
| `error.zig` | `Error`, the native error types, `AggregateError` and `SuppressedError`. |
| `primitive.zig` | `String`, `Number`, `Boolean` and `BigInt` with their prototypes, the String iterator, and `Number`'s constants and predicates. |
| `string-methods.zig` | The rest of `String` and `String.prototype`, the Annex B HTML methods included. |
| `number-methods.zig` | `toFixed`, `toExponential`, `toPrecision`, `toLocaleString`, and `Number.parseInt` and `parseFloat`. |
| `bigint-methods.zig` | `BigInt.asIntN` and `BigInt.asUintN`. |
| `global-functions.zig` | `parseInt`, `parseFloat`, `isNaN`, `isFinite`, the URI functions, `escape` and `unescape`. |
| `math.zig` | `Math`. |
| `array.zig` | `Array` and every `Array.prototype` method. |
| `iterator.zig` | The iterator prototypes, the `Iterator` helpers, and the prototypes of generators, async generators and async functions. |
| `json.zig` | `JSON`, with `rawJSON` and `isRawJSON`. |
| `promise.zig` | `Promise` and its combinators. |
| `timer.zig` | Node's timer functions and `queueMicrotask`. |
| `console.zig` | Node's `console`. |
| `collections.zig` | `Map`, `Set`, `WeakMap`, `WeakSet`, `WeakRef` and `FinalizationRegistry`. |
| `disposable-stack.zig` | `DisposableStack`, `AsyncDisposableStack`, the iterator dispose methods and the stacks of `using` declarations. |
| `proxy-reflect.zig` | `Proxy` and `Reflect`. |
| `regexp.zig`, `regexp-legacy.zig` | `RegExp`, its prototype and its legacy static accessors. |
| `date.zig` | `Date`. |
| `typed-arrays.zig`, `typed-array-methods.zig`, `data-view.zig`, `atomics.zig` | The buffers, typed arrays, `DataView` and `Atomics`. |
| `node-native.zig` | Helpers native modules call directly: the platform name, the current directory, and the kind tag `util.types` reads. |
| `node-modules.zig` | The native Node.js modules: fills their export cells when they run, as [node-modules.md](node-modules.md#native-modules) explains. |
| `node-dom-exception.zig` | The `DOMException` and `QuotaExceededError` globals, node's `lib/internal/per_context/domexception.js`, as [node-modules.md](node-modules.md) describes. |
| `node-undici-websocket-events.zig` | undici's `ErrorEvent`, `MessageEvent`, `CloseEvent` and `createFastMessageEvent`, from its `lib/web/websocket/events.js`, as [event-target.md](event-target.md#errorevent-messageevent-and-closeevent) explains. |
| `node-internal-fixed-queue.zig` | `node:internal/fixed_queue`, node's `lib/internal/fixed_queue.js`: the ring buffers `events.on` keeps its unread events and waiting promises in, as [events.md](events.md#on) explains. |
| `node-primordials.zig` | `node:internal/primordials`: JavaScript's built-ins under node's primordial names, taken when the module evaluates. |
| `node-process-finalization.zig` | `node:internal/process/finalization`: `process.finalization`, translated from `lib/internal/process/finalization.js`. |
| `node-warnings.zig` | `node:internal/process/warning`: `process.emitWarning` and node's `'warning'` listener, translated from `lib/internal/process/warning.js`. |
| `node-diff.zig` | `node:internal/assert/myers_diff` and `node:internal/util/diff`: node's Myers diff and how it is printed. |
| `node-shared.zig` | The helpers the native globals modules share: classes with WebIDL's enumerable methods and accessors, WeakMap instance state, globals, and node's errors. `call_map` and `call_weak_map` call the native `Map` and `WeakMap` methods directly, as node's code calls them through primordials such as `SafeMap` and `WeakMapPrototypeGet`, so a program that changes `Map.prototype` does not change the modules' own state. |
| `node-event-target.zig` | `node:internal/globals/event-target`: node's `lib/internal/event_target.js`, the `Event`, `EventTarget` and `CustomEvent` globals and `NodeEventTarget`, as [event-target.md](event-target.md) explains. `node-internal-webidl.zig` is the part of node's `lib/internal/webidl.js` it calls. |
| `node-fetch.zig`, `node-fetch-headers.zig`, `node-fetch-formdata.zig`, `node-fetch-body.zig`, `node-fetch-response.zig`, `node-fetch-data-url.zig`, `node-fetch-formdata-parser.zig`, `node-webidl.zig` | `node:internal/globals/fetch`: undici's `Headers`, `FormData`, `Response`, bodies, MIME types and multipart parser, and the Web IDL conversions behind it, as [fetch.md](fetch.md) explains. |
| `node-abort.zig` | `node:internal/globals/abort`: the `AbortController` and `AbortSignal` globals, `aborted` and the transferable abort helpers, translated from `abort_controller.js` ([abort.md](abort.md)). |
| `node-navigator.zig` | `node:internal/globals/navigator`: the `navigator` and `Navigator` globals and the Web Locks API of `navigator.locks`. |
| `node-clone.zig` | `node:internal/globals/clone`: the `structuredClone` global, and `clone_for_message`, the serialization `postMessage` goes through, with node's transfer list checks and the `markAsUncloneable` mark. |
| `node-messaging.zig` | `node:internal/globals/messaging`: the `MessageChannel`, `MessagePort` and `BroadcastChannel` globals, which re-exports event-target's `NodeEventTarget`, and the message hook the event loop calls to deliver port messages and close events. The module also exports io.js's `markAsUncloneable`, `moveMessagePortToContext` and `receiveMessageOnPort` for `node:worker_threads`. |
| `node-webstorage.zig` | `node:internal/globals/webstorage`: the `Storage` class, the exotic object class `object.zig` dispatches a `Storage`'s internal methods to, and the `sessionStorage` and `localStorage` globals. |
| `node-compile-cache.zig` | `node:module`'s `constants`, `enableCompileCache`, `flushCompileCache` and `getCompileCacheDir`, which report the compile cache as disabled. |
| `node-module-hooks.zig` | `node:module`'s `registerHooks` and its `ModuleHooks` handle; the hooks are kept but never called. |
| `node-encoding.zig` | `node:internal/encoding` and `node:internal/globals/encoding`: `TextEncoder`, `TextDecoder`, `getEncodingFromLabel` and `getUtf8Decoder`, and the two globals, with `node-encoding-single-byte.zig`, `node-encoding-util.zig`, `node-encoding-binding.zig` and `node-i18n.zig`, as [encoding.md](encoding.md) explains. |
| `node-buffer-base64.zig` | `atob` and `btoa`, lib/buffer.js's, over the binding's `_atob` and `_btoa`. |
| `node-globals-process.zig` | `node:internal/globals/process`: the `process` global, its tick queue, streams and exit events. |
| `node-assert.zig` | `node:assert` and `node:assert/strict`: the `assert` and `strict` functions, every method, `AssertionError` and the `Assert` class. |
| `node-process-module.zig` | `node:process`: the `process` global as a module, with its own enumerable keys as named exports, read with realm.js's getOwn. |
| `node-async-hooks.zig` | `node:async_hooks`: `AsyncLocalStorage`, `AsyncResource`, `createHook` and the execution id functions, over the context machinery in `async-context.zig`, as [async-hooks.md](async-hooks.md) explains. |
| `node-diagnostics-channel.zig` | `node:diagnostics_channel`: channels, bound stores, `BoundedChannel` and tracing, as [diagnostics-channel.md](diagnostics-channel.md) explains. |
| `node-perf-hooks.zig` | `node:perf_hooks` and the performance globals: entries, marks and measures, observers, resource timing, timerify, event loop utilization and the histograms, as [perf-hooks.md](perf-hooks.md) explains. |
| `node-readline.zig` | `node:readline` and `node:readline/promises`: the interface classes, line splitting, terminal editing, history, completion, keypress decoding and the cursor functions, as [readline.md](readline.md) explains. |
| `node-tty.zig` | `node:tty`: `isatty`, `ReadStream` and `WriteStream`, the tty handle, colour depth and the cursor sequences, as [tty.md](tty.md) explains. |
| `node-string-decoder.zig` | `node:string_decoder`: `StringDecoder` over split chunks in every encoding. |
| `node-timers-promises.zig` | `node:timers/promises`: promise timers, the interval async iterator and the scheduler. |
| `node-events.zig` | `node:events`: `EventEmitter`, `once`, `on`, `addAbortListener` and the listener helpers ([events.md](events.md)). |
| `node-sea.zig` | `node:sea`: `isSea` and the asset functions, which throw outside a single executable application. |
| `node-trace-events.zig` | `node:trace_events`: `createTracing`, its `Tracing` objects and `getEnabledCategories`. |
| `node-v8.zig` | `node:v8`: the heap, space, code and C++ heap statistics measured on jsn's heap, `cachedDataVersionTag`, `setFlagsFromString`, `DefaultSerializer`, `DefaultDeserializer`, `serialize`, `deserialize`, `promiseHooks`, `queryObjects`, `GCProfiler`, `isStringOneByteRepresentation`, `startupSnapshot` and the heap snapshots, as [v8.md](v8.md) explains. |
| `node-v8-serdes.zig` | node's `internalBinding('serdes')`: the `Serializer` and `Deserializer` classes, with V8's wire format written and read natively, as [v8.md](v8.md#serializer-and-deserializer) explains. |
| `node-ipc-serdes.zig` | node's `internalBinding('ipc_serdes')`: the advanced IPC channel's framing and host objects over `node-v8-serdes.zig`'s classes, as [worker-threads.md](worker-threads.md) explains. |
| `node-package-json.zig` | `module.findPackageJSON`, with the package.json reading, caching and searching node's C++ does and the parts of node's ES module resolver it calls. |
| `node-esm-resolve.zig` | The `"exports"` and `"imports"` fields of a package.json, as node's ES module resolver reads them, for a specifier worked out as the program runs. |
| `node-cjs-resolve.zig` | The file resolution of node's CommonJS loader, for `require` and `require.resolve` of a name worked out as the program runs and the hint in the errors of node's ES module resolver. |
| `node-worker-threads.zig` | `node:worker_threads` for the main thread: its constants, the environment data, `postMessageToThread`, and the exports it takes from `node-messaging.zig`, `node-internal-buffer.zig` and `node-navigator.zig`. |
| `node-querystring.zig` | `node:querystring`: `parse`, `stringify`, `escape`, `unescape` and `unescapeBuffer`. |
| `node-fs.zig` | `node:fs` and `node:fs/promises`: the file operations in their three forms, `Stats`, `Dirent`, `Dir`, `FileHandle`, the file streams, `Utf8Stream`, `constants`, `glob` and watching. |
| `node-net.zig` | `node:net`: `Server`, `Socket`, `BlockList`, `SocketAddress`, the connect and listen paths and the poll hook, as [networking.md](networking.md) explains. |
| `node-net-core.zig` | IP address parsing and formatting and the `BlockList` rule logic, as pure functions over byte arrays. |
| `node-http.zig` | `node:http` and `node:https`: the server, client, agent and message classes over `node:net` sockets, as [http.md](http.md) explains. |
| `node-http-core.zig` | The HTTP/1.1 message parser and serializer: head parsing, body framing, chunked coding and header validation, as pure functions over byte buffers. |
| `node-os.zig` | `node:os`: the identity functions, the processor, memory and network readings, `userInfo`, the constants tables and process priority. |
| `node-util-types.zig` | `node:internal/util/types`: the checks of what kind of built-in object a value is. |
| `node-debounce.zig` | `node:internal/util/debounce`: `util.debounce`. |
| `node-throttle.zig` | `node:internal/util/throttle`: `util.throttle`. |
| `node-errors.zig` | `node:internal/errors`: lib/internal/errors.js translated, with the coded error classes made from `node-errors-codes.zig` and `node-errors-messages.zig`, hideStackFrames, the exception classes, and the validators of lib/internal/validators.js. |
| `node-mime.zig` | `node:internal/mime`: `util.MIMEType` and `util.MIMEParams`. |
| `node-typescript-decorators.zig` | `node:internal/typescript-decorators`: the helpers a decorated TypeScript class calls. |
| `node-comparisons.zig` | `node:internal/util/comparisons`: deep equality for `node:util` and `node:assert`. |
| `node-commonjs.zig` | `node:internal/commonjs`: the CommonJS loader, `Module`, `createRequire`, `isBuiltin` and `builtinModules`. |
| `node-parse-args.zig` | `node:internal/util/parse_args/parse_args`: `util.parseArgs`. |
| `node-parse-args-utils.zig` | `node:internal/util/parse_args/utils`: the option-reading helpers of `util.parseArgs`. |
| `node-url.zig` | `node:internal/globals/url` and `node:url`: the `URL`, `URLSearchParams` and `URLPattern` classes and the module functions, as [url.md](url.md) explains. |
| `node-url-parser.zig` | The WHATWG URL parser, host parser, punycode and percent encoding the URL classes run on. |
| `node-url-pattern.zig` | The URL pattern compiler: a component pattern to a regular expression source and its group names. |
| `node-util.zig` | `node:util`: `inspect`, `format`, `promisify`, `callbackify`, `deprecate`, `styleText` and the rest. |
| `node-uv-errors.zig` | libuv's error table, with each name's message and code on Linux, macOS and Windows, for `util.getSystemErrorName`, `getSystemErrorMap` and `getSystemErrorMessage`. |
| `node-buffer-binding.zig` | `node:internal/buffer-binding`: the slices, writes, compare, copy, fill, search and swap helpers of `node:buffer`. |
| `node-internal-buffer.zig` | `node:internal/buffer`: `FastBuffer` and the number reads and writes on `Buffer.prototype`. |
| `node-buffer-module.zig` | `node:buffer`: `Buffer`, `constants`, `transcode`, `isUtf8`, `isAscii` and `isLatin1`. |
| `node-path.zig` | `node:path`: the POSIX and Windows path functions, `path.posix` and `path.win32`. |
| `node-crypto.zig` | `node:internal/globals/crypto` and `node:crypto`: the Web Crypto classes and the module surface, as [crypto.md](crypto.md) explains. |
| `node-crypto-core.zig` | The algorithm core: hashes, HMAC, key derivation, AES, the cipher modes and ChaCha20-Poly1305 as pure functions over byte slices. |
| `node-dgram.zig` | `node:dgram`: `createSocket` and the `Socket` class, a translation of node's `lib/dgram.js` and `lib/internal/dgram.js`, as [dgram.md](dgram.md) explains. |
| `node-udp-wrap.zig` | The UDP handle under `node:dgram`, what node's `udp_wrap.cc` and libuv do, serviced by `node-net.zig`'s poll hook, as [dgram.md](dgram.md) explains. |
| `node-http2.zig` | `node:http2`: evaluates the module and makes core.js's top-level symbols, as [http2.md](http2.md) explains. |
| `node-http2-util.zig` | `node:http2`: node's `lib/internal/http2/util.js` and the session-less part of `internalBinding('http2')`, as [http2.md](http2.md) explains. |
| `node-http2-compat.zig` | `node:http2`: node's `lib/internal/http2/compat.js`, `Http2ServerRequest` and `Http2ServerResponse`, as [http2.md](http2.md) explains. |
| `node-http2-stream.zig` | `node:http2`: the Http2Stream classes of `core.js` and the parts of `stream_base_commons.js` they use, as [http2.md](http2.md) explains. |
| `node-http2-session.zig` | `node:http2`: the session classes and callbacks of `core.js`, as [http2.md](http2.md) explains. |
| `node-http2-server.zig` | `node:http2`: `Http2Server`, `connect`, `createServer` and the SETTINGS functions of `core.js`, as [http2.md](http2.md) explains. |
| `node-http2-binding.zig` | `node:http2`: the Http2Session and Http2Stream handles, what node's `src/node_http2.cc` does, as [http2.md](http2.md) explains. |
| `node-nghttp2.zig` | The HTTP/2 protocol engine under `node:http2`, what nghttp2 1.71.0 does, as [http2.md](http2.md) explains. |
| `node-dns.zig` | `node:dns` and `node:dns/promises`: lookup, the typed queries, the `Resolver` class and the module surface, as [dns.md](dns.md) explains. |
| `node-dns-core.zig` | The DNS wire format: building a query, reading a response and decoding each record type, the hosts and resolver configuration readers, as pure functions over byte slices. |
| `node-sqlite.zig` | `node:sqlite`: the `DatabaseSync`, `StatementSync` and `Session` classes, `constants`, `backup`, file persistence and sessions, as [sqlite.md](sqlite.md) explains. |
| `node-test.zig` | `node:test`: registration, hooks, contexts, mock, snapshot, `run` and the reporters, as [test.md](test.md) explains. |
| `node-sqlite-core.zig` | The SQLite engine: SQL parsing and execution and the database file format as pure functions over the standard library. |
| `node-zlib.zig` | `node:zlib`: the compression functions and stream classes, `constants`, `codes`, `crc32`, `crc32c` and the ZIP archive classes, as [zlib.md](zlib.md) explains. |
| `node-zlib-core.zig` | The deflate, gzip and zstd core: checksums, the deflate encoder, the inflate decoder and the frame wrappers as pure functions over byte slices. |
| `node-brotli-core.zig` | The brotli core: a full decoder and an encoder writing uncompressed meta-blocks. |
| `node-zip-core.zig` | The ZIP archive core: parsing an archive and writing one, with ZIP64. |
| `node-zlib-constants.zig` | The `constants` table of `node:zlib`, in node's order. |
| `node-stream.zig` | `node:stream`, `node:stream/promises` and `node:stream/consumers`: the stream classes, pipeline, finished, compose and the consumers, as [streams.md](streams.md) explains. |
| `node-web-streams.zig` | `node:internal/globals/web-streams` and `node:stream/web`: the Web Streams classes, `Blob` and `File`, and the object URL registry, as [streams.md](streams.md) explains. |
| `uint8-base64.zig` | `Uint8Array.fromBase64`, `fromHex`, and `toBase64`, `setFromBase64`, `toHex` and `setFromHex` on its prototype. |

## Well-known symbols

The well-known symbols are made once, when the runtime starts, and kept in `Runtime.symbols`, indexed by `runtime_state.WellKnownSymbol`. Adding one takes three lists kept in the same order: the enum in `runtime-state.zig`, its description in `realm.zig` (`Symbol.dispose`) and its property name on `Symbol` in `builtins/symbol.zig` (`dispose`). A comptime check in each file fails the build when the lengths differ. New symbols go at the end, after `unscopables`, which is also where node lists `dispose` and `asyncDispose` among `Symbol`'s properties.

## Error.isError

`Error.isError` in `builtins/error.zig` answers from the object class: every error object, from an error constructor, a subclass's `super` call or the runtime, is of class `error`, which is the specification's [[ErrorData]] slot. So an object made with `Object.create(Error.prototype)` is not one, an error whose prototype was changed still is, and a proxy of an error is not, as in the specification.

## SuppressedError

`SuppressedError` is in `builtins/error.zig`, made like the other error constructors but with the arguments `(error, suppressed, message)` and no options. Its `error` and `suppressed` properties are own, non-enumerable data properties, defined after `message`, so its own keys come out in node's order. `create_suppressed_error` makes one from Zig with V8's message, `An error was suppressed during disposal`, for `DisposableStack`.

## DisposableStack, AsyncDisposableStack and the iterator dispose methods

`builtins/disposable-stack.zig` holds `DisposableStack`, `AsyncDisposableStack`, `Iterator.prototype[Symbol.dispose]` and `AsyncIterator.prototype[Symbol.asyncDispose]`. The two constructors share their code: each method body is made at compile time from a `Flavor` (the object class, the name and the intrinsic prototype). A stack is an object of class `disposable_stack` or `async_disposable_stack` with two words: `resources`, an internal array of three values for each resource (a `resource_kind`, the value and the function to call), and `disposed`, 0 or 1. A block with `using` declarations disposes of its values through the same code, as [using-declarations.md](using-declarations.md) explains.

- **Adding.** `use` reads the value's `[Symbol.dispose]` method once, when it is added, and keeps it, so changing the method later changes nothing. `null` and `undefined` add nothing. `adopt` keeps the value and its callback, `defer` only the callback. Each checks the receiver first, then whether the stack is disposed (a `ReferenceError` in V8's words), then the argument.
- **Disposing.** `dispose`, which is also `[Symbol.dispose]` (the same function, as in node), marks the stack disposed, takes the array and calls the resources from last to first: a `use` resource as `method.call(value)`, an `adopt` one as `callback(value)` and a `defer` one as `callback()`. When a call throws, disposing goes on, and each later error becomes a `SuppressedError` whose `error` is the new error and whose `suppressed` is what was thrown before, so the newest error is outermost. Disposing a disposed stack does nothing.
- **Moving.** `move` gives the array to a new stack whose prototype is always `%DisposableStack.prototype%`, even for a subclass, and leaves the old stack disposed without disposing of anything.
- **Messages.** A callback that is not callable gives V8's `x is not a function`, with the value written by `inspect.append_side_effect_free_string` (V8's NoSideEffectsToString: a string without quotes, `{}` as `#<Object>`, an array as `[object Array]`), not the quoted form other messages use.

**AsyncDisposableStack.** `use` reads `[Symbol.asyncDispose]` and, when the value has none, `[Symbol.dispose]`, kept as a `sync_method` resource: calling it gives a promise of `undefined`, or a rejected one when it throws, as the closure the specification makes does. `use(null)` and `use(undefined)` add a resource with no method, which only makes disposing await once at the end if nothing else awaited (the specification's needsAwait and hasAwaited). `disposeAsync`, also `[Symbol.asyncDispose]`, returns a promise and runs DisposeResources as a loop that can stop and pick up again: its progress (the promise, the resources, how many are left, the error so far and the two flags) is in an internal array, `continue_async_dispose` calls resources until one returns, then awaits that value with `PromiseResolve` and `perform_then`, and the fulfill and reject closures hold the array and call it again. So each await takes the same microtask turns as node's. A receiver that is not an `AsyncDisposableStack` rejects the promise rather than throwing. V8 says `already-disposed DisposableStack` for both kinds, and jsn copies it.

`Iterator.prototype[Symbol.dispose]` reads the iterator's `return` method and calls it with no arguments when there is one, then returns `undefined`. `AsyncIterator.prototype[Symbol.asyncDispose]` calls `return` with one `undefined` argument and returns a promise that fulfills with `undefined` once what `return` gave has settled. A `return` that is not callable gives V8's `'x' returned for property 'return' of object 'y' is not a function`.

## The console

`console.zig` installs Node's `console` and the `Console` class, and [node-modules.md](node-modules.md#nodeconsole) explains the module and the class. `log`, `info`, `debug` and `dirxml` write to standard output, and `error`, `warn` and `trace` to standard error. `assert`, `dir`, `table`, `group`, `groupCollapsed`, `groupEnd`, `count`, `countReset`, `time`, `timeLog`, `timeEnd`, `clear`, `profile`, `profileEnd`, `timeStamp`, `context` and `createTask` work as in Node.

- **Formatting.** `format_arguments` is Node's `util.format`: when the first argument is a string, its `%s`, `%d`, `%i`, `%f`, `%j`, `%o`, `%O`, `%c` and `%%` directives take the next arguments, then every argument left follows after a space, strings as they are and anything else through `inspect`.
- **One write.** Each call builds its whole text in memory and writes it with one write call, every line indented by the console's open groups. A console's counts, timers, colour mode and indentation are its own properties, keyed as Node keys them, and its inspect options are in a `Map` in the shared console state, an intrinsic JavaScript code cannot reach. A method copy holds its console in its first slot, so a detached method writes to its own console; a method from `Console.prototype` takes the console from `this`.
- **Failed writes.** Node ignores a failed write to standard output while the entry module and its microtasks run. Once the event loop runs callbacks, a failed write after an earlier one prints Node's unhandled `'error'` event text to standard error and ends the program with exit code 1. `note_failed_write` keeps that rule.
- **Tables.** `console.table` draws Node's box table, with each column as wide as its widest cell, counted by `display_width` in `inspect.zig` as node's `getStringWidth` does.

## Errors

`error.zig` makes each error constructor from one body. A call makes an object of class `error` from `new.target`'s prototype, defines `message` when one is given, `cause` when the options object has one, and the `stack` accessor that [values-and-objects.md](values-and-objects.md#errors) explains. `AggregateError` also defines `errors` from an iterable. `Error.captureStackTrace` gives any object the same `stack` accessor. `Error.prototype.toString` gives `name: message`, with the defaults `Error` and the empty string.

## Strings

`primitive.zig` holds the `String` constructor, `String.prototype`'s `toString` and `valueOf`, and the String iterator, which steps by code point. `string-methods.zig` holds the rest. Each method copies the string's UTF-16 units and works on the copy.

- **RegExp methods.** `match`, `matchAll`, `replace`, `replaceAll`, `search` and `split` call the argument's `Symbol.match` and the other symbol methods when it is an object that has them, as the specification says, so a RegExp handles its own case. A primitive argument is never asked, so a `Symbol.replace` added to `Number.prototype` or `String.prototype` is not looked up (`delegate`). Otherwise `match`, `matchAll` and `search` make a new RegExp from the argument and call its method, while `replace`, `replaceAll` and `split` search the units for the string directly.
- **Case.** `toUpperCase` and `toLowerCase` use the full Unicode mappings of [values-and-objects.md](values-and-objects.md#unicode-tables), with the Final_Sigma rule for capital sigma. The `toLocale` forms do the same, because jsn has no locale data.
- **localeCompare** compares as `Intl.Collator` does. [intl.md](intl.md) explains the collation.
- **normalize** runs full decomposition, canonical ordering and, for NFC and NFKC, canonical composition over the tables in `unicode-normalization.zig`, computing Hangul syllables instead of listing them. Lone surrogates pass through as starters.

## Math

`math.zig` takes most functions from Zig's `std.math` and float builtins, which compile into a freestanding image. `Math.cosh` and `Math.exp` follow fdlibm, as V8 does, because `std.math` gives a different last bit for some arguments, such as 1. `Math.round` rounds ties toward +Infinity and keeps -0, `max` and `min` order -0 below +0, and `hypot` lets Infinity win over NaN.

`Math.random` runs xorshift128+ over two words of the runtime state and returns the top 53 bits of each step as a number in [0, 1). `realm.zig` seeds the state from the platform's random source when the runtime starts.

## Global functions

`parseInt` and `parseFloat` are the same function objects as `Number.parseInt` and `Number.parseFloat`, which `number-methods.zig` makes first. Both skip leading white space and line terminators and read the longest prefix that forms a number. `encodeURI`, `encodeURIComponent`, `decodeURI` and `decodeURIComponent` percent-encode the UTF-8 bytes of each code point with uppercase hex, throw a `URIError` for a lone surrogate or a malformed escape, and keep the escapes of reserved characters when decoding with `decodeURI`. `escape` and `unescape` follow Annex B, with `%uXXXX` above 255.

## Arrays

Every `Array.prototype` method in `array.zig` works on any array-like `this` through property reads and writes, as the specification writes it, and keeps holes. `sort` and `toSorted` collect the elements and run a stable merge sort with a scratch copy, putting `undefined` last and leaving holes at the end. `flat` counts its depth of nesting as the runtime's own recursion, so very deep nesting throws a `RangeError` (see [stack-limits.md](stack-limits.md)). `map`, `filter`, `slice`, `splice`, `concat`, `flat` and `flatMap` make their result with ArraySpeciesCreate and write each element with CreateDataPropertyOrThrow, so a species constructor whose object can't take an element makes them throw a `TypeError`; `Array.from` and `Array.of` on another constructor do the same. `object.is_array_or_throw` is IsArray as the specification writes it, throwing on a revoked proxy, and the built-ins that call `? IsArray` use it, where `object.is_array` answers false. `push` appends in place only through `array.set_element_fast`, which refuses when a prototype has the index (a setter there must run) or the array is frozen, and with no items it still sets the length.

`Array.fromAsync` runs its body, `from_async_closure`, as an async function: `array_from_async` makes a native closure and starts it with `async_function.start_async_function`, which returns the promise and lets the body call `async_function.await_value` the way compiled code awaits. The body follows the specification's steps one for one. It reads `Symbol.asyncIterator`, then `Symbol.iterator` (wrapped as an async-from-sync record), and otherwise takes the array-like path, awaiting each element and each mapped value. `from_async_iterate` builds the result with Construct on `this` when it is a constructor, and closes the iterator with `iteration.close_on_throw` when the map function throws, an await rejects or a property can't be defined.

## JSON

`json.zig` parses with its own recursive-descent parser over the string's units, which builds ordinary objects with CreateDataProperty and arrays, then walks the result with the reviver from the leaves up. `parse_value` counts each level of nesting as the runtime's own recursion. `JSON.stringify` keeps a stack of the objects it is inside and throws a `TypeError` on a cycle, reads the replacer as a function or a property list, and takes up to ten units of indent. The reviver walk and `serialize_object` read an object's enumerable string keys once, through `enumerable_string_keys`, before any reviver, getter or replacer runs, as EnumerableOwnProperties does, so a key deleted on the way is still visited. Strings are quoted with the escapes JSON needs, and lone surrogates are written as `\uXXXX` escapes.

With a reviver, the parser also makes a JSON Parse Record for each value, as the JSON.parse source text access proposal that node ships describes, so the reviver's third argument can give the source text of a primitive. `Parser.recording` turns this on and `Parser.last_record` holds the record of the value parsed last. A record is a four-element array (`create_parse_record`, read with `record_part`): the value, the source text of a primitive cut from the input with `string.substring`, the records of an array's elements and a null-prototype object from each member name to its record, where the last member of a name wins. `internalize` gives the reviver a fresh context object and, only while the property's value is still the one parsed (SameValue), adds `source` for a primitive and hands each child its record. A value the reviver or a getter replaced gets no records below it. The records are arrays rather than Zig memory, so the collector sees them through the parser's locals.

## Functions and eval

`Function.prototype.toString` returns the source text of a compiled function or class when its `FunctionInfo` carries it, and `function name() { [native code] }` for anything else, a class constructor included, since ECMA-262 asks a function without source text for a string with the syntax of a NativeFunction. `__native_function_name` in `builtins/function.zig` keeps the name only when it reads as NativeFunction's PropertyName, with an optional `get ` or `set ` before it: an IdentifierName, checked against the ID_Start and ID_Continue tables of `unicode-properties.zig`, or a computed name in brackets such as `[Symbol.iterator]`, which `__is_bracketed_name` checks; any other name, such as `a b` from a computed key, is left out, giving `function () { [native code] }`. Lowering never embeds source today, so every compiled function gets one of the placeholders (see [runtime-abi.md](runtime-abi.md#things-to-know)). `bind` makes a bound function object, and `apply` reads its argument list with CreateListFromArrayLike.

The `Function` constructors and the global `eval` throw an `EvalError`, because jsn never compiles code at run time. [runtime.md](runtime.md#eval-and-function) gives the messages.

## Symbols

`Symbol.for` keeps its registry in the runtime state as a list of key and symbol pairs and looks a key up by walking the list, so a program that registers many symbols pays a linear search for each lookup. `Symbol.keyFor` walks the same list.

## Iterator helpers

`map`, `filter`, `take`, `drop` and `flatMap` return an object of class `iterator_helper` that holds the helper's closure as ordinary words: the underlying iterator record, the callback, `flatMap`'s inner iterator, the remaining count for `take` and `drop`, the counter it passes to the callback, and a state that plays the part of the specification's generator state. Its `next` and `return` run one step of the helper directly, with no coroutine. `reduce`, `toArray`, `forEach`, `some`, `every` and `find` consume the iterator at once. `Iterator.from` wraps an iterator that doesn't inherit from `%Iterator.prototype%` in a `wrap_for_valid_iterator` object. `Iterator.concat` checks every argument is an object with a callable `Symbol.iterator` method up front and keeps the method and iterable pairs in an array, then its helper opens each iterable only when the one before it is done. A `next` that throws closes the iterator it came from, as V8 does, and `return` closes only the iterator that is open. A helper that never ran is set to completed before `return` closes its iterator, but one suspended after a value stays executing while the close runs, so the iterator's `return` method can't call back into the helper's `next` or `return` without a TypeError. `drop` skips values with `iteration.step_skipping_value`, which calls `next` and reads `done` but never the result's `value`.

## Map, Set, WeakMap and WeakSet

`collection-table.zig` holds the table behind all four, and `builtins/collections.zig` the constructors, prototypes, iterators, `Map.groupBy` and the ES2025 Set methods.

A collection object has four words after the common ones, and a fifth for the table:

| Word | Holds |
| --- | --- |
| `entries` | a value array of key and value pairs, in insertion order |
| `used` | the pairs written so far, deleted ones included |
| `size` | the live entries |
| `index` | a byte array cell holding the hash index, or 0 before the first entry |
| `active_iterators` | the iterators and `forEach` loops running over the collection |

A Set stores each value as a key and ignores the value half of the pair.

```mermaid
flowchart LR
    subgraph index["Hash index: u32 slots"]
        s0["0: free"]
        s1["1: entry 2"]
        s2["2: entry 0"]
        s3["3: entry 1, deleted"]
    end
    subgraph entries["Entries: key, value pairs in insertion order"]
        e0["0: 'a', 1"]
        e1["1: EMPTY, undefined"]
        e2["2: 'c', 3"]
    end
    s2 --> e0
    s3 --> e1
    s1 --> e2
```

**The index.** An open-addressing hash table with linear probing. Each slot is a `u32` holding an entry position plus one, or 0 when free. Its size is a power of two, at least 8, and at least four times the entries it was built for, so it stays under half full. `rebuild_index` makes a new one when an insert would take it past half full.

**Hashing.** Keys compare with SameValueZero, so the hash agrees with it: every NaN hashes the same, `-0` the same as `+0`, a string by its contents (`string.hash_of`), a BigInt by its number value, and anything else, objects and symbols included, by the bits of the value itself. That last rule uses the object's address, which works because the collector never moves a cell.

**Deleting.** `remove` writes the special EMPTY value over the key and `undefined` over the value, and leaves the index slot where it is. Probing walks past it, because the slot still points at a position, and `find` skips any position whose key is EMPTY. Iterators skip EMPTY keys too.

**Compacting.** When the entries array is full and more than half of the pairs written are deleted, `__reserve` drops the deleted pairs and rebuilds the index. It compacts only when `active_iterators` is 0, because an iterator holds a position in the entries array, and moving the pairs would make it skip or repeat entries.

**Iterators.** A Map or Set iterator holds the collection, a position and a kind (keys, values or entries). Creating one raises `active_iterators`, and it is lowered when `next` runs off the end. `forEach` and the Set methods that loop raise it for the length of the loop. Because iteration is by position, an entry added during iteration is seen, and one deleted before the iterator reaches it is not, as the specification asks.

An iterator that is never run to the end, for example one a `for...of` loop leaves with `break`, never lowers the count, because Map and Set iterators have no `return` method and nothing lowers it when the iterator is collected. From then on that collection's deleted pairs are never dropped: `__reserve` grows the entries array instead, and `clear` empties the pairs without resetting `used`. A collection used as a queue after such a loop keeps growing.

**`getOrInsert` and `getOrInsertComputed`.** `Map` and `WeakMap` have both. They look the key up first and return its value when it is there. `getOrInsertComputed` checks its callback is callable before the lookup (a `WeakMap` checks the key can be held weakly before that), calls it with the key alone, then sets the key to the result even when the callback already set it, as the proposal asks.

**`clear`.** Marks every pair EMPTY. When no iterator runs, it also resets `used` to 0 and empties the index; otherwise running iterators keep their position and see entries added later.

**The weak kinds.** WeakMap and WeakSet use the same table. The collector treats their entries as ephemerons and clears dead ones, as [garbage-collection.md](garbage-collection.md#weak-references-and-finalization) explains. The comment at the top of `builtins/collections.zig` still says the weak kinds hold their keys strongly because the collector has no ephemeron pass; that is out of date.

## Proxy

`proxy.zig` holds the Proxy exotic object and its thirteen internal methods, and `builtins/proxy-reflect.zig` the `Proxy` constructor, `Proxy.revocable` and `Reflect`.

A proxy object has two words after the common ones: `target` and `handler`. `create` copies the target's callable and constructor flags onto the proxy, so a proxy of a function can be called. Revoking sets both words to null.

`object.zig` and `function.zig` switch on the object class, and their `.proxy` cases call `proxy.zig`. Each internal method:

1. Calls `get_trap`, which throws a `TypeError` for a revoked proxy, reads the trap from the handler with an ordinary property get, and throws if it is neither callable nor `undefined` or `null`.
2. With no trap, does the same operation on the target, through `object.zig`, so a chain of proxies with no traps is a chain of Zig calls.
3. With a trap, calls it through `function.call` and checks the result against the target's invariants, as section 10.5 lists for each method. A broken invariant throws a `TypeError` naming the trap, with V8's message.

A call through a trap goes through `invoke_code` and its stack check, but forwarding to a target with no trap doesn't, so a very long chain of proxies with no traps is not covered by the checks in [stack-limits.md](stack-limits.md).

## ArrayBuffer, typed arrays and DataView

| File | What it does |
| --- | --- |
| `typed-array-buffer.zig` | The ArrayBuffer and SharedArrayBuffer layout, allocation, detaching and resizing. |
| `typed-array-elements.zig` | The twelve element types, their sizes, and the conversion between numbers and raw bytes in either byte order. |
| `typed-array-object.zig` | The typed array layout, bounds and length rules, and the integer-indexed exotic object's internal methods. |
| `builtins/typed-arrays.zig`, `builtins/typed-array-methods.zig` | The constructors, `%TypedArray%` and its prototype methods. |
| `builtins/data-view.zig` | DataView. |
| `builtins/atomics.zig` | Atomics. |

**Buffers.** A buffer object holds `data`, a byte array cell with the bytes after its 8-byte header, or 0 when the buffer is empty or detached; `byte_length`; `max_byte_length`; and flags for resizable, detached and shared. A buffer is limited to 4 GiB; a larger length throws `RangeError: Array buffer allocation failed`.

A resizable buffer allocates all `max_byte_length` bytes when it is created, so its data never moves and every view keeps one data address. `resize` only changes `byte_length`. Shrinking zeroes the bytes it drops, so growing again reads zeros, as the specification asks. Detaching (`transfer`) drops the data cell and sets both lengths to 0.

A program runs on one agent, so a SharedArrayBuffer is an ordinary buffer that is never detached and only grows, and Atomics operations are ordinary reads and writes. `Atomics.wait` can never be woken by another agent, so it returns `"timed-out"` at once when the value matches, without waiting for the timeout. `waitAsync` puts its promise on the agent's waiter list (`atomics_waiter_list`, four words a waiter: buffer, byte index, promise and timer), which only `notify` on this agent wakes, fulfilling the promise with `"ok"`. A finite timeout also starts an unreferenced timer, as node's does not keep the program running, whose callback `wait_timed_out` takes the waiter off the list and fulfills it with `"timed-out"`; `notify` stops the timer of each waiter it wakes.

**Typed arrays.** A typed array holds its `buffer`, `byte_offset`, `array_length`, an element type and a length-tracking flag. A view made on a resizable buffer without a length tracks the buffer: its length is worked out from the buffer's current `byte_length` each time. `is_out_of_bounds` and `length_of` implement IsTypedArrayOutOfBounds and TypedArrayLength, so a view whose buffer shrank below it reads as length 0.

Elements are read and written as raw bits through `load_element_bits` and `store_element_bits`, in little-endian order, the order of both targets. `number_to_bits` and `bits_to_number` do NumericToRawBytes and RawBytesToNumeric, with modular integers for the integer types, clamping for `Uint8ClampedArray` and Float16 conversion. BigInt64 and BigUint64 store the 64-bit pattern the caller computed with `BigInt.asIntN` or `asUintN`. The value goes through `primitive.to_bigint`, the full ToBigInt, which first turns an object into a primitive with its `valueOf` or `Symbol.toPrimitive`, so a typed array, DataView or Atomics store of an object calls it once, before any bounds check. `%ArrayIteratorPrototype%.next` reads its index before the length and, over a typed array, throws a `TypeError` when the view has gone out of bounds or its buffer is detached, rather than reading the `length` getter's 0. DataView uses the same functions with the byte order the call asks for.

**Base64 and hex.** `uint8-base64.zig` adds the six methods while `typed-arrays.zig` makes `Uint8Array`, so they sit after `BYTES_PER_ELEMENT` as in V8. They read the string's Latin-1 or UTF-16 units directly. Encoding writes Latin-1 text. `decode_base64` is the specification's FromBase64 with one difference that V8 has: where the specification stops as soon as the target of `setFromBase64` is full, V8 reads on. A whole chunk of 4 digits that doesn't fit ends the decode at the last chunk that did, but a bad character, a bad `=` or a bad last chunk met before that is still a SyntaxError, and trailing whitespace counts as read. The `setFrom` methods write the bytes decoded before an error, then throw. `fromBase64` and `fromHex` always make a plain `Uint8Array`, even when a subclass calls them. A receiver that is a typed array of another type is named `undefined` in the TypeError, which is what V8 writes.

```mermaid
flowchart TD
    A[Skip whitespace] --> B{End of input?}
    B -- yes --> C{Partial chunk?}
    C -- no --> D[Return all read]
    C -- yes --> E{lastChunkHandling}
    E -- stop-before-partial --> F[Return read so far]
    E -- strict, or 1 digit --> G[SyntaxError]
    E -- loose --> H{Bytes fit?}
    H -- no --> F
    H -- yes --> D
    B -- no --> I{Character}
    I -- "=" --> J[Check padding, then fit] --> D
    I -- digit --> K[Add to chunk] --> L{4 digits?}
    L -- no --> A
    L -- yes --> M{3 bytes fit?}
    M -- no --> F
    M -- yes --> N[Write them, mark read] --> A
    I -- other --> G
```

The integer-indexed exotic object methods in `typed-array-object.zig` return null for a key that isn't a canonical numeric string, so `object.zig` falls back to the ordinary method for other keys.

## Date and local time

`builtins/date.zig` holds `Date`. A Date object is a wrapper whose primitive is its time value: milliseconds since 1970-01-01T00:00:00Z, or NaN. Time values are limited to 100,000,000 days either side of the epoch.

**Local time.** `local_offset_milliseconds` gives the offset of local time from UTC at a given moment in the machine's time zone, which `builtins/host-time-zone.zig` finds and [intl.md](intl.md#the-machines-time-zone) explains. The offsets come from the same table `Intl.DateTimeFormat` uses, on every system.

`local_time` adds the offset. `utc_time` goes the other way, which needs the offset at a moment not yet known. It takes the offset of a day earlier, or the one after it when a change of the clocks came between, and checks it against the moment it gives. A local time that a change skips or repeats takes the offset from before the change, as V8 does: 02:30 on the day New York's clocks go forward is 03:30, and the 01:30 that comes twice is the first one.

**String forms.** `toString`, `toDateString`, `toTimeString` and `toUTCString` follow the specification's formats. The zone is written as `GMT+hhmm` with its long name in brackets, such as `(Australian Eastern Daylight Time)`. As in V8, the name is standard or daylight saving time by the date, but it is the name the zone has now, whatever the date.

The `toLocale` methods make an `Intl.DateTimeFormat` from their arguments and format with it, so they honour every option, in English for every locale. Without a `timeZone` option they write local time. [intl.md](intl.md#datetimeformat) explains the formatter.

**Parsing.** `Date.parse` and the constructor read the ISO format the specification defines with `parse_iso`, and otherwise the forms `toString` and `toUTCString` write, and similar ones, with `parse_legacy`. A date without a zone is local time, except an ISO date with no time, which is UTC, as the specification says.

## JSON.rawJSON

`JSON.rawJSON` and `JSON.isRawJSON` are in `builtins/json.zig`. `raw_json` checks its text with the same parser as `JSON.parse`: it must be one JSON primitive, a number, string, `true`, `false` or `null`, with no white space before or after it, so `{`, `[` and anything left over throw a `SyntaxError`. It makes a frozen object with no prototype and one property, `rawJSON`, of the object class `raw_json`, which is the specification's [[IsRawJSON]] slot, so `isRawJSON` reads the class and a look-alike object is not one. `serialize_property` writes such an object's `rawJSON` text as it is, at the step where it unwraps primitive wrappers, so a replacer or `toJSON` can return one. The object is frozen, so its `rawJSON` is still the text `raw_json` checked.

## Number formatting

`number-format.zig` converts numbers to strings and back, and `builtins/number-methods.zig` holds `toFixed`, `toExponential`, `toPrecision` and `toLocaleString`.

- **Number to string.** `shortest_digits` gets the fewest decimal digits that read back as the same number, with Zig's Ryu implementation in `std.fmt.float`. `format_number` lays them out as Number::toString says: plain digits when the decimal exponent is from -6 to 21, and exponent form outside that, so `1e21` and `1e-7` print with an exponent.
- **Other radixes.** `format_number_radix` follows V8's DoubleToRadixCString, writing fraction digits until the rest is shorter than half the distance to the next number, so `toString(2)` and the like give the same digits as node.
- **String to number.** `string_to_number` trims white space and line terminators, then reads the StringNumericLiteral grammar: `Infinity`, decimal literals checked by `is_decimal_literal` and read with `std.fmt.parseFloat`, and `0x`, `0o` and `0b` integers. Integers of any length round correctly to the nearest number, ties to even: past 64 bits, `__parse_integer_digits_wide` keeps the leading bits and a sticky bit for the rest.
- **`toFixed`, `toExponential`, `toPrecision`.** These need the exact decimal value of the number, not the shortest digits, so they compute with Zig's big integers: `round_scaled` gives round(number × 10^scale) exactly, ties rounding up, and the digits come from that. `significant_digits` searches for the exponent whose rounding gives the asked number of digits. A number just below a power of ten, such as 1e-21, which is stored as 9.99…e-22, can round to 1000… at one exponent and still give that many digits at the one below; `prefer_lower_exponent` takes the lower one, which lies closer, as the specification's choice of n and e asks.
- **`toLocaleString`.** Makes an `Intl.NumberFormat` from its arguments and formats with it, so every option works, in English for every locale. [intl.md](intl.md) explains the formatter.

## inspect

`inspect.zig` formats values the way node's `util.inspect` does. `console.log` uses it for every argument that isn't a string, the uncaught error report uses it, error messages use it to name values, and `node:util`'s `inspect` calls it with its options, of which it reads `depth` and `customInspect`.

```mermaid
flowchart TD
    value[/"a value"/] --> object{"an object?"}
    object -->|"no"| primitive["format_primitive"]
    object -->|"yes"| unwrap["unwrap proxies to the target,<br>without traps"]
    unwrap --> custom{"a util.inspect.custom<br>function on the target?"}
    custom -->|"yes"| call["call it on the value with<br>depth left, options, inspect"]
    call -->|"a string"| text["the text, indented"]
    call -->|"another value"| value
    call -->|"the value itself"| raw
    custom -->|"no"| raw["format_raw of the target,<br>inside Proxy(...) per proxy"]
```

The defaults are node's: depth 2, break length 80, compact 3, at most 100 array items and strings of at most 10,000 units. The functions follow node's own (`formatValue`, `formatRaw`, `reduceToSingleString`, `groupArrayElements` and so on), and keep node's names in their comments, so a difference from node can be traced to the matching step of node's code.

- **Cycles.** A `Context` keeps the objects being formatted. Meeting one again writes `[Circular *n]`, and the object it leads back to gets `<ref *n>` in front.
- **Layout.** Each object's entries are written into the output one per line, between `begin_entry` and `end_entry`, and `Entries` keeps where each one starts and ends. `reduce_to_single_string` then writes them again on one line when they fit in the break length and the object is within the compact levels. So a nested value's text is never copied from level to level, and the time to print a value grows with the length of its text. Arrays of more than six short items are laid out in aligned columns.
- **What it reads.** It reads own properties and the constructor name and `Symbol.toStringTag` through ordinary property gets, which can run getters on the prototype chain, so it can throw. It doesn't call getters of the value's own accessor properties; it writes `[Getter]`, `[Setter]` or `[Getter/Setter]` for them, as node does.
- **Custom inspection.** As node's `formatValue` does, `format_custom` looks for a function at `Symbol.for("nodejs.util.inspect.custom")` on every object, nested ones included, before it formats the object, and calls it with the depth left, the options and `util.inspect`. A string it returns is the text, with each line after the first indented to the entry, and any other value but the object itself is formatted in its place. It skips `util.inspect` itself and an object that is its constructor's `prototype`. The options are node's option names with their values, `stylize` and the caller's own keys, from `custom_options`. For a proxy, or an object that does not inherit from `Object`, which node treats as coming from another context, the options have no prototype and only primitive values. The third argument is `node:util`'s `inspect` once that module has loaded, and otherwise a native `inspect` function of the runtime. V8's own error messages call `inspect_without_custom`, so a custom method never runs inside a `TypeError`'s message.
- **Proxies.** A proxy is shown as its target inside `Proxy(...)`, once for each proxy in a chain, as node 26 does, and a revoked one as `<Revoked Proxy>`. The target is read directly, so no trap runs, and a custom inspect method is looked up on the target and called on the proxy.
- **Errors.** An error prints its stack, then its enumerable keys, then, as node's `formatError` adds them, its own non-enumerable `cause`, `errors` (only when it is an array, as on an `AggregateError`), `error` and `suppressed` (as on a `SuppressedError`). `error_extra_keys` finds them, and `format_raw` counts them before it decides that an error with no keys prints as its stack alone.
- **Error messages.** `append_side_effect_free_string` is V8's NoSideEffectsToString, which V8 uses for the value in `called on incompatible receiver` messages and some others: a string without quotes, a plain object as `#<Object>`, an array as `[object Array]`, a typed array as `[object Int8Array]`, an error as its name and message, and a function as its source text. Compiled functions keep no source, so a function is written as the same placeholder `Function.prototype.toString` gives, such as `function f() { [native code] }`, and a bound function as `function () { [native code] }`. The other error messages use `append_message_value`, which quotes strings.
- **Memory.** The text is built in memory from the runtime's system allocator, and running out of memory there ends the process.

Depth 2 keeps the recursion short, which is why `inspect` needs no stack check of its own. A custom inspect method runs JavaScript, whose calls the runtime's own call depth check guards.

## Tests

Each built-in area has a `<area>.test.zig` beside it that calls its native bodies through a test runtime, and `collection-table.test.zig`, `typed-array-*.test.zig` and `number-format.test.zig` test the files above directly. The examples in `examples/builtins` cover each area, and the smoke tests compare their output with node's.

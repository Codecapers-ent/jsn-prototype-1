# fetch and the classes node takes from undici

Node's `fetch`, `Headers`, `Request`, `Response`, `FormData` and `WebSocket` globals come from undici, the HTTP client node bundles in `deps/undici` (version 8.14.1 in node v26.15.0, built from undici's `index-fetch.js`). jsn translates undici's JavaScript into Zig, one file for each of undici's, so each class checks its arguments, converts them and throws in the order and with the messages node gives.

## Where the code is

| undici | jsn |
| --- | --- |
| `lib/web/webidl/index.js` | `src/runtime/builtins/node-webidl.zig` |
| `lib/web/fetch/headers.js`, and the iterator mixin of `lib/web/fetch/util.js` | `src/runtime/builtins/node-fetch-headers.zig` |
| `lib/web/fetch/formdata.js` | `src/runtime/builtins/node-fetch-formdata.zig` |
| `lib/web/fetch/body.js`, and `fullyReadBody`, `readAllBytes` and `readableStreamClose` of `lib/web/fetch/util.js` | `src/runtime/builtins/node-fetch-body.zig` |
| `lib/web/fetch/response.js` | `src/runtime/builtins/node-fetch-response.zig` |
| `lib/web/fetch/data-url.js`, `lib/web/infra/index.js`, and `gettingDecodingSplitting` and `extractMimeType` of `lib/web/fetch/util.js` | `src/runtime/builtins/node-fetch-data-url.zig` |
| `lib/web/fetch/formdata-parser.js` | `src/runtime/builtins/node-fetch-formdata-parser.zig` |
| `lib/web/fetch/request.js` | `src/runtime/builtins/node-fetch-request.zig` |
| `lib/web/fetch/index.js`, and the referrer, origin, range and decoder helpers of `lib/web/fetch/util.js` | `src/runtime/builtins/node-fetch-index.zig` |
| `lib/web/subresource-integrity/subresource-integrity.js` | `src/runtime/builtins/node-fetch-sri.zig` |
| `lib/core/errors.js` | `src/runtime/builtins/node-undici-errors.zig` |
| `lib/core/symbols.js`, `lib/global.js`, `lib/dispatcher/dispatcher.js`, `dispatcher-base.js`, `agent.js` and `dispatcher1-wrapper.js`, and `lib/handler/wrap-handler.js` | `src/runtime/builtins/node-undici.zig` |
| `lib/dispatcher/pool-base.js`, `pool.js` and `fixed-queue.js`, and `lib/util/stats.js` | `src/runtime/builtins/node-undici-pool.zig` |
| `lib/dispatcher/client.js` | `src/runtime/builtins/node-undici-client.zig` |
| `lib/dispatcher/client-h1.js` | `src/runtime/builtins/node-undici-client-h1.zig` |
| `lib/core/request.js` and `lib/core/diagnostics.js` | `src/runtime/builtins/node-undici-request.zig` |
| `lib/core/connect.js`, and `setupConnectTimeout` of `lib/core/util.js` | `src/runtime/builtins/node-undici-connect.zig` |
| `lib/core/util.js` | `src/runtime/builtins/node-undici-util.zig` |
| `lib/util/timers.js` | `src/runtime/builtins/node-undici-timers.zig` |
| `lib/web/websocket/websocket.js`, `constants.js` and `util.js` | `src/runtime/builtins/node-websocket.zig` |
| `lib/web/websocket/connection.js` | `src/runtime/builtins/node-websocket-connection.zig` |
| `lib/web/websocket/receiver.js`, `sender.js`, `frame.js` and `permessage-deflate.js` | `src/runtime/builtins/node-websocket-receiver.zig` |
| `index-fetch.js` | `src/runtime/builtins/node-fetch.zig` |

`node-undici-shared.zig` holds the shorthands the dispatcher files share: reads and writes by name and by one of `symbols.js`'s symbols, calls, the frame of an async function, its `await` and making a class that extends another.

`node-fetch.zig` evaluates `node:internal/globals/fetch`, which defines the globals, writable, not enumerable and configurable, as node defines them. The compiler adds the module to a program that names one of its globals, through `global_modules` in `src/lib/node-modules.zig`. The module depends on `node:internal/errors`, `node:util`, `node:internal/globals/web-streams`, `node:stream`, `node:stream/web`, `node:internal/globals/encoding`, `node:internal/globals/url`, `node:buffer`, `node:assert`, `node:events`, `node:internal/globals/abort`, `node:zlib`, `node:http`, `node:perf_hooks`, `node:crypto`, `node:net`, `node:async_hooks`, `node:diagnostics_channel` and `node:querystring`, the modules undici's files require, and keeps what it takes from them in its state: `util.formatWithOptions` and `util.types`, the `Blob`, `File`, `ReadableStream` and `TextDecoderStream` classes, `stream.isDisturbed` and `stream.isErrored`, `ReadableStreamTee`, a `TextEncoder` and two `TextDecoder`s, `URL`, `URLSearchParams`, `Buffer` and `assert`.

```mermaid
flowchart LR
  program["a program names Headers"] --> globals["node:internal/globals/fetch<br>node-fetch.zig"]
  globals --> headers["Headers<br>node-fetch-headers.zig"]
  headers --> webidl["Web IDL conversions<br>node-webidl.zig"]
  headers --> list["HeadersList<br>a plain object with headersMap, cookies and sortedMap"]
```

## Web IDL

`node-webidl.zig` holds the parts of undici's `webidl` object the classes use: the errors (`exception`, `conversionFailed`, `invalidArgument`), the brand check, whose TypeError "Illegal invocation" carries the code `ERR_INVALID_THIS` as undici sets it for node, the argument count check, and the converters for `DOMString`, `ByteString`, `USVString`, sequences and records. Where undici builds a converter from other converters with a closure, such as `sequence<sequence<ByteString>>`, the Zig function takes the element converter as an argument.

## Headers

A `HeadersList` is a plain object with undici's three fields: `headersMap`, a `Map` from the lowercase name to `{ name, value }`, `cookies`, null or the list of `Set-Cookie` values, and `sortedMap`, null or the cached result of sorting and combining. Every operation on it is a function in `node-fetch-headers.zig` named after undici's method, such as `list_append` for `HeadersList.prototype.append`, so `Request` and `Response` share the list the way undici's do.

A `Headers` instance keeps its guard (`none`, `request`, `response` or `immutable`) and its list in a WeakMap that only the file reaches, as undici keeps them in private fields, and it is marked as uncloneable, as `webidl.util.markAsUncloneable` marks it. `getHeadersGuard`, `setHeadersGuard`, `getHeadersList` and `setHeadersList` read and write them for the other classes, and `construct_empty` is `new Headers(kConstruct)`.

Iterating sorts the names and combines the values, keeping one pair for each `Set-Cookie` value, and caches the result in `sortedMap` until the list changes. undici sorts with a binary insertion sort for 32 names or fewer and `Array.prototype.sort` above that, and both give a stable sort by code unit, which is the sort jsn uses. `util.inspect` shows a `Headers` through its custom inspect method, which formats the original names and combined values with `util.formatWithOptions`.

The iterator mixin gives `keys`, `values`, `entries`, `forEach` and `Symbol.iterator` to `Headers` and `FormData`. Each class's iterator objects inherit from a prototype tagged `Headers Iterator` or `FormData Iterator`, whose own prototype is `%IteratorPrototype%`, and each iterator reads the class's pairs afresh on every `next`, as undici's does, so a change made while iterating shows in the rest of the iteration.

## FormData

A `FormData` instance keeps undici's `#state`, its list of `{ name, value }` entries, and `#boundary` in a WeakMap only `node-fetch-formdata.zig` reaches. `append` and `set` take a Blob value when given three arguments or a Blob, and a string otherwise; `makeEntry` turns a Blob that is not a File into a File named `blob`, or into a File with the filename given. `getFormDataState`, `setFormDataState` and `getFormDataBoundary` serve the body code: the boundary is made once, from `----formdata-undici-0` and a random number below 10¹¹ padded to eleven digits, drawn by rejection sampling from the system's random bytes as `crypto.randomInt` draws it. Its iterator pairs each entry's name and value through the iterator mixin. `util.inspect` shows the entries grouped by name, as undici's custom inspect method does with `Object.groupBy`.

## Bodies

A body is a plain object with undici's three fields: `stream`, `source` and `length`. `extract_body` is undici's `extractBody`: a ReadableStream is the stream itself, a Blob gives its own stream, and anything else gets a byte stream (`type: 'bytes'`) whose `start`, `pull` and `cancel` are native functions holding the body's context in a slot, where undici's are closures over `action`. For a string or bytes, `pull` enqueues the source once, unless it is empty or the stream errored, and closes the controller in a microtask, as undici does. For FormData, `form_data_parts` builds undici's `blobParts` (each string entry encoded whole with its escaped name and its line feeds made CRLF, each file entry as its header, the file and CRLF, and the closing boundary) and `pull` walks them as undici's async generator does, reading each Blob part's stream chunk by chunk and ending a pull once it enqueues a chunk that is not empty. An async iterable that is not a ReadableStream is read through `ReadableStream.from` with a high water mark of 0.

The body mixin puts `arrayBuffer`, `blob`, `bytes`, `formData`, `json`, `text` and `textStream` on `Response.prototype` and, once Request is there, `Request.prototype`. Each one is `consumeBody`: it brand checks, rejects an unusable body (one whose stream is locked or disturbed), then reads every chunk with `readAllBytes`, a chain of `reader.read()` promises with native handlers, and converts the bytes. `text` and `json` decode UTF-8 without a leading byte order mark, as `utf8DecodeBytes` does, `blob` takes the MIME type of the Content-Type header, serialized, and `formData` parses `multipart/form-data` with `node-fetch-formdata-parser.zig` or `application/x-www-form-urlencoded` with `URLSearchParams`. `cloneBody` tees the stream with node's `ReadableStreamTee(stream, true)`.

`node-fetch-data-url.zig` holds undici's string algorithms over UTF-16 code units, as undici indexes strings: the MIME type parser and serializer, whose record is a plain object with `type`, `subtype`, `parameters` (a Map) and `essence`, the HTTP quoted string reader, percent decoding, forgiving base64, header value splitting and `extractMimeType`, and the data: URL processor fetch uses.

## Response

A `Response` keeps undici's `#state`, its inner response, and `#headers` in a WeakMap. An inner response is a plain object with undici's fields (`type`, `status`, `statusText`, `headersList`, `urlList`, `body` and the rest); `make_response`, `make_network_error`, `clone_response` and `from_inner_response` are undici's functions of those names. A filtered response is a `Proxy` over the internal response whose native `get` trap reads the filter's fields first, `internalResponse` among them, and whose `set` trap asserts the field is not the filter's and writes through, as `makeFilteredResponse` makes it. The constructor converts the body with `BodyInit` and the init with `ResponseInit`, whose members convert in key order (headers, status, statusText); undici calls that converter with no prefix, so its errors read `undefined:`, as node's do. `Response.json`, `Response.redirect` and `Response.error` are there, and a response made from an inner response with a URL registers its stream with a `FinalizationRegistry` that cancels a stream nobody read once the response is collected, as undici's `streamRegistry` does.

Making Response match node took three changes outside the fetch files. `node:stream`'s `isDisturbed` and `isErrored` read a web stream's disturbed flag and state, as node's read the `kIsDisturbed` and `kIsErrored` getters, through `web_stream_flags` in `node-web-streams.zig`. `node:stream/web`'s `ReadableStreamTee` is a function of the stream and `cloneForBranch2`, as node's is, rather than `ReadableStream.prototype.tee`, and a tee of a byte stream reads it through the byte path. Closing a byte stream fulfils a default reader's waiting read with done, and `byobRequest` is null for such a read, as node's are. `Blob`, `File` and `ReadableStream` also gained node's `util.inspect` views.

One difference from node remains in the Blob stream that a Blob body reads from. Node's Blob stream comes from its C++ blob reader, which delivers the second and later chunks through the event loop and calls back through `MakeCallback`, which runs the tick queue. jsn's Blob stream delivers every chunk in promise jobs. The chunks and their order are the same; what differs is when process.nextTick callbacks run relative to the reads, which a program sees only through that ordering, such as when a write error on standard output reaches its `error` event.

## Request

A `Request` keeps undici's `#state` (its inner request), `#signal`, `#dispatcher` and `#headers` in a record in a WeakMap, as Response does. The constructor follows undici's steps in order: the input as a URL or a Request, the RequestInit conversion, the window, mode, credentials, cache, redirect, integrity, keepalive and method checks, the signal that follows the input's and the init's (through `createDependentSignal`, whose followers a `FinalizationRegistry` drops), the headers, the body and the duplex check. The settings object's base URL reads `globalThis[Symbol.for('undici.globalOrigin.1')]`, as undici's `getGlobalOrigin` does. `new Request(request)` pipes the old body into the new one with `pipeTo`, which marks the old stream disturbed at once, as node's `readableStreamPipeTo` does.

## fetch and the dispatcher

`fetch(input, init)` is undici's: it makes a Request, starts `fetching` and settles its promise from `processResponse`. `fetching` and `mainFetch` decide the response by scheme: `about:blank`, `blob:` (with Range requests), `data:` and `http:` or `https:`; `file:` and any other scheme give a network error. `httpFetch` follows redirects as the request's `redirect` mode says, `httpNetworkOrCacheFetch` adds the request's headers (Origin, Referer, fetch metadata, Accept-Encoding and the rest), and `httpNetworkFetch` dispatches the request to the dispatcher (the request's own, from `init.dispatcher`, or the global one) with a handler whose callbacks build the Response, decode its body with zlib's decoders and feed it to its stream.

The global dispatcher is an `Agent`, which `lib/global.js` installs under `Symbol.for('undici.globalDispatcher.2')`, with a `Dispatcher1Wrapper` under the older key. The Agent keeps a `Pool` for each origin, and a Pool keeps `Client`s, each with one connection. A Client queues its requests and hands each one, as a core `Request`, to its HTTP/1.1 context.

```mermaid
flowchart LR
  fetch["fetch()<br>node-fetch-index.zig"] --> agent["Agent<br>node-undici.zig"]
  agent --> pool["Pool for the origin<br>node-undici-pool.zig"]
  pool --> client["Client<br>node-undici-client.zig"]
  client --> connector["connect()<br>node-undici-connect.zig"]
  connector --> socket["net.connect"]
  client --> h1["HTTP/1.1 context<br>node-undici-client-h1.zig"]
  h1 --> parser["native HTTP/1.1 parser<br>node-http-core.zig"]
  h1 --> handler["the request's handler<br>back in fetch"]
```

Private fields of undici's classes are kept under Symbols in the state, by their undici names, or, for a class whose `#fields` no other file reads (RequestController), in a record in a WeakMap. An `async function` is a frame object that holds its promise and the values it keeps across awaits, and each `await` is `PerformPromiseThen` on `PromiseResolve(%Promise%, value)` with native continuations, so its steps run in the jobs undici's would.

The HTTP/1.1 parser is the one place where undici's JavaScript calls into native code: undici runs llhttp compiled to WebAssembly, which calls the Parser's `onMessageBegin`, `onStatus`, `onHeaderField`, `onHeaderValue`, `onHeadersComplete`, `onBody` and `onMessageComplete`. jsn reads the events of its own native HTTP/1.1 parser from `node-http-core.zig` and calls the same methods, with the same return codes: a method that returns llhttp's PAUSED stops the reading, and the bytes not read go back on the socket with `unshift`, as undici puts them back from llhttp's error position, so the socket's `'end'` waits for them and `resume` feeds them to the parser again. An upgrade or a CONNECT tunnel takes the parser's leftover bytes and puts them back on the socket, as llhttp's error position does. Because the native parser reports a whole head at once, `onMessageBegin` runs when the head is complete, not at its first byte. A parse error becomes undici's `HTTPParserError` with llhttp's reason; its code stays undefined, as node's does, because undici looks it up with the error's number in a table keyed by name.

Undici's fast timers (`lib/util/timers.js`) share one Node.js timer that ticks every 499 milliseconds and refreshes itself from its own callback, which needs `Timeout.prototype.refresh` to re-arm a timer that is firing, as node's does (`refresh_timer` in `src/runtime/event-loop.zig`).

Two of undici's files are left out for now, with a note at each place that would use them:

- `lib/dispatcher/client-h2.js`: a socket that negotiates HTTP/2 fails with a `NotSupportedError` where undici calls `connectH2`. It is reached only through TLS ALPN or an h2c connection.
- `node:tls`: an `https:` connection fails with a `NotSupportedError` where `connect.js` calls `tls.connect`, so `fetch('https://…')` rejects with `TypeError: fetch failed` and that cause.

Undici's optional Milo parser (`useMilo`) is in undici's npm package and not in node's bundle, so it is left out as node leaves it out.

Making fetch match node took fixes outside the fetch files, each now as node's source has it. `node:net` ends a socket's readable side at end of file with `push(null)` and `read(0)` and leaves ending the write side and destroying the socket to the stream, once `'end'` is emitted, rather than ending and destroying it at once; a falsy `localAddress` binds nothing. `node:stream` emits `'end'` from a task that checks the stream has not errored or closed since (`endReadableNT`), emits a destroy's `'error'` only when `_destroy` calls back with an error (`onDestroy`), so a server request aborted with nobody listening for `'error'` no longer throws, and `finished` takes a web stream, waiting on its closed promise (`eosWeb`). `node:stream/web`'s streams keep that closed promise, as node's `kIsClosedPromise` getter materializes it.

## WebSocket

`node-websocket.zig` defines the `WebSocket` global after `fetch`, through `create_websocket_class`, which `node-fetch.zig` calls. A WebSocket's private fields are a record in a WeakMap, its handler a plain object, and the events (`open`, `message`, `error`, `close`) go through the `EventTarget`, `MessageEvent` and `CloseEvent` of `node:internal/globals/event-target`, as undici fires them. The opening handshake in `node-websocket-connection.zig` runs a fetch with undici's headers (a random `Sec-WebSocket-Key` from `node:crypto`, `Sec-WebSocket-Version: 13`, the protocols and `permessage-deflate; client_max_window_bits`) and checks the response as undici does: status 101, the `Upgrade` and `Connection` headers, `Sec-WebSocket-Accept` against the key's SHA-1, and the extensions and protocol the server chose. The upgraded socket is then read by the ByteParser of `node-websocket-receiver.zig`, a `Writable` whose `_write` runs undici's frame states (header, payload lengths, mask, payload, fragments and control frames), with `PerMessageDeflate` inflating a compressed message through `zlib.createInflateRaw` with a sync flush, and written through the SendQueue, which masks each frame with random bytes and keeps sends in order, a `Blob` waiting for its bytes. `close()` runs the closing handshake with undici's code and reason checks.

```mermaid
flowchart LR
  ws["new WebSocket(url)"] --> handshake["connection.js<br>a fetch with the upgrade headers"]
  handshake --> parser["ByteParser<br>reads frames off the socket"]
  parser --> deflate["PerMessageDeflate<br>zlib's InflateRaw"]
  parser --> events["open, message, error, close<br>through EventTarget"]
  ws --> queue["SendQueue<br>masks and writes frames in order"]
```

`node:http`'s `WebSocket` is the same class. `node:http` is evaluated before `node:internal/globals/fetch`, which needs it, so it defines `WebSocket` as a getter over its state, as node's `http.js` defines a getter over undici, and `node-fetch.zig` stores the class there and in `node:http`'s named export with `set_dependency_export` once it has made it.

## Testing

`src/runtime/builtins/node-fetch-headers.test.zig` checks the list operations, the value and name checks, the guard and brand check, and the Web IDL messages, `node-fetch-formdata.test.zig` FormData through the module harness, `node-fetch-response.test.zig` Response with every kind of body and conversion, its statics, clone, errors and filtered responses and the multipart parser's errors, `node-fetch-body.test.zig` async iterable bodies and safelyExtractBody, `node-fetch-data-url.test.zig` the MIME type, base64, percent decoding and header splitting algorithms, `node-fetch-request.test.zig` Request's constructor steps, getters, clone and signals, `node-fetch-index.test.zig` fetch against a `node:http` server on the loopback address (every kind of body, compressed, chunked and empty responses, redirects, trailers, aborts, a server that does not speak HTTP and a refused connection) and fetch of data:, blob:, about:, file: and unknown URLs, blob ranges, integrity metadata, every referrer policy, stacked and unknown codings, Set-Cookie, a body that fails to decode, the redirect limit and an abort mid-body, and `node-undici.test.zig` the option checks of Agent, Pool and Client, the core Request's header checks, util.js's helpers, the session cache, the fast timers, the error classes with their extra fields and instanceof checks, requests dispatched straight to a Client and a Pool, and an Agent with its stats, compose with its interceptor checks, the legacy handler wrapper, and requests cancelled through the queued-abort hook while they wait in a Pool or a Client, and `node-websocket.test.zig` util.js's helpers and a WebSocket against a `node:http` server that answers the upgrade and sends text, binary, fragmented, ping, compressed and long frames while it reads the client's masked frames and its close. Each expected log there is what node v26.15.0, or undici 8.14.1 itself for the dispatcher tests, gives for the same program. `examples/node/globals/headers.js`, `form-data.js`, `response.js` and `response-form-data.js`, run by [test-node-globals.sh](../scripts/test-node-globals.md), print what every method returns and every error it throws, which must match node's output.

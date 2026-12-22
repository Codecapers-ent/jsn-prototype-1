# node:http2

`node:http2` gives a program HTTP/2 clients and servers: `http2.connect`,
`http2.createServer`, the session and stream classes, the compatibility API's
`Http2ServerRequest` and `Http2ServerResponse`, and the session-less functions
`getDefaultSettings`, `getPackedSettings`, `getUnpackedSettings` and
`performServerHandshake`. Sessions run over plain-text TCP (h2c) through `node:net`.
jsn has no `node:tls` yet, so `createSecureServer` is not there and `connect` to an
`https:` authority throws `ERR_HTTP2_UNSUPPORTED_PROTOCOL`.

The module is native Zig in the same layers as node's: a translation of node v26.15.0's
JavaScript (`lib/http2.js`, `lib/internal/http2/core.js`, `util.js` and `compat.js`,
and the parts of `lib/internal/stream_base_commons.js` core.js uses), over a native
binding that does what node's C++ `src/node_http2.cc` does, over a protocol engine that
does what nghttp2 1.71.0 does.

```mermaid
flowchart TD
    program["http2.connect / createServer"] --> server["node-http2-server.zig<br>core.js: Http2Server, connect, createServer, settings packing"]
    server --> session["node-http2-session.zig<br>core.js: Http2Session, ServerHttp2Session, ClientHttp2Session, session callbacks"]
    session --> stream["node-http2-stream.zig<br>core.js: Http2Stream classes; stream_base_commons.js; FileHandle and StreamPipe"]
    server --> compat["node-http2-compat.zig<br>compat.js: Http2ServerRequest, Http2ServerResponse"]
    session --> util["node-http2-util.zig<br>util.js; constants; shared settings and state buffers"]
    stream --> binding["node-http2-binding.zig<br>node_http2.cc: Http2Session and Http2Stream handles"]
    session --> binding
    binding --> engine["node-nghttp2.zig<br>nghttp2: frames, HPACK, flow control, HTTP checks"]
    binding --> net["node-net.zig<br>the socket's holder: consumer reads and writes"]
```

## The files

| File | What it holds |
| --- | --- |
| `src/runtime/builtins/node-http2.zig` | `evaluate_http2`: reads the module's dependencies into the shared state, makes core.js's top-level symbols, runs each file's setup in node's load order and fills the exports. |
| `src/runtime/builtins/node-http2-util.zig` | `util.js` function by function, the validators core.js imports that jsn has no module for (`validateInt32`, `validateUint32`, `isUint32`, `validateLinkHeaderValue`, `checkIsHttpToken`), and the session-less part of `internalBinding('http2')`: the 253 constants in node's order, the settings, options, session state, stream state and statistics buffers laid out over one ArrayBuffer as `node_http2_state.h` lays them out, `nameForErrorCode`, `refreshDefaultSettings`, `packSettings` and `nghttp2ErrorString`. |
| `src/runtime/builtins/node-http2-binding.zig` | `node_http2.cc`: the `Http2Session` and `Http2Stream` handle classes with every method node's C++ registers, `setCallbackFunctions`, and the pieces of `internalBinding('stream_wrap')` the JavaScript reads (`streamBaseState`, `WriteWrap`, `ShutdownWrap`, the `k*` indices) and `UV_EOF`. |
| `src/runtime/builtins/node-http2-compat.zig` | `compat.js`: `Http2ServerRequest` (a Readable), `Http2ServerResponse` (a legacy Stream), the Proxy handler their `socket` getters use, and `onServerStream`. |
| `src/runtime/builtins/node-http2-stream.zig` | core.js from `trackWriteState` to `ClientHttp2Stream`: `Http2Stream`, `ServerHttp2Stream`, `ClientHttp2Stream` and their module functions; `stream_base_commons.js`'s `writeGeneric`, `writevGeneric`, `onStreamRead` and `setStreamTimeout`; and native versions of the `FileHandle` and `StreamPipe` bindings `respondWithFD` and `respondWithFile` use. |
| `src/runtime/builtins/node-http2-session.zig` | core.js from its top to `ClientHttp2Session`: the session callbacks the binding calls, the three session classes, the Proxy handler of `session.socket`, and the session functions of the server range. |
| `src/runtime/builtins/node-http2-server.zig` | core.js from `connectionListener` to the end: `Http2Server` (a subclass of `net.Server`), `connect`, `createServer`, `getPackedSettings`, `getUnpackedSettings`, `performServerHandshake`, and `http2.js`'s exports. |
| `src/runtime/builtins/node-nghttp2.zig` | The protocol engine: nghttp2 1.71.0's session translated from its C source, one Zig function for each nghttp2 function, with nghttp2's checks, error codes, callback order and frame order. It imports only `std`, so `zig test src/runtime/builtins/node-nghttp2.zig` tests it alone. |

## The shared state record

node's four JavaScript modules reach each other through `require`. The Zig files reach
each other through one state record, made by `evaluate_http2` with
`node_shared.make_state` and passed to every setup function. The rule is the same one
`require` gives: every function one file calls in another is a function value in the
record under node's own name for it (`closeStream`, `sessionOnStream`, `toHeaderObject`
...), and every shared value is there under node's name too: the symbols (`kHandle`,
`kState`, `kSession`, `kSocket` ...), `binding` (standing for `internalBinding('http2')`),
the coded errors by code and the modules core.js imports. A file reads another file's
functions when it calls them, not when it is set up, because the files are set up one
after another: `setup_core_symbols`, `setup_util`, `setup_binding`, `setup_compat`,
`setup_stream_base`, `setup_streams`, `setup_sessions` and `setup_servers`. Values only
one file uses are kept under a prefix of that file (`compat.`, `streams.`, `sessions.`,
`servers.`). The coded errors come from node:internal/errors' `codes` object, which
holds the HTTP/2 errors with node's messages (`node-errors.zig`'s `message_templates`,
formatted with util.format as node's `getMessage` formats them).

## How a session reads and writes

node's `Http2Session` is a listener on its socket's native stream:
`handle.consume(socket._handle)` makes it read the socket's bytes directly, so the socket
emits no `'data'`. jsn's `node:net` sockets keep their working state in a native holder
record rather than a libuv handle, so `node-net.zig` has small hooks marked
"http2 consumer":

- the `_handle` object a socket gives carries `isStreamBase: true` and is mapped to its
  holder, so `consume` finds the holder and makes the session its consumer;
- the poll hook hands each chunk a consumed socket reads to the binding
  (`socket_consumer_read`, node's `Http2Session::OnStreamRead`), which feeds it to the
  engine's `mem_recv`; the end of the stream and read errors still go the socket's own
  way, as node's `PassReadErrorToPreviousListener` sends them;
- the binding's `SendPendingData` gathers what the engine serializes and writes what the
  socket takes at once; the rest waits in the holder and the poll hook writes it when the
  socket is writable, then tells the binding (`socket_consumer_written`, node's
  `OnStreamAfterWrite`).

The engine's callbacks run the binding's translations of node's nghttp2 callbacks, which
call the JavaScript callbacks `setCallbackFunctions` stored, with the handle as `this`,
through `make_callback`, which drains the tick queue and microtasks afterwards when it
was called from the event loop, as node's `MakeCallback` does. A stream's received DATA
reaches its `onread` as an ArrayBuffer with `streamBaseState[kReadBytesOrError]` and
`[kArrayBufferOffset]` set, as node's StreamBase gives it; a stream's writes go through
`writeGeneric`/`writevGeneric` to the handle's `writev`/`writeBuffer`, which queue the
data for the engine's DATA source. The session uses nghttp2's manual window updates, as
node's does: credit goes back to the peer as DATA reaches a stream that is reading, and
when a paused stream starts reading again.

## Departures from node

Each is noted in a comment where it is made and in the header of its file.

- No `node:tls`: `createSecureServer`, `Http2SecureServer` and their helpers are left
  out, a connecting socket's session waits for `'connect'` only, and `connect` to an
  `https:` authority throws `ERR_HTTP2_UNSUPPORTED_PROTOCOL('https:')` where node calls
  `tls.connect`.
- No `JSStreamSocket`: a socket whose `_handle` is not a StreamBase cannot be consumed
  and throws `ERR_INVALID_ARG_TYPE`; jsn's `node:net` sockets qualify, also while still
  connecting (jsn makes their handle a poll turn after `connect`, node at once).
- Left out because node deprecates them: `Http2Stream.prototype.priority` and the
  `weight` option's warning (DEP0194), and moving the top-level `Http1IncomingMessage` /
  `Http1ServerResponse` options into `http1Options` (DEP0201), as
  [scope.md](scope.md) lists.
- jsn has no `NODE_DEBUG=http2`, so core.js's debug logging is left out, and no hidden
  stack frames, so where node throws an error's `HideStackFramesError` variant the plain
  class is thrown (same name, code and message).
- `kBoundSession`: node v26's core.js imports it from `stream_base_commons`, which does
  not export it, so node's is `undefined`; jsn uses a real symbol.
- The engine's rate limiters (RST_STREAM and glitch limits) get no clock, so they never
  refill over a long connection.
- An exception a binding callback throws is rethrown when the binding returns to its
  caller or to the poll hook, where node reports it as uncaught at once.
- No performance entries (`EmitStatistics`), and `maxSessionMemory` counts the engine's
  allocations and estimates of node's object sizes.
- `respondWithFD` with a `fs/promises` FileHandle: node-fs.zig does not expose its
  FileHandle class, so such a handle is refused with `ERR_INVALID_ARG_TYPE`; a numeric
  descriptor and `respondWithFile` work.
- jsn's `node:stream` flowing mode does not go through `read()`, so Http2Stream's `read`
  override, which tells the binding how much queued data the program consumed
  (`consumeInbound`), runs only for paused reads. Flow control is not affected, since
  the binding returns window credit as DATA reaches a reading stream, as node's does;
  only the binding's count of queued inbound memory stays higher.

## Tests and examples

Each file has its unit tests in the matching `.test.zig`, run with `zig build test-file`;
the session, server and binding tests run real sessions over loopback TCP and compare the
order of events with node's for the same program. `examples/node/http2` is checked
against node by [scripts/test-node-http2.sh](../scripts/test-node-http2.md), and
`compat/node/http2/request.js` is the Node.js compatibility check's behaviour check. In `request.js`, `session.js` and `compat-api.js` the server and the client of one process log to their own lists and print them at the end, because on macOS the system delivers a loopback connect or write a moment later, so node itself logs the client's `'connect'` before or after the server's `'session'`, and the two ends' later events, in a different order from run to run; on Linux node and jsn both log the server's `'session'` first. Each end's own order is the same on every run, so that is what the examples compare.

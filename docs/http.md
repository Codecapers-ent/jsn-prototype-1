# HTTP and HTTPS

`node:http` is node's HTTP/1.1 server and client, implemented natively in
the runtime in `src/runtime/builtins/node-http.zig`, with its message
parser and serializer in `src/runtime/builtins/node-http-core.zig`. A
server is a `node:net` server whose connections are parsed as HTTP, and a
client request runs over a `node:net` socket or over a socket an agent or
a `createConnection` option gives, as in node. `node:https` has the same
surface over the http classes, but TLS is not in jsn yet, so no HTTPS
connection can be opened, as [HTTPS without TLS](#https-without-tls)
explains.

## What `node:http` gives

- `createServer([options][, requestListener])` and `Server`, a subclass
  of `net.Server`, so `listen`, `address`, `getConnections`, `ref`,
  `unref` and the `listening` property are net's. The server emits
  `request`, `connection`, `checkContinue`, `checkExpectation`,
  `clientError`, `connect`, `upgrade`, `dropRequest` and `timeout`, and
  has `close`, `closeAllConnections`, `closeIdleConnections` and
  `setTimeout`. Its options are node's: `maxHeaderSize`,
  `insecureHTTPParser`, `httpValidation`, `requestTimeout`,
  `headersTimeout`, `keepAliveTimeout`, `keepAliveTimeoutBuffer`,
  `connectionsCheckingInterval`, `requireHostHeader`,
  `joinDuplicateHeaders`, `rejectNonStandardBodyWrites`,
  `shouldUpgradeCallback`, `maxHeadersCount`, `maxRequestsPerSocket`,
  `noDelay`, `keepAlive`, `keepAliveInitialDelay` and `highWaterMark`.
- `IncomingMessage`, a `Readable` stream with `method`, `url`,
  `httpVersion`, `statusCode`, `statusMessage`, `headers`,
  `headersDistinct`, `rawHeaders`, `trailers`, `trailersDistinct`,
  `rawTrailers`, `complete`, `aborted`, `upgrade`, `socket` and
  `connection`, plus `setTimeout` and `destroy`.
- `ServerResponse` and `ClientRequest`, both `OutgoingMessage` streams
  with the header methods `setHeader`, `setHeaders`, `appendHeader`,
  `getHeader`, `getHeaderNames`, `getRawHeaderNames`, `getHeaders`,
  `hasHeader` and `removeHeader` (an array value goes out as one line
  per value, except a `cookie` array, which joins with `; `, as node's
  `processHeader` and `isCookieField` have it; `set-cookie` keeps its
  lines), and `write`, `addTrailers`, `end`,
  `cork`, `uncork`, `flushHeaders`, `setTimeout`, `destroy` and the
  `headersSent`, `writableEnded`, `writableFinished`, `finished`,
  `destroyed` and `closed` properties. A response adds `statusCode`,
  `statusMessage`, `writeHead`, `writeContinue`, `writeProcessing`,
  `writeEarlyHints`, `writeInformation`, `assignSocket` and
  `detachSocket`. A request adds `abort`, `onSocket`, `setNoDelay`,
  `setSocketKeepAlive`, `clearTimeout`, `path`, `method`, `host`,
  `protocol`, `reusedSocket` and `aborted`, and emits `response`,
  `socket`, `connect`, `upgrade`, `continue`, `information`, `timeout`
  and `abort`.
- `request(...)` and `get(...)` in node's forms: a URL string, a `URL`,
  an options object, or a URL and options, each with an optional response
  callback. Options include `host`, `hostname`, `port`, `path`,
  `method`, `headers`, `auth`, `agent`, `createConnection`,
  `socketPath`, `timeout`, `signal`, `setHost`, `maxHeaderSize`,
  `insecureHTTPParser`, `httpValidation`, `joinDuplicateHeaders`,
  `maxHeadersCount` and `defaultPort`.
- `Agent` and `globalAgent`, with connection pooling, `keepAlive`,
  `maxSockets`, `maxFreeSockets`, `maxTotalSockets`, `scheduling`,
  `timeout`, `getName`, `addRequest`, `createSocket`, `removeSocket`,
  `keepSocketAlive`, `reuseSocket` and `destroy`. A request with
  `agent: false` opens its own connection, and `socketPath` connects to
  a Unix domain socket through `node:net`.
- `METHODS`, `STATUS_CODES`, `maxHeaderSize`, `isValidHeaderName`,
  `isValidHeaderValue`, `validateHeaderName`, `validateHeaderValue`,
  `setMaxIdleHTTPParsers`, `setGlobalProxyFromEnv`, `websocketMask`,
  `websocketUnmask`, `WebSocket`, `CloseEvent`, `MessageEvent` and
  `_connectionListener`, in node's order with node's names and lengths.
  `WebSocket` is undici's class, which [fetch.md](fetch.md) explains,
  through a getter, as node's `http.js` gives it: node:internal/globals/fetch
  makes the class after node:http and stores it in node:http's state and
  named export, and the compiler adds that module to every program that
  imports node:http, through node:http's `global_modules` mask.

Message framing follows node: content-length and chunked bodies in both
directions, trailers, keep-alive and connection reuse, pipelined
requests, HEAD responses without a body, informational responses such as
103 Early Hints, `Expect: 100-continue`, upgrade and CONNECT requests
handed to the program with the socket, and `clientError` for a request
the parser refuses, with node's default 400 response when the program
does not answer it. Header names and values are checked as node checks
them, with node's error codes and messages, and duplicate headers join
the way node joins them, or stay distinct with `joinDuplicateHeaders`
set false.

## HTTPS without TLS

jsn has no TLS engine yet: there is no `node:tls`, no secure context, no
certificate parsing, no handshake and no encrypted transport. So
`node:https` gives the surface and refuses the connection, rather than
speaking plaintext under an https name:

- `Agent`, `globalAgent`, `Server`, `createServer`, `get` and `request`
  exist with node's names, lengths and defaults. An https agent is an
  http agent with protocol `https:`, port 443, `maxCachedSessions` and a
  `_sessionCache` of node's shape. An https server carries node's TLS
  option fields with node's defaults, such as `requestCert`,
  `rejectUnauthorized`, `ALPNProtocols` and `honorCipherOrder`.
- `https.Server.listen` throws `ERR_NOT_IMPLEMENTED` instead of
  listening. In node the server extends `tls.Server`; here it extends
  `http.Server`, so `new https.Server() instanceof http.Server` is true
  here and false in node.
- `https.Agent.createConnection`, `createSocket` and `addRequest` throw
  `ERR_NOT_IMPLEMENTED`, and an https `request` or `get` without a
  custom connection throws it too. Node returns a `TLSSocket` from
  `createConnection` and reports a failed connection as an `error`
  event; here the throw is synchronous, because there is no socket to
  return.
- Certificate material in server or agent options is stored, not read
  or checked. Node builds a secure context in the constructor and
  throws for material it cannot parse; here nothing throws until a
  connection is attempted.
- A custom `createConnection` option on an https request is used as
  given, as in node, so a program that supplies its own transport can
  still run the request layer over it.

When `node:tls` lands, the https classes gain the TLS transport and
these differences go away.

## Differences from node

- **Proxying.** `setGlobalProxyFromEnv` is accepted and does nothing,
  and agents never read proxy environment variables or a proxy option.
  Node routes the global agent through the proxy the environment names.
- **Timeouts.** `headersTimeout` and the server `timeout` run as socket
  idle timeouts, and a kept-alive socket times out after
  `keepAliveTimeout`. Node checks connection ages on its
  `connectionsCheckingInterval` timer, so the exact moment a slow
  header block or a slow request is cut can differ; the events and the
  destruction are the same.
- **Backpressure.** Bytes a socket delivers are parsed as they arrive
  and pushed into the `IncomingMessage`; the parser does not pause the
  socket when the message buffer is full, so a large body can gather in
  memory before the program reads it.
- **Diagnostics and performance hooks.** The `http.server.request.start`
  and related diagnostics channels, and the HTTP performance timing
  entries, are not published.
- **Deprecated APIs** are left out, as everywhere in jsn.

## Examples and tests

[examples/node/http](../examples/node/http) holds programs for the
surface, headers, a server and client, keep-alive reuse, an agent queue,
`Expect: 100-continue`, errors, and raw TCP peers on both sides;
[examples/node/https](../examples/node/https) holds the https surface.
`scripts/test-node-http.sh` and `scripts/test-node-https.sh` compile
each example and check it against node, on loopback ephemeral ports.
Unit tests are in `src/runtime/builtins/node-http.test.zig`, driving the
exports, and `src/runtime/builtins/node-http-core.test.zig`, driving the
parser and serializer.

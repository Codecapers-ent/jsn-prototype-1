# node:dgram

`node:dgram` gives a program UDP sockets: `dgram.createSocket`,
`dgram.Socket` and the socket's methods, from `bind` and `send` to the
multicast, broadcast, TTL and buffer size options. The module is native
Zig in two layers, as node's is:

- `src/runtime/builtins/node-dgram.zig` translates node v26.15.0's
  `lib/dgram.js` and `lib/internal/dgram.js` function by function: the
  argument checks, defaults, errors, events and callbacks in node's
  order.
- `src/runtime/builtins/node-udp-wrap.zig` does what node's C++
  `udp_wrap.cc` and libuv's `uv_udp_t` do: it owns the operating
  system's socket, binds it, sends and queues datagrams, receives them
  and calls back into `node-dgram.zig` with `onmessage` and the send
  request's `oncomplete`.
- `src/runtime/platform.zig` holds the system calls, through the
  `datagram_*` functions, with each system's code in
  `platform-linux.zig` (raw system calls), `platform-macos.zig`
  (libSystem through the imports table) and `platform-windows.zig`
  (ws2_32 through the imports table). No new imports were needed: the
  datagram functions use the socket imports the tables already had for
  `node:net` and `node:dns`.

```mermaid
flowchart LR
    program["socket.send(msg, port, '127.0.0.1')"] --> dgram["node-dgram.zig<br>lib/dgram.js: checks, lookup, queue while binding"]
    dgram --> dns["node:dns lookup"]
    dns --> dgram
    dgram --> wrap["node-udp-wrap.zig<br>udp_wrap.cc and libuv: try send, else queue"]
    wrap --> platform["platform datagram_send<br>sendto / send / WSASendTo"]
    loop["node-net.zig poll hook"] --> wrap
    wrap --> message["onmessage: emit 'message'"]
    wrap --> complete["oncomplete: send callback"]
```

## How a socket runs

`createSocket` and `new Socket` make the JavaScript object and a UDP
handle, a record built by `node-udp-wrap.zig`'s `make_handle`. As in
libuv, the system socket is made lazily: `bind`, a send on an unbound
socket (libuv's deferred bind to the wildcard address and port 0) or an
option that needs it calls `ensure_socket`, which opens a non-blocking
datagram socket of the handle's family.

The handle is registered in `node:net`'s list of holders, the records
node:net's single poll hook (`rt.io_hook`, `poll_hook_body` in
`node-net.zig`) walks before the event loop blocks. A holder with the
`udp` field asks `udp_wrap.poll_wanted` which events it waits for
(readable while receiving, writable while sends are queued) and has
`udp_wrap.poll_ready` service it. So TCP and UDP sockets share one
poll, and `ref`, `unref` and `close` change what keeps the loop alive
through the same count (`recount_io`) node:net's sockets use. A UDP
handle keeps the loop alive while it is receiving or has queued sends,
as libuv's active handle does.

`send` follows libuv's `uv_udp_try_send` and `uv_udp_send`: with no
sends queued, the datagram goes out at once and the handle returns the
bytes sent plus one, so `node-dgram.zig`'s `doSend` calls the callback
on `process.nextTick`, as node's does; when the system says
the socket would block, the datagram is queued with its destination and
goes out when the socket turns writable. Buffers in a list are gathered
into one datagram before the send. `getSendQueueSize` and
`getSendQueueCount` read the queue.

Receiving reads up to 32 datagrams each time the socket is readable,
into a 64 KiB buffer, as libuv does. Each datagram becomes a `Buffer`
and an `rinfo` object (`address`, `family`, `port`, `size`) passed to
the handle's `onmessage`, which `node-dgram.zig` turns into the
`'message'` event. A receive error goes to `onmessage` with the error
code, which becomes an `'error'` event.

After each callback into JavaScript, `after_callback` drains the
process.nextTick queue and the microtasks, as node's `MakeCallback`
does. Without this a promise or tick queued in one `'message'` handler
would run only after every datagram read in that turn.

`close` stops receiving, cancels queued sends (each completes with
`ECANCELED` on the immediate queue, as libuv's `uv__udp_finish_close`
does), closes the system socket and takes the handle out of the
holders list.

## Error codes

The handle returns libuv's error numbers, which `node-dgram.zig` turns
into errors with node's `util._errnoException` and
`util._exceptionWithHostPort`, so `err.code`, `err.errno` and
`err.syscall` match node's. On Linux the platform layer returns
`-errno`, which is the libuv number. On macOS the platform layer gives
the system's own errno, which is also libuv's number there. On Windows
the platform layer gives Linux numbers, and `uv_code` maps them through
`node_uv_errors`' table to libuv's Windows numbers.

## Where jsn differs from node

Each departure is noted in a comment at its place in
`node-dgram.zig`:

- `Socket.prototype.sendto` is left out: node's documentation does not
  list it and its source keeps it only "for compatibility with
  dgram_legacy.js", so it is legacy, and [scope.md](scope.md#left-out-because-they-are-legacy)
  lists it.
- jsn's `node:cluster` shares no handles between processes, so a socket
  always binds in its own process; node's cluster branch of `bind` is left out and
  `exclusive` changes nothing.
- `bind({ fd })` throws `ERR_INVALID_FD_TYPE` with the type `UNKNOWN`,
  because jsn has no `guessHandleType` that could adopt an existing
  descriptor.
- node keeps a socket's state behind a symbol (`kStateSymbol`) and
  gives handles async ids; jsn keeps the state in a `WeakMap` inside the
  module, so the state is not reachable from the socket object.
- On Windows, libuv's quirks are followed where the platform layer can
  follow them: `reusePort` fails with `ENOTSUP`, an IPv6 socket accepts
  IPv4 too unless `ipv6Only` is set, and a received `WSAECONNRESET` is
  skipped. libuv's Windows rule that a second `bind` on a bound socket
  succeeds silently is not reproduced; jsn's checks in `node-dgram.zig`
  already throw `ERR_SOCKET_ALREADY_BOUND` first, as node's do.
- An IPv6 link-local address is reported with its numeric scope id
  (`fe80::1%2`), where libuv on Linux and macOS names the interface.

## What a person changing it must know

- A debug or ReleaseSafe build stops on a failed `assert`, and a
  `ReleaseFast` build, which nothing uses now, would turn it into
  undefined behaviour, so when adding errors to `node-errors.zig` keep the count asserted in
  `evaluate_errors` equal to the export list, or every program that
  loads `node:internal/errors` breaks in strange ways.
- The tests are `src/runtime/builtins/node-dgram.test.zig` and
  `node-udp-wrap.test.zig` (through the native module harness, on real
  loopback sockets), and `src/runtime/platform-linux-datagram.test.zig`,
  `platform-macos-datagram.test.zig` and
  `platform-windows-datagram.test.zig`, which drive the macOS and
  Windows code through fake imports tables.
- The examples are in `examples/node/dgram/`, checked against node by
  [scripts/test-node-dgram.sh](../scripts/test-node-dgram.md), and the
  compatibility check's behaviour test is `compat/node/dgram/echo.js`.
  They use only `127.0.0.1`, since the test machines need not have IPv6.

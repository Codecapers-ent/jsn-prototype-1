# Networking

`node:net` gives TCP and unix sockets: the `Server` and `Socket` classes,
`createServer`, `connect` and `createConnection`, the `isIP` family,
`BlockList`, `SocketAddress`, `BoundSocket` and the `autoSelectFamily` defaults. The
implementation is a faithful port of Node.js v26.15.0's `lib/net.js` to Zig,
function by function, keeping its argument checks, conversions, defaults,
error classes, codes and messages, and its events and callbacks in the same
order. Where Node's JavaScript calls into C++ (`internalBinding('tcp_wrap')`
and the pipe wrap), the platform layer does that work natively.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/builtins/node-net.zig` | The module: `Server`, `Socket`, `BlockList`, `SocketAddress`, `BoundSocket`, the connect and listen paths, and the poll hook the event loop calls. |
| `src/runtime/builtins/node-net-core.zig` | IP address parsing and formatting and the `BlockList` rule logic, as pure functions over byte arrays. |
| `src/runtime/platform.zig` | The socket functions every operating system gives: open, bind, listen, accept, connect, read, write, shutdown, close, the endpoint and option calls, poll and name resolution. |
| `src/runtime/platform-linux.zig` | The Linux socket calls, as raw system calls. |
| `src/runtime/platform-macos.zig` | The macOS socket calls, through libSystem. |
| `src/runtime/platform-windows.zig` | The Windows socket calls, through Winsock. |
| `src/runtime/builtins/node-udp-wrap.zig` | The UDP handles of `node:dgram`, which sit in the same list of holders and the same poll hook, as [dgram.md](dgram.md) explains. |
| `src/runtime/builtins/node-http2-binding.zig` | The HTTP/2 sessions of `node:http2`, which consume a socket: `node-net.zig`'s "http2 consumer" hooks hand the session each chunk the socket reads and write the session's output when the socket is writable, as [http2.md](http2.md) explains. |
| `src/runtime/event-loop.zig` | The loop's poll phase: each turn it calls the hook `node:net` set, with the longest it may wait. |
| `src/runtime/runtime-state.zig` | The hook and the count of referenced sockets and servers that keep the loop alive. |

## How a socket runs

A `Socket` is a `node:stream` `Duplex` whose read, write, final and destroy
steps are the socket's. Its working state is a record in a WeakMap, as the
other native modules keep theirs. A `Server` is an `EventEmitter` with a
listening handle and a connection count.

```mermaid
flowchart TD
    A[connect or listen called] --> B[queued for the next turn]
    B --> C[poll hook starts it]
    C --> D[socket_poll waits]
    D --> E{what is ready}
    E -->|server readable| F[accept, emit connection]
    E -->|connect writable| G[check error, emit connect]
    E -->|socket readable| H[read, push into the stream]
    E -->|socket writable| I[send the pending write]
    F --> J[immediates and timers run]
    G --> J
    H --> J
    I --> J
    J --> D
```

Connects and listens start on the turn after they are asked for, so
`connect`, `listening` and `error` never fire in the asking turn, as in
Node. A host name is resolved with the system resolver when the connect
starts, `lookup` is emitted for each address tried, and each address is tried in turn: a failed
attempt, or one that waits past the `autoSelectFamily` attempt timeout,
moves to the next address when `autoSelectFamily` is on, as Node's happy
eyeballs connect does. Reads push into the stream until it asks to stop,
which is the backpressure the stream classes give. One write is pending at
a time, because the stream serialises writes; the rest wait in the stream's
buffer. The idle timer from `setTimeout` is unref'd and restarts on reads
and writes.

At the end of the peer's data a read pushes null and calls `read(0)`, as
Node's `onStreamRead` does at `UV_EOF`, and nothing more: a socket that
does not allow half open ends its write side when `'end'` is emitted, as a
`Duplex` does, and autoDestroy destroys it once `'end'` and `'finish'` are
both emitted. The final step only shuts the write side down and calls back,
as Node's `_final` does, so a program that still reads buffered data, or
destroys the socket with an error, after the peer closed sees the events
Node's sockets give. A falsy `localAddress` binds nothing, as Node's
`lookupAndConnect` checks it.

Referenced sockets and listening servers keep the event loop alive;
`unref` takes a socket or server out of that count and `ref` puts it back.
The poll hook waits no longer than the next timer or immediate allows, and
no longer than the earliest connect attempt deadline.

### Ticks after each callback, and the close phase

node calls every callback it makes from libuv through MakeCallback, which runs the tick queue
and the microtasks before it returns. So the poll hook runs them (`udp_wrap.after_callback`)
after each ready socket or server it services (`__poll_hook_service`), after each connection
`accept_connections` emits, and after each chunk `read_socket` pushes, so a
`process.nextTick` or a promise that a 'connection', 'connect' or 'data' listener queues runs
before the next socket's callback, as in node.

A destroyed socket does not emit 'close' at once. node's `_destroy` closes the handle and
emits 'close' from the handle's close callback, which libuv calls in its close phase, after
the poll and check phases. So `socket_destroy_body` adds the socket to the state's `closing`
list and counts it in `rt.io_closing`, and the event loop's close phase
(`run_socket_closes` in `event-loop.zig`, after the immediates) calls `close_hook_body`,
which emits each 'close', running the ticks and microtasks after each. libuv adds each closed
handle at the front of its list, so the socket destroyed last emits first. A socket waiting
for its 'close' keeps the loop alive and keeps the poll from waiting, as a closing handle
does in libuv.

### Loopback delivery on macOS

On Linux, a write to a loopback socket is readable at the other end, and a loopback connect
is accepted, before the call returns. On macOS the kernel delivers them a moment later, so
which sockets a poll finds ready, and how much a read finds, changes from run to run: two
connected sockets of one program then log their events in a different order on each run.
So on macOS (`loopback_wait` in `node-net.zig`) the poll hook waits for what the program
sent itself, and every poll and read sees what it sees on Linux:

- each holder records the local port its socket got (`loopbackPort`), at accept and at
  connect, so the two ends of a connection inside the program can be matched;
- a write adds its bytes to the other end's `loopbackInbound` (`loopback_note_written`,
  also called by the http2 consumer's writes in `node-http2-binding.zig`), and what the
  other end has not read yet is that count less its `bytesRead`;
- a connect to a listener of the program counts on the listener (`loopbackConnects`) and
  marks the connecting socket (`loopbackConnecting`);
- after the poll, `loopback_settle` polls again until each socket that awaits the program's
  own bytes, connect or accept is ready;
- after a read, `read_socket` waits for the rest of the bytes the program wrote to the socket
  and reads them into the same chunk while the buffer has room (`loopback_fill`), since a
  Linux read takes them all at once. macOS can deliver them a segment at a time, and a
  consumer that handles a chunk at a time, such as an http2 session that drains its ticks
  after each chunk, would otherwise see the rest after the ticks the first part queued. An
  end of file or error found there is kept in the holder (`loopbackHeld`,
  `loopbackHeldResult`) and handled after the chunk, as the next read would find it;
- after a read found no more data, `read_socket` waits for the rest of those bytes before
  it stops reading (`loopback_read_more`).

Each wait gives up after `loopback_wait_milliseconds` (100), which only a miscount reaches.
Data from another process is not waited for, as on every system.

## Differences from Node

These are the places where jsn's internals force a difference. Each is
recorded here rather than hidden.

- Name resolution runs in the poll turn that starts the connect, not on a
  thread pool. A slow resolver holds the loop for that turn. The `lookup`
  option, when given, is called with the resolved address; a custom lookup
  function does not replace the system resolver.
- `resetAndDestroy` shuts both sides down and destroys the socket; it does
  not send a TCP reset the way Node's `resetAndDestroy` does.
- `BoundSocket` binds in its constructor and a server adopts it with
  `listen(boundSocket)`, after which its methods throw
  `ERR_SOCKET_HANDLE_ADOPTED`, as node's do. Cluster and worker transfer
  of a bound socket is not there. `_createServerHandle` gives a handle
  object with `bind`, `listen`, `close` and `getsockname` over a real
  socket; node's handle also carries the read and write machinery a
  server drives it with, which jsn's server does not use.
- A socket's own properties follow Node's order for the names a program
  reads. The stream state objects sit where the stream constructor put
  them, so the full own-key order of a socket can differ from Node's in the
  internal names.
- `server.maxConnections` is read when a connection arrives; Node also
  drops connections past the limit without an event, and so does jsn.
- Internal state a program can only see by inspecting a server or a
  handle, such as the `_events` close wrapper Node registers on listen,
  the `_listeningId` count and the handle's owner symbol, is not
  reproduced; the names and values a program reads in normal use match.
- On Windows Node serves a path that starts `\\.\pipe\` or `\\?\pipe\` as a
  named pipe. jsn has no named pipes yet, so it gives such a path a Unix domain
  socket at a file in the temporary directory (`TEMP`, then `TMP`) named
  `jsn-pipe-` and the pipe's name. Every program the compiler builds finds the
  same file for the same pipe name, so a jsn server and a jsn client meet as
  Node's would, and `server.address()` still gives the pipe name. A program
  Node runs cannot reach these pipes, nor these programs Node's pipes.

## Listening

`begin_listen` is Node's `setupListenHandle`, and `open_server_handle` its
`createServerHandle`:

- A server given no host binds the unspecified IPv6 address, `::`, which takes
  IPv4 connections too. When that fails, as on a machine or in a container
  without IPv6, it binds `0.0.0.0` instead. An address already in use doesn't
  count as that failure, because libuv keeps it for `listen` to report.
  It takes IPv4 connections on Windows too, where an IPv6 socket is IPv6-only
  by default: the Windows `socket_bind` turns `IPV6_V6ONLY` off on every IPv6
  socket that is not `ipv6Only`, as libuv's `uv__tcp_try_bind` does, and
  ignores a failure to, as libuv does.
- A server given a host never tries another address family.
- A server can listen again after it closes. `reopen_server` clears what the
  listen before left in the holder, such as its address, and puts the holder
  back in the module's registry, which it left when 'close' was emitted.
- A second `listen` without a close throws `ERR_SERVER_ALREADY_LISTEN`. A
  `listen` with a host that has not started yet is replaced instead, as Node
  looks the host up before it makes the handle.

The unit tests turn IPv6 off with the platform's `test_without_ipv6`, because the
machines the tests run on have it.

## Errors

System errors carry `errno`, `code`, `syscall` and, for connect and listen,
`address` and `port` or `path`, with Node's message form, such as
`connect ECONNREFUSED 127.0.0.1:1`. A failed listen gives Node's
`UVExceptionWithHostPort`, which `make_listen_error` makes: its message holds
the system's text too, such as
`listen EADDRINUSE: address already in use 127.0.0.1:80`, and for a unix path
`address` is the path and `port` is -1. A failed name lookup gives
`getaddrinfo ENOTFOUND` with `hostname`. Argument errors are Node's:
`ERR_SOCKET_BAD_PORT`, `ERR_INVALID_ADDRESS`, `ERR_SERVER_NOT_RUNNING`,
`ERR_MISSING_ARGS` and the `ERR_INVALID_ARG_TYPE` and
`ERR_INVALID_ARG_VALUE` forms from `node:internal/errors`.

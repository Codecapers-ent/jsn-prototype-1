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

Referenced sockets and listening servers keep the event loop alive;
`unref` takes a socket or server out of that count and `ref` puts it back.
The poll hook waits no longer than the next timer or immediate allows, and
no longer than the earliest connect attempt deadline.

### The order of sockets that are ready at once

When one poll finds several sockets ready, the poll hook services them in the order
node's poll phase would, and that order differs by operating system, because libuv
services them in the order the kernel reports them:

- **Linux:** epoll keeps a socket that is still writable on its ready list, so the
  sockets come in the order the hook's holders list them, which is what the hook does.
- **macOS:** kqueue reports a socket in the order its read filter became active. libuv
  adds the read filters of the sockets that started reading since the last poll at the
  start of the next poll, in the order they started, and a filter added with data
  already waiting is active at once; a filter that is already added becomes active when
  data arrives. Loopback data also reaches the peer a moment after the write on macOS,
  so without this order the events of two connected sockets of one program come in a
  different order from run to run, and differently from node's.

On macOS (`kqueue_order` in `node-net.zig`) each holder keeps `kqStarted`, the turn its
socket connected or was accepted, `kqRead`, whether its read filter counts as added,
and `kqActive`, the turn it became active, from the counter `kqTurn` in the state.
`kqueue_note_written`, called after every write to a socket (also the http2 consumer's
writes in `node-http2-binding.zig`), marks the socket at the other end active when it is
a socket of this program whose filter is added. The poll hook gives the filters it adds
this turn their turns before it waits, gives the sockets that became ready during the
wait the next turns in holder order, and services the ready sockets by turn; a socket
that read all its data is no longer active. The http2 unit tests that log both ends of a
loopback connection check node's macOS order on macOS and node's Linux order elsewhere.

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

## Errors

System errors carry `errno`, `code`, `syscall` and, for connect and listen,
`address` and `port` or `path`, with Node's message form, such as
`connect ECONNREFUSED 127.0.0.1:1`. A failed name lookup gives
`getaddrinfo ENOTFOUND` with `hostname`. Argument errors are Node's:
`ERR_SOCKET_BAD_PORT`, `ERR_INVALID_ADDRESS`, `ERR_SERVER_NOT_RUNNING`,
`ERR_MISSING_ARGS` and the `ERR_INVALID_ARG_TYPE` and
`ERR_INVALID_ARG_VALUE` forms from `node:internal/errors`.

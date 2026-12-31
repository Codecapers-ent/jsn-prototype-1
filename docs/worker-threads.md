# Workers, forks and threads

jsn compiles a program ahead of time into one executable. One `Runtime` holds the whole state of a thread of the program, its heap, its realm and its event loop. [threads.md](threads.md) explains the threads a program starts with `jsn:threads`. Every form of parallel work Node.js offers, `worker_threads`' `Worker`, `child_process.fork` and `node:cluster`, therefore runs as another process of the same executable, started with an environment variable that says which module it runs and with an IPC channel to its parent. No code is made or loaded at run time: every module a worker or a forked child runs is compiled into the executable beforehand.

```mermaid
flowchart LR
  subgraph parent[Parent process]
    main[entry module] --> W[Worker / fork / cluster.fork]
    W --> ch1[IPC channel end]
  end
  subgraph child[Child process: the same executable]
    ch2[IPC channel end] --> rt[runtime.zig entry_module]
    rt --> mod[module named by JSN_WORKER_ENTRY,<br/>or the entry module]
  end
  ch1 <-- "socket pair on Linux and macOS,<br/>duplex named pipe on Windows" --> ch2
```

## How a worker's module is found

A `Worker` names its module with a path or a URL, which node reads from disk when the program runs. jsn reads no file at run time, so the compiler finds those modules when it compiles:

- `commonjs.worker_specifiers` in `src/lib/commonjs.zig` reads every `new Worker(...)` whose first argument is a string literal that starts with `./`, `../` or `/`, or `new URL("...", import.meta.url)` with a literal, and resolves each as a `require` would from the module that holds it. The compiler compiles in each module found, with what it imports.
- The module that starts the workers registers that table, path to module index, with `registerWorkers` from `node:internal/commonjs`, as it registers its `require` table. `rt.worker_entries` holds it.
- `new Worker(filename)` resolves the filename as node's `lib/internal/worker.js` does, looks the path up in `rt.worker_entries`, and starts `process.execPath` with `JSN_WORKER_ENTRY` set to that module's index. A filename the program does not hold throws node's `ERR_WORKER_PATH`. A worker given source text with `eval: true` throws too, since jsn compiles no code at run time.
- In the child, `entry_module` in `src/runtime/runtime.zig` reads `JSN_WORKER_ENTRY` before the process global takes it out of the environment and evaluates that module in place of the program's entry module.

`child_process.fork(modulePath)` and `cluster.fork()` run the program itself: a compiled program has no script path in `process.argv[1]`, so `fork` starts `process.execPath`, which runs the entry module again, and the child tells itself apart by the environment the parent gives it, such as `NODE_UNIQUE_ID` for a cluster worker or a variable the program sets.

## The IPC channel

`src/runtime/builtins/node-ipc-channel.zig` is the channel of node's `lib/internal/child_process.js`, `setupChannel`, the `Control` class and `_forkChild`, translated function by function and shared by both ends. A `ChildProcess` that `fork` or an `ipc` stdio entry made holds one end, and a process started with `NODE_CHANNEL_FD` in its environment gets the other end on its process object before the program runs, as node's `setupChildProcessIpcChannel` gives it.

- **The transport.** On Linux and macOS the platform layer makes a socket pair for the `ipc` stdio entry. On Windows it makes a duplex named pipe: the parent creates a uniquely named pipe with `PIPE_ACCESS_DUPLEX` and keeps that end, and the child gets a handle to the same pipe opened for reading and writing, passed in the C runtime descriptor table of its startup information at the index `NODE_CHANNEL_FD` names. Both ends read and write without blocking, and a repeating one-millisecond timer polls the channel while it is referenced.
- **The json form.** Each message is its JSON text and a newline, and each whole line the other end reads becomes one `message` event, as node's `parseChannelMessages` splits them.
- **The advanced form.** Each message is framed by its length as a big-endian uint32, as node's is, and holds the message serialized in V8's wire format by `src/runtime/builtins/node-ipc-serdes.zig`, node's `internalBinding('ipc_serdes')` (`src/node_ipc_serdes.cc`) translated over the `Serializer` and `Deserializer` of `node:v8` (`node-v8-serdes.zig`, see [v8.md](v8.md#serializer-and-deserializer)). The frame holds the length, V8's header and the value; an `ArrayBufferView` goes as a host object tagged 0 with its type index (10 for a `Buffer`), its byte length and its bytes, and any other host object tagged 1 with a copy of its own enumerable properties, as node's does. Cycles, shared references, `Map`, `Set`, `Date`, `RegExp`, `BigInt`, typed arrays, `Buffer`s and errors survive the trip, and the bytes are the ones node writes, so a jsn process and a node process can talk in this form. A value V8 cannot clone throws the `DataCloneError` node throws, and a bad host object throws `ERR_INVALID_STATE` with node's messages.
- **Internal messages.** A message whose `cmd` starts with `NODE_` is internal, as in node: `NODE_WORKER` carries the Worker protocol and `NODE_CLUSTER` the cluster protocol, and neither reaches a program's `message` listeners.
- **Writes.** A write the channel cannot take at once waits in a queue the poll timer flushes, as libuv's write queue does, and `send`'s callback runs when its message is written.

Handles cannot be sent: `send` with a `net.Socket`, `net.Server` or `dgram.Socket` throws `ERR_INVALID_HANDLE_TYPE`, and a `NODE_HANDLE` message from a node peer is answered with `NODE_HANDLE_NACK`.

## worker_threads' Worker

`src/runtime/builtins/node-worker.zig` is node's `lib/internal/worker.js` and the worker's side of `lib/internal/main/worker_thread.js`. The parent's `Worker` is an `EventEmitter`; the child's `worker_threads` module has `isMainThread` false, `parentPort`, `workerData`, `threadId` and `threadName`.

- **Start.** The parent sends node's `LOAD_SCRIPT` message with the worker's `threadId`, name, `workerData`, environment data and resource limits; the child sets its module up from them and answers `UP_AND_RUNNING`, which emits `online`.
- **Messages.** `worker.postMessage` and `parentPort.postMessage` clone the value with `structuredClone`'s rules, moving the transferred `ArrayBuffer`s, and send it as a `NODE_WORKER` message, which the other side delivers as a `message` event.
- **Errors.** An uncaught error in the worker is serialized and sent as `ERROR_MESSAGE`, or `COULD_NOT_SERIALIZE_ERROR` when it cannot be, and the parent emits it as an `error` event, then `exit` with code 1.
- **Requests.** `worker.cpuUsage()` and `worker.getHeapStatistics()` send a request the child answers with its own `process.cpuUsage()` and `v8.getHeapStatistics()`, and give a promise of the reply. A request made after the worker has gone rejects with `ERR_WORKER_NOT_RUNNING`.
- **The end.** `worker.terminate()` ends the child process and gives a promise of its exit code, and `exit` fires with the code the worker gave `process.exit`, or 1 for a terminated worker, as a terminated thread's is. `ref` and `unref` reference and unreference the channel.
- **Standard streams.** With `stdout`, `stderr` or `stdin` set, the worker's streams are the child's pipes; otherwise the worker writes to the parent's standard output and error.

Because a worker is a process, it has its own heap and its own copy of every global, as a V8 isolate gives node's workers, and `SharedArrayBuffer` memory and `Atomics` are not shared between a worker and its parent. `resourceLimits` are passed to the worker and reported back, and the runtime's heap does not enforce them. `worker.getHeapSnapshot`, `startCpuProfile` and `startHeapProfile` reject with `ERR_NOT_IMPLEMENTED`.

## node:cluster

`src/runtime/builtins/node-cluster.zig` is node's `lib/cluster.js` with `lib/internal/cluster/primary.js`, `child.js`, `worker.js` and `utils.js`. The primary half runs in a process without `NODE_UNIQUE_ID` in its environment and the worker half in one with it.

- `cluster.fork()` calls `child_process.fork` with `setupPrimary`'s settings and `NODE_UNIQUE_ID`, and the worker sets itself up with `_setupWorker` when the module evaluates, as node's `initializeClusterIPC` does before the program runs.
- The two halves exchange `NODE_CLUSTER` messages over the IPC channel: `online`, `listening`, `disconnect` and the acknowledgements, with `worker.send` carrying the program's own messages.
- `worker.disconnect()`, `worker.kill()`, `worker.isConnected()`, `worker.isDead()`, `cluster.disconnect()` and `cluster.schedulingPolicy` behave as node's.
- `setupPrimary`'s default `exec` is `process.execPath` and its default `args` are `process.argv.slice(1)`, since a compiled program has no script path.

Server handles are not shared between the primary and its workers, since the IPC channel sends no handles: a worker's `queryServer` message is answered with `UV_ENOTSUP`, so each worker listens on its own socket. `cluster.isMaster` and `cluster.setupMaster`, which node deprecates, are left out.

## Threads

Node.js's workers, forks and clusters are processes, and the threads of [`jsn:threads`](threads.md) run inside one process. Each thread has a `Runtime` of its own, and the event loop, the garbage collector and every built-in work on one `Runtime` alone. Work that node gives to libuv's thread pool, such as file system calls and `crypto.pbkdf2`, runs on the thread that asked for it when its event loop reaches it, and the compiler's own parallel stages run only while it compiles, never in a generated executable.

## Where the code is

| Part | File |
| --- | --- |
| Finding a Worker's modules | `src/lib/commonjs.zig` (`worker_specifiers`), `src/lib/compiler.zig` |
| Choosing the module a process runs | `src/runtime/runtime.zig` (`entry_module`) |
| The IPC channel | `src/runtime/builtins/node-ipc-channel.zig` |
| Serializing messages | `src/runtime/builtins/node-ipc-serdes.zig` over `src/runtime/builtins/node-v8-serdes.zig` |
| `Worker` and the worker's side | `src/runtime/builtins/node-worker.zig`, `node-worker-threads.zig` |
| `node:cluster` | `src/runtime/builtins/node-cluster.zig` |
| Starting the child process | `src/runtime/builtins/node-child-process.zig`, the `child_*` functions of `src/runtime/platform.zig` |

The examples in `examples/node/worker-threads/` and `examples/node/cluster/` run real workers and are checked against node by `scripts/test-node-worker-threads.sh` and `scripts/test-node-cluster.sh`.

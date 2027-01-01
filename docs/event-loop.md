# The event loop

The event loop runs a program's callbacks: timers, promise reactions, incoming network data, signals and the rest. It calls one callback at a time on one thread, sleeps when there is nothing to do, and ends the program when nothing is left to wait for.

It is `run_event_loop` in `src/runtime/event-loop.zig`. It is modelled on node's loop, which comes from the C library libuv, so that a program prints its lines in the order node prints them. [Where it differs from node](#where-it-differs-from-node) lists what doesn't match yet. [async.md](async.md) explains the promises, async functions and generators that run on top of it.

## One turn

The loop goes round the same steps in the same order. One trip round is a turn. An "immediate" is a callback given to `setImmediate`.

```mermaid
flowchart TB
    start([Entry module evaluated]) --> first["Run the ticks and microtasks,<br>then the due timers"]
    first --> alive{"Anything keeping<br>the program alive?"}
    alive -- no --> done([Return to run_program])
    alive -- yes --> wait["1. Wait for sockets, standard input and terminals<br>and run their callbacks,<br>or sleep until the next timer"]
    wait --> ports["2. Deliver MessagePort messages"]
    ports --> immediates["3. Run the immediates queued before this step"]
    immediates --> closes["4. Run the close callbacks<br>of message ports, then of sockets"]
    closes --> timers["5. Run the due timers"]
    timers --> last["6. Run the ticks and microtasks"]
    last --> alive
```

`async_hooks` `destroy` callbacks also run at the start of a turn and again before the timers (`drain_destroy_hooks`).

### Ticks and microtasks

Two queues are emptied after every callback, not once a turn:

- **The tick queue:** `process.nextTick` callbacks.
- **The microtask queue:** promise reactions, `await`, `queueMicrotask` and `FinalizationRegistry` callbacks.

`drain_microtasks` empties them, in rounds. Each round does this:

1. It reports failed writes to standard output, as `'error'` events on `process.stdout`.
2. It runs the whole tick queue, including ticks that ticks add.
3. It runs the whole microtask queue, including microtasks that microtasks add.
4. It delivers the signals that have arrived.

It repeats until a round finds nothing to do. Then, if a promise was rejected and has no handler, it returns the first such rejection as unhandled.

Right after the entry module, `run_program` runs the ticks before the microtasks. When the entry module or one it imports has a top-level `await`, the microtasks go first, as in node.

## What runs where

A module joins the loop in one of two ways. It either sets a hook, a function in the runtime state (`src/runtime/runtime-state.zig`) that the loop calls at a fixed step, or it queues ordinary immediates and timers. A hook stays undefined in a program that doesn't hold the module that sets it, and the loop then skips that step.

| Work | Step | How it joins |
| --- | --- | --- |
| `setTimeout`, `setInterval` (`builtins/timer.zig`) | 5 | `start_timer`, `run_timers` |
| `setImmediate` (`builtins/timer.zig`) | 3 | `queue_immediate`, `run_immediates` |
| `process.nextTick` | After each callback | `tick_hook`, set in `node-globals-process.zig` |
| Signals | After each callback | `signal_hook`, set in `node-globals-process.zig` |
| TCP, Unix and UDP sockets, and what runs over them: `node:http`, `node:http2`, `fetch`, `WebSocket` | 1 | `io_hook`, set in `node-net.zig` |
| A TCP or Unix socket's `'close'` event | 4 | `io_close_hook`, set in `node-net.zig` |
| `MessagePort` and `BroadcastChannel` | 2, and 4 for closing | `message_hook`, set in `node-messaging.zig` |
| Asynchronous `node:fs`, `node:dns`, `node:crypto` and `node:zlib` calls | 3 | Immediates |
| `fs.watch`, `fs.watchFile` | 5 | Timers that check the file again |
| Standard input and terminal streams | 1 | `descriptor-reads.zig` |
| Child processes | 3, or 5 | An immediate that looks at every child, a millisecond apart, or a timer when none keeps the program alive |
| Messages to and from a `Worker`, a fork or a cluster worker | 3 and 5 | A one-millisecond timer on each end; the parent also reads them when it looks at the child |

### Timers

Timers of the same duration wait in one list, in the order they started. The lists wait in a heap, a structure that keeps the earliest on top, ordered by when they are due and then by age. `run_timers` takes each due list in turn, and `run_timer_list` runs its due timers.

- A delay outside 1 to 2^31 - 1 ms becomes 1 (`clamp_delay`).
- A timer counts from the moment it is set, not from the start of the turn (`get_libuv_now`).
- An interval's next run counts from just before its callback was called.
- `refresh()` starts a timer again from now, even from its own callback.

### Immediates

`run_immediates` runs only the immediates that were queued when it started. One that an immediate adds waits for the next turn. An `unref()`ed one doesn't keep the program alive, and runs with the others when something else does.

### Sockets

`poll_io` calls the hook, `poll_hook_body` in `node-net.zig`, with the longest it may wait. The hook starts pending listens and connects, asks the operating system which sockets are ready, and reads, writes, accepts or connects on each. It runs the ticks and microtasks after each socket's callbacks, and after each listen it starts, whose 'listening' listeners node runs from a tick: a promise such a listener resolves resumes before the poll waits, and a turn that started a listen does not wait at all, since its listeners may have queued a timer or an immediate the wait did not count (`start_pending`). A destroyed socket waits for step 4 to emit `'close'`. [networking.md](networking.md#how-a-socket-runs) and [dgram.md](dgram.md) explain the rest.

### Reads of a descriptor

`process.stdin` and `node:tty`'s `ReadStream` read a pipe, a terminal or a file that is not a socket. `start` in `src/runtime/descriptor-reads.zig` adds a read to `rt.descriptor_reads`, and step 1 waits for it (`poll`) and then runs its callback with the bytes, with the ticks and microtasks after it. A read runs its callback once, so a stream that wants more starts another. `stop` takes a read back, and `set_referenced` says whether it keeps the program alive.

The platform waits with `ppoll` on Linux and with `select` on macOS, which libuv uses for terminals too, and reads once something is there (`wait_for_reads` in `platform.zig`). On Windows nothing waits for a console or an anonymous pipe, so a thread makes each read, as libuv's does, and the loop waits for the thread to end. The thread touches only the read's own `WaitingRead`. What it reads after `stop` waits for the next `start`, and it is called off only when the runtime is freed (`cancel_waiting_read`).

### Files and other work node does on other threads

node hands file operations, name lookups, compression and slow cryptography to a pool of threads. jsn has no such pool. It queues an immediate, and the whole operation runs inside it, so a large file read or a slow name lookup holds up everything else until it is done.

### Child processes and workers

A `Worker`, a fork and a cluster worker are each a process of their own, with an event loop of its own. While a child runs, `poll_step_body` in `node-child-process.zig` reads its pipes, checks whether it has ended, sleeps a millisecond and queues itself again, so the parent's loop goes round about once a millisecond. A child keeps the program alive until its `unref()`, and so does each of its output pipes until its end or its own `unref()` (`keeps_loop_alive`). When no child does, the step waits on an unreferenced timer in place of the immediate. `node-ipc-channel.zig` carries the messages. See [child-process.md](child-process.md) and [worker-threads.md](worker-threads.md).

### Signals

The operating system can interrupt the program anywhere, so the handler only sets the signal's bit in `pending_signal_mask` in `platform.zig`. `deliver_pending_signals` later takes the bits and calls the hook once for each, which emits the event on `process`.

## Waiting

Step 1 picks the first of these that fits. "Referenced" means that it counts toward keeping the program alive, which timers, sockets and children do until the program calls `unref()` on them.

| When | What it does |
| --- | --- |
| A socket or server is open | Polls the sockets until one is ready or the next timer is due. Doesn't wait if an immediate, a port message or a close callback is waiting. With a read of a descriptor waiting too, polls for a millisecond at most and then looks at the read. |
| A read of a descriptor is waiting | Waits for it, for as long as for a socket. |
| A port message or a close callback is waiting | Doesn't wait. |
| A timer is set and no immediate that keeps the program alive is waiting | Sleeps until the timer is due (`wait_for_timers`). |
| An immediate is waiting | Doesn't wait. |
| Only signal listeners or message ports are left | Sleeps 10 ms (`sleep_idle`). |

While the program listens for a signal, no wait is longer than 10 ms (`signal_wait_cap_nanoseconds`), because a signal doesn't reliably end a wait.

`src/runtime/platform.zig` picks the system call:

| | Linux | macOS | Windows |
| --- | --- | --- | --- |
| Sleep | `nanosleep` | `nanosleep` | `Sleep`, in whole milliseconds |
| Poll sockets | `ppoll` | `poll` | `WSAPoll` |
| Clock | `clock_gettime` | `clock_gettime` | `QueryPerformanceCounter` |
| Catch signals | `rt_sigaction` | `sigaction` | `SetConsoleCtrlHandler`, for Ctrl+C and Ctrl+Break only |

The time spent waiting is added up for `performance.nodeTiming.idleTime` and `performance.eventLoopUtilization()` ([perf-hooks.md](perf-hooks.md#histograms-and-event-loop-readings)).

## What keeps a program alive

The loop goes on while `is_alive` finds any of these:

- a referenced timer;
- an immediate that hasn't been `unref()`ed;
- a listener for a signal;
- a referenced open socket or listening server;
- a referenced read of standard input or a terminal;
- a referenced `BroadcastChannel`, or a `MessagePort` that something listens to for messages;
- a port or socket whose close callback hasn't run;
- a queued `async_hooks` `destroy` callback.

A running child, or an open pipe of its output, counts through its immediate, and a message channel through its timer. Each stops counting after its own `unref()`. In a worker or fork, the channel counts only while something listens for its messages or its end.

A pending promise does not keep a program alive.

## How it ends

`run_program_status` in `runtime.zig` calls the loop and decides what happens when it returns:

- **Nothing is left.** It emits `'beforeExit'`, and runs the loop again if a listener started more work.
- **An exception nothing caught, or an unhandled rejection.** It calls `uncaught_hook`, which emits `'unhandledRejection'` or `'uncaughtException'`. If a listener takes it, the loop starts again from the top. If not, the program writes `Uncaught` and the value to standard error, and the exit code is 1. If the listener itself throws, the exit code is 7 and `'exit'` is not emitted.
- **The entry module still waits at a top-level `await`.** The program prints node's warning, and the exit code is 13.

Otherwise the exit code is 0. `run_program` then emits `'exit'`, whose listeners can change the code through `process.exitCode`.

`process.exit()` emits `'exit'` and ends the program at once, without going back to the loop.

## Where it differs from node

The order of the steps is node's. These differ:

- **Slow work blocks.** File operations, name lookups, compression and slow cryptography run on the loop's own thread, as [explained above](#files-and-other-work-node-does-on-other-threads). Their callbacks run with the immediates, where node runs them in step 1.
- **Signals can come sooner.** They are delivered between two immediates or two timers, where node waits for step 1.
- **After an exception in an immediate,** the due timers run before the immediates that are left. node runs the immediates first.
- **`'rejectionHandled'` is never emitted** when a handler is added to a rejection already reported.
- **Child processes and message channels are checked every millisecond,** where node sleeps until one has something to say.

## Changing it

- **New work that waits for the operating system** needs all three of these: a hook the loop calls, a count that `is_alive` reads, and a limit on the wait in step 1 so that the loop doesn't sleep through it. `io_hook`, `io_referenced` and `io_closing` are the example to follow.
- **After calling JavaScript** from a hook, run the ticks and microtasks with `drain_microtasks`, and return at once if it doesn't complete. Skipping this changes the order of a program's output.
- **Compare the order with node,** not with the documentation. Look at libuv's `uv_run`, and at node's `lib/internal/timers.js` and `lib/internal/process/task_queues.js`.

## Tests

- **Unit tests:** `src/runtime/event-loop.test.zig` stops the clock and moves it by hand, so it doesn't have to wait. Run it alone with `zig build test-file -Dtest-files=src/runtime/event-loop.test.zig`. Each module that sets a hook has its own `.test.zig` file.
- **Smoke tests:** these compare the output with node's, line by line.

| Script | What it covers |
| --- | --- |
| `scripts/test-async-job-ordering.sh` | Microtasks, timers and immediates |
| `scripts/test-builtins-timers.sh`, `scripts/test-node-timers.sh` | Timers |
| `scripts/test-node-process.sh` | `nextTick`, signals, exit and uncaught exceptions |
| `scripts/test-node-globals.sh` | Message ports |
| `scripts/test-node-net.sh`, `scripts/test-node-dgram.sh` | Sockets |
| `scripts/test-node-child-process.sh`, `scripts/test-node-worker-threads.sh` | Child processes and workers |

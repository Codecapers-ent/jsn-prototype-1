# Child processes

`node:child_process` runs other programs: `spawn`, `exec`, `execFile` and `fork` start a child and give a `ChildProcess`, an `EventEmitter` with `stdin`, `stdout` and `stderr` streams, `pid`, `exitCode`, `signalCode`, `killed`, `spawnfile` and `spawnargs`, and the `spawn`, `exit`, `close` and `error` events. `spawnSync`, `execSync` and `execFileSync` run a child to its end before returning. The implementation is `src/runtime/builtins/node-child-process.zig`, a translation of node's `lib/child_process.js` and `lib/internal/child_process.js` from v26.15.0: argument normalization, option validation, the shell transformation, `exec`'s output gathering with `maxBuffer`, `timeout` and `killSignal`, and the error forms all follow node's code.

```mermaid
flowchart LR
  program[Program] --> module[node-child-process.zig]
  module --> platform[platform.zig child_spawn / child_wait]
  platform --> linux[Linux fork and execve]
  platform --> macos[macOS fork and execve]
  platform --> windows[Windows CreateProcessW]
  module --> poll[Poll step on the immediate queue]
  poll --> streams[Child stdio streams]
  poll --> events[exit and close events]
```

## How a child runs

The platform layer starts the child: pipes for the stdio entries that ask for them, the parent's own descriptors for `inherit`, `/dev/null` for `ignore`, a given descriptor duplicated for a number or a stream with an `fd`, and an extra pipe for an `ipc` entry. A file without a slash is looked up in the `PATH` of the environment the child gets. A start that fails, such as a missing command or working directory, is reported back through an error pipe on POSIX, so `spawn` emits `error` with the system error and then `close` with the negative errno, and `spawnSync` gives the error in its result, as node does. `detached` puts the child in its own session and process group on POSIX, and `kill` then signals the group. `uid` and `gid` are set in the child before it runs the file. The child first puts every signal back to its default action, as libuv does, since the SIGPIPE and SIGXFSZ that jsn ignores would stay ignored in the program it runs. The shell option runs `/bin/sh -c` on POSIX and `cmd.exe /d /s /c` on Windows, with the command and arguments joined as node joins them.

The event loop waits only for sockets, not for pipes ([event-loop.md](event-loop.md#child-processes-and-workers)), so a poll step on the immediate queue reads the output pipes without blocking, writes queued stdin and IPC bytes, checks the timeout and waits for the exit without blocking, a millisecond between steps. Output goes to the child's streams as `Buffer` chunks and, for `exec` and `execFile`, into the gathered buffers the callback receives. `exit` fires when the child ends and its pipes are drained, `close` after it, as node's order gives for a child whose streams end with it. Each step reads a child's IPC channel before it checks for the exit, and when that read ends the channel, the exit waits for the next step, so a child that disconnects and then exits gives `disconnect`, which comes on the tick after the channel's end, before `exit`, as libuv's order gives it in node. A child can close its end of the channel and exit between that read and the check for the exit, which on a slow machine gave `exit` first: so when the check finds the child gone, the step reads the channel again, since a child that has exited holds no end of it, and when that read ends the channel, the step keeps the exit it reaped (`reaped` on the child's record) and gives it on the next step, after `disconnect`. `unref` stops the poll steps from keeping the program alive.

The `cwd` option and `fork`'s module path go through `validated_path`, node's `getValidatedPath`: a file URL becomes its path through `fileURLToPath`, whose own errors are thrown as they are (so a file URL with no drive letter is `ERR_INVALID_FILE_URL_PATH` on Windows), and the path must then be a string or a `Uint8Array` with no null byte. A `cwd` of `null` is no working directory, as node's `cwd != null` test gives. `fork` validates its module path before it looks at `args`, as node's does.

Destroying one of the child's streams closes the parent's end of that pipe (`stream_destroy_body`), so a child reading it sees the end and a child writing to it gets `EPIPE`.

The synchronous forms run the same spawn and then loop in place: write the `input`, read the pipes, wait, and end the child with the kill signal on `timeout` or output past `maxBuffer`, giving `ETIMEDOUT` or `ENOBUFS` in the result error, as node does.

## IPC and fork

`fork` runs `options.execPath` or `process.execPath` with the module path and arguments, `silent` choosing pipes or inherited streams, and an `ipc` stdio entry unless the program arranged stdio itself. A compiled program has no script path, so a forked jsn program runs the program again and tells itself apart by its environment, and it answers on the channel with `process.send`. The channel, its `json` and `advanced` forms and how both ends set it up are in [worker-threads.md](worker-threads.md#the-ipc-channel), with `Worker` and `node:cluster`, which run over it.

## Differences from node

- Pipe reading polls instead of waiting on descriptor readiness, so data and exit events can arrive a turn later than node's, and a running child brings the loop round every millisecond. Event order within a child matches node's: `spawn`, data, `exit`, `close`.
- The child's stdio streams are `node:stream` `Readable` and `Writable` streams, where node's are sockets. Their stream behaviour matches; socket-only properties such as `remoteAddress` are absent.
- `process.execPath` is the generated executable, so spawning it with `-e` runs the compiled program again rather than evaluating the text, which jsn bans. Spawning it with a marker in the environment is how a program runs itself as its own child.
- Windows signal delivery follows the platform layer: `SIGTERM` and `SIGKILL` end the child, other signals cannot be delivered there.
- The stdio arrangement holds at most 64 entries, where node sets no limit; a longer stdio array is refused with node's invalid stdio error.
- The `signal` option is watched on the poll step rather than through its abort event, so an abort ends the child and gives the `AbortError` a step later than node's.

## Examples

The programs in `examples/node/child-process/` cover each part: `spawn.js` (spawn, streams, exit and close), `exec.js` (exec, execFile and a failing command), `sync.js` (spawnSync, execSync, execFileSync and a missing command), `stdin.js` (writing to a child's stdin, asynchronous and synchronous input), `fork.js` (fork with an IPC channel), `options.js` (env, cwd and ignored stdio), `kill.js` (kill with a signal and the timeout option), `errors.js` (a missing command's error event and bad arguments), `abort.js` (an `AbortSignal` ending exec and spawn) and `promisify.js` (`util.promisify` over exec and execFile). `scripts/test-node-child-process.sh` runs them against node.

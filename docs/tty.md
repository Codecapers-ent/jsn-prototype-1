# node:tty

`node:tty`, in `src/runtime/builtins/node-tty.zig`, is node's `lib/tty.js` from v26.15.0 written in Zig, function by function, with `internal/tty.js` for `getColorDepth` and `hasColors` and `internal/readline/callbacks.js` for the cursor functions a `WriteStream` delegates to. It gives `isatty`, `ReadStream` and `WriteStream`, in node's export order, with the same values in the default export object.

## isatty and the stream constructors

`isatty(fd)` gives true only for an integer descriptor from 0 to 2147483647 that the platform layer reports as a terminal: a `TCGETS` ioctl on Linux, `isatty` on macOS and `GetConsoleMode` on Windows, where only the three standard streams can answer because the runtime holds no table from a descriptor past those to its handle. Every other value gives false.

Both constructors are plain functions, as node's are, so a call without `new` gives a new stream and a subclass makes instances of the subclass. The descriptor is checked as node's `fd >> 0 !== fd || fd < 0` checks it, so a symbol or bigint descriptor throws the conversion error and any other value node does not accept throws `ERR_INVALID_FD`. A descriptor that cannot be a tty handle throws `ERR_TTY_INIT_FAILED`, a `SystemError` whose `info` holds errno -22, code `EINVAL`, message `invalid argument` and syscall `uv_tty_init`: a terminal descriptor can be a handle, and so can a pipe or a socket descriptor, and any other descriptor cannot: a regular file, a directory, a character device that is no terminal such as `/dev/null`, and a closed descriptor among them. On Windows a descriptor past the standard streams cannot, for the reason `isatty` gives above.

A `ReadStream` spreads its options over `readableHighWaterMark` 0, the tty handle and `manualStart` true, as node spreads them into the socket options, then holds `isRaw` false, `rawMode` false and `isTTY` true. A `WriteStream` sets its handle blocking, as node does to keep terminal output from interleaving, and holds `columns` and `rows` where the handle gives a window size, which a pipe does not.

```mermaid
flowchart LR
    fd["new WriteStream(fd)"] --> check["descriptor check<br/>ERR_INVALID_FD"]
    check --> handle["tty handle<br/>ERR_TTY_INIT_FAILED"]
    handle --> stream["Duplex stream<br/>read, write, destroy workings"]
    stream --> size["setBlocking, then<br/>columns and rows"]
```

## The handle, raw mode and window size

Each stream holds its tty handle as `_handle`, with `getWindowSize`, `setRawMode` and `setBlocking` as node's handle prototype gives them, and the `fd`, `bytesRead`, `bytesWritten` and `writeQueueSize` readings. An options `handle` a caller spreads in becomes the stream's `_handle`, as node's socket takes it, so `setRawMode` and `_refreshSize` work through it.

`setRawMode(mode)` takes true, false, `"raw"` and `"io"`, throwing `ERR_INVALID_ARG_VALUE` for another string, and gives the receiver back. It hands node's mode number to `_handle.setRawMode` where the receiver holds a handle, and a failure the handle gives is emitted as an `error` event with node's `ErrnoException` message, leaving `isRaw` and `rawMode` as they were. The platform layer puts the terminal in the mode libuv gives: input flags for break, parity, stripping, line endings and flow control cleared, echo, canonical input, signals and extensions cleared, eight-bit characters with no parity, and a read waiting for one byte, with output post-processing cleared in `io` mode and kept in `raw` mode. The settings the terminal had are kept with the stream, so normal mode restores them, and normal mode with no settings kept does no work, as node's handle gives on a pipe. On Windows the console mode's line, echo and processed input bits are cleared, with virtual terminal input set in `raw` mode.

`_refreshSize()` reads the size through `_handle.getWindowSize`, stores a changed `columns` and `rows` and emits `resize`, and emits the failure as an `error` event where the size cannot be read. `getWindowSize()` gives `[columns, rows]` as they stand. The size comes from `TIOCGWINSZ` on Linux and macOS and from `GetConsoleScreenBufferInfo` on Windows.

## Colour depth and the cursor methods

`getColorDepth(env)` and `hasColors(count, env)` follow `internal/tty.js` check by check in its order: `FORCE_COLOR`, with the warning node gives once where a colour-disabling value is also set, the colour-disabling values and a dumb `TERM`, the Windows release, `TMUX`, Azure DevOps, the CI environments in node's order, TeamCity, the terminal programs node knows, `COLORTERM` and `TERM` with node's exact table and patterns. With no environment argument the process environment is read, so assignments to `process.env` are seen. `hasColors` takes an environment in the count's place where no environment is given, and validates any other count as an integer from two up before the depth is read.

`cursorTo`, `moveCursor`, `clearLine` and `clearScreenDown` write node's escape sequences to the receiver and give what its `write` gives, validating the callback first, queueing it on the next tick with null where node does no work, and throwing `ERR_INVALID_ARG_VALUE` for a NaN coordinate and `ERR_INVALID_CURSOR_POS` for a row with no column.

## Where it departs from node

The streams sit over `node:stream`'s `Duplex`, where node puts them over `net.Socket`, because jsn has no `node:net` yet. A tty stream is therefore not an instance of a socket class, holds none of a socket's properties such as `connecting` or `server`, and has no socket methods such as `connect` or `address`; its options are checked by `Duplex` where node checks them as socket options, so an option a socket refuses, such as `objectMode`, is taken where node throws. The read, write and destroy workings move bytes through the descriptor in the platform layer, so an options `handle` does not take over the stream's reading and writing as node's socket handle does. `_handle` is an own property of the stream, where node holds it behind `net.Socket`'s accessor, and the handle's prototype holds the readings and methods named above without the rest of node's stream handle prototype. A descriptor read waits for bytes in the platform layer, so a flowing terminal stream holds later turns until input arrives, as `process.stdin` does in jsn. `process.stdin`, `process.stdout` and `process.stderr` are not tty streams yet, so they hold no `setRawMode`, `columns` or `rows` from this module, and no `resize` event is emitted when the terminal changes size, because nothing calls `_refreshSize` on a signal yet. A handle `getWindowSize` argument that is no array throws a `TypeError`, where node's handle stops the process on its own check.

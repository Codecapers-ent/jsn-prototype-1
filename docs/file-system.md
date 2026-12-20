# The file system: node:fs and node:fs/promises

`node:fs` and `node:fs/promises`, in `src/runtime/builtins/node-fs.zig`, are node's file system modules written in Zig. A program imports them as `node:fs` and `node:fs/promises`, or by the bare names `fs` and `fs/promises`. `fs.promises` is the same object `node:fs/promises` gives as its default export, as node's is, and the two modules share one `fs.constants` object.

## What it gives

Every operation node gives in its three forms where node has them: the synchronous form (`readFileSync`), the callback form (`readFile`) and the promise form (`fs.promises.readFile`). That covers reading and writing whole files, opening, closing, reading and writing at an offset, `readv` and `writev`, `stat`, `lstat` and `fstat` with the `bigint` and `throwIfNoEntry` options, `access`, `existsSync`, `mkdir` with the recursive option, `rmdir`, `rm`, `unlink`, `rename`, `link`, `symlink`, `readlink`, `realpath` with its `native` form, `chmod`, `chown`, `lchown`, `utimes`, `lutimes`, `futimes`, `truncate` and `ftruncate`, `fsync` and `fdatasync`, `copyFile` with `COPYFILE_EXCL`, `cp`, `mkdtemp`, `mkdtempDisposableSync`, `mkstemp`, `readdir` with `withFileTypes` and the recursive option, `opendir`, `glob` and `globSync`, `statfs`, `openAsBlob`, `watch`, `watchFile` and `unwatchFile`, and the classes `Stats`, `Dirent`, `Dir`, `ReadStream`, `WriteStream` (also named `FileReadStream` and `FileWriteStream`) and `Utf8Stream`, with `fs.constants` and `_toUnixTimestamp`. `fs/promises` gives its operations, `open` giving a `FileHandle`, `mkdtempDisposable`, and `watch` and `glob` as async iterators.

`fs.exists` is left out, as node deprecates it (DEP0013); `existsSync` is there. `lchmod` and `lchmodSync` are undefined away from macOS, as node's are there, and `fs.promises.lchmod` rejects with `ERR_METHOD_NOT_IMPLEMENTED` away from macOS, as node's does.

## How an operation runs

Each operation is one Zig function in `node-fs.zig` that takes the operation's arguments as values and gives a result record: the value the synchronous form returns, the value the promise form resolves with, and the arguments the callback form calls back with after the error. The three forms are three bodies over that one operation. The synchronous body runs it at once. The callback and promise bodies queue it on the immediate queue, so the work and the callback happen after the current turn, as node's do, and a failure reaches the callback or rejects the promise instead of throwing. Argument checking therefore happens when the queued operation runs, where node checks some arguments in the turn that asks; a missing callback still throws at once, as node's does.

A path argument is a string, a `Buffer` or `Uint8Array` of path bytes, or a file `URL`, read through `node:url`'s `fileURLToPath`. A path holding a null byte throws node's `ERR_INVALID_ARG_VALUE`. Data to write is a string in an encoding, a `Buffer` or other view, or an iterable of chunks. Bytes move between the module and a `Buffer` through `Buffer.from` and a latin1 conversion, so a view of any element kind gives its raw bytes and a read fills the caller's buffer in place.

A failed system call throws, or delivers, node's system error: an `Error` whose message is `CODE: description, syscall 'path'`, with ` -> 'dest'` where a second path took part, holding `code`, `errno` (negative, as node gives it), `syscall`, `path` and `dest`. Windows error codes are mapped to the error names node reports for them, as libuv maps them.

```mermaid
flowchart LR
    program["Program: fs.readFile(path, cb)"] --> module["node:fs<br/>node-fs.zig"]
    module --> queue["Immediate queue"]
    queue --> operation["Operation: readFile"]
    operation --> platform["Platform layer<br/>platform.zig"]
    platform --> system["Operating system"]
```

## The platform layer

The module reaches the operating system only through `src/runtime/platform.zig`, which gains a file layer for this module: opening, closing, reading and writing at an offset, stat by path and by descriptor, access, making and removing folders, unlinking, renaming, linking, symbolic links and reading them, realpath, chmod and chown by path and descriptor, truncate, utimes, fsync, reading a folder one entry at a time, and statfs. Each function gives the system error number, zero on success: an errno on Linux and macOS and a Windows error code on Windows, which the module maps to node's error names. Open flags cross the layer in jsn's own bits, which each system translates from node's flag strings and from the numeric flags `fs.constants` gives.

On Linux the layer makes raw system calls, as the rest of the platform layer does. On macOS it calls libSystem functions through the imports table, appended after the existing entries so no index moves, mirrored in `src/lib/os-imports.zig`. Six of those functions have two names in libSystem: x86_64 has `stat`, `lstat`, `fstat`, `fdopendir`, `readdir` and `statfs` in `$INODE64` forms that fill the structs with 64-bit inodes, and its unsuffixed forms fill older structs, while arm64 has only the unsuffixed forms, which fill the 64-bit structs. The table holds both names of each as weak imports, so one executable layout serves both processors, and `platform-macos.zig` picks the index for the processor it is built for (`stat_index` and the rest). The test binary links the unsuffixed name for both entries on arm64 (`host_import_name` in `src/runtime/test-runtime.zig`). On Linux the `O_DIRECTORY` and `O_NOFOLLOW` bits differ too: aarch64 has 0o40000 and 0o100000, where x86_64 has 0o200000 and 0o400000, which on aarch64 mean `O_DIRECT` and `O_LARGEFILE`. On Windows it calls kernel32 through the same table, converting paths between UTF-8 and UTF-16, and a descriptor is a Windows handle. A `Stats` mode on Windows is made from the file attributes in POSIX form, as libuv makes it.

## Streams, handles and watching

`createReadStream` and `createWriteStream` make a `Readable` or `Writable` from `node:stream` with the file reading and writing as its implementation, then give it the `ReadStream` or `WriteStream` prototype and node's own properties: `fd`, `path`, `flags`, `mode`, `start`, `end`, `pos`, `bytesRead` or `bytesWritten`, `close` and `pending`. The file opens on the immediate queue and the stream emits `open` with the descriptor and `ready`, as node's does; a failed open destroys the stream with the error. A read stream reads in chunks of its highWaterMark, honouring `start` and `end`, and pushes `null` at the end of the file. Closing follows `autoClose`: a stream that opened its file closes it, and a stream given a descriptor leaves it open unless `autoClose` asks otherwise.

A `FileHandle` is an `EventEmitter` holding a descriptor, with node's methods running the same operations on that descriptor and giving promises, `readLines` giving an async iterator of lines, `readableWebStream` giving a web `ReadableStream` of the remaining bytes, and `createReadStream` and `createWriteStream` over the descriptor without closing it. `Utf8Stream` is a `Writable` buffering text to a file, flushing at its minimum length, with `flush`, `flushSync` and `reopen`, as node's sonic-boom based stream does.

`watch`, `watchFile` and the `fs/promises` `watch` iterator poll the path's stat on a timer, at the interval the options name (100 milliseconds for `watch`, node's 5007 for `watchFile`), and report `change` when the size or modification time moves and `rename` when the path appears or goes away. Polling is how this module watches on every system, where node uses each system's own watching; the events, their names and the `FSWatcher` close, ref and unref methods are node's. A recursive watch watches the named path itself; changes inside a watched folder's subfolders are not reported yet.

## What differs from node

- Callback and promise operations run on the immediate queue and do their work there, where node does the work on its thread pool. The order against timers and immediates is the immediate queue's order, and a large read holds the event loop while it runs.
- Argument checking for the callback and promise forms happens when the queued operation runs, so an invalid path reaches the callback or rejects the promise, where node throws for some invalid arguments in the turn that asks.
- `openAsBlob` and `openAsBlobSync` are a translation of node's `lib/fs.js`: they check the options, the `type` option and the path, and stat the file, in that order, before anything else, so `openAsBlob` throws those errors, a missing file's `ENOENT` with the syscall `stat` among them, before it gives a promise, through the `resolved` form of `fs_functions` in `node-fs.zig`, which runs the operation now and gives `Promise.resolve` of its result. The Blob holds the file's bytes as they were when it was made, where node's Blob reads the file each time it is read.
- `Dir` reads its folder's entries when it is made, where node reads them as `read` asks; a folder changed between `opendir` and `read` gives the entries as they were.
- `glob` matches by byte with `*`, `?`, character classes, brace alternatives and `**` segments, and gives paths relative to the working folder or the `cwd` option. Node's glob also gives `Dirent` objects with the `withFileTypes` option and follows its own rules for dotfiles and symlinked folders, which this leaves aside.
- `cp` copies files, folders and symbolic links with the recursive, force, errorOnExist, dereference and preserveTimestamps options; the `filter` and `mode` options are read and left alone.
- `Stats` holds node's fields and time getters; the `atimeInstant` and related Temporal getters are not there, and a bigint `Stats` gives its nanosecond fields as `BigInt`.
- The `signal` option is checked before an operation starts, so an already-aborted signal gives its reason; aborting while an operation waits does not call it off.

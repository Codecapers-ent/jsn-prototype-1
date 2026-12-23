# Compression: node:zlib and CompressionStream

jsn gives node's `node:zlib` module and the `CompressionStream` and `DecompressionStream` globals, implemented in Zig in the runtime with no embedded JavaScript. [node-modules.md](node-modules.md) explains how built-in modules work and [streams.md](streams.md) how the stream classes work.

## What it gives

- The deflate family in every form node gives: `deflate`, `inflate`, `gzip`, `gunzip`, `deflateRaw`, `inflateRaw` and `unzip`, each as a synchronous function (`gzipSync`), a callback function (`gzip`) and a `Transform` stream class with a factory (`Gzip`, `createGzip`). Options are node's: `level`, `windowBits`, `memLevel`, `strategy`, `chunkSize`, `flush`, `finishFlush`, `dictionary`, `info` and `maxOutputLength`, validated with node's errors.
- Brotli in the same three forms (`brotliCompress`, `BrotliCompress`, `createBrotliCompress` and the decompression pair), with the `params` option read and validated.
- Zstd in the same three forms (`zstdCompress`, `ZstdCompress`, `createZstdCompress` and the decompression pair), with the `params` option read and validated.
- `crc32` and `crc32c`, continued from a starting value.
- The `constants` object with every zlib, brotli and zstd constant in node's order, and the frozen `codes` object mapping the zlib result codes to their names and back.
- The ZIP archive API: `ZipEntry`, `ZipBuffer`, `ZipFile`, `createZipArchive`, `createZipArchiveSync`, `zipFiles`, `getMaxZipContentSize` and `setMaxZipContentSize`, with node's `ExperimentalWarning` on first use. Entries hold stored, deflated or zstd content; a foreign archive's other methods list and give their raw bytes, and reading their content throws `ERR_ZIP_UNSUPPORTED_FEATURE`, as node's does.
- `CompressionStream` and `DecompressionStream` as globals and in `node:stream/web`, for the formats node gives: `"gzip"`, `"deflate"`, `"deflate-raw"` and `"brotli"`.

```mermaid
flowchart LR
    program[/"import zlib from 'node:zlib'"/] --> module["node-zlib.zig<br/>the JavaScript surface"]
    module --> stream["node-zlib-stream.zig<br/>ZlibBase, Zlib, the zlib classes<br/>and their convenience functions"]
    stream --> zbinding["node-zlib-binding.zig<br/>the native Zlib handle"]
    zbinding --> zlib["zlib 1.3.1<br/>an unmodified dependency"]
    module --> core["node-zlib-core.zig<br/>zstd, checksums, the ZIP and web stream paths"]
    module --> brotli["node-brotli-core.zig<br/>brotli decode and encode"]
    module --> zipcore["node-zip-core.zig<br/>ZIP archive read and write"]
    globals[/"new CompressionStream('gzip')"/] --> web["node-web-streams.zig"]
    web --> core
    web --> brotli
```

## How it works

The module surface is `src/runtime/builtins/node-zlib.zig`. Each operation is one entry in a table giving its kind, class name, factory name and mode number.

The seven zlib modes (`Deflate`, `Inflate`, `Gzip`, `Gunzip`, `DeflateRaw`, `InflateRaw` and `Unzip`) are a translation of node's `lib/zlib.js` over a port of node's native binding, `src/node_zlib.cc`:

- `node-zlib-binding.zig` ports `ZlibContext` and `CompressionStream<ZlibContext>`: the binding's `Zlib` class with `init`, `params`, `reset`, `write`, `writeSync` and `close`, which drive zlib 1.3.1 through its C interface with node's allocator, error messages and codes, gunzip's detection of a second member, `UNZIP`'s choice by the first bytes, and the retry with the preset dictionary. A `write` does its work at once and calls back from `setImmediate`, where node's runs on the thread pool and calls back from the loop.
- `node-zlib-stream.zig` translates `ZlibBase`, `Zlib` and the seven classes, as plain functions whose prototypes chain as node's do: the option checks in node's order, `_transform`, `_flush`, `_final`, `flush`, `params`, `reset`, `close`, `_destroy` and `_processChunk`, `processChunkSync`, `processCallback` and the error handlers. Output arrives as zlib gives it, on every flush.
- The same file translates `createConvenienceMethod` for the seven modes: `deflateSync(buffer)` without options drives a default handle directly with node's scratch buffer (`zlibBufferSyncWithDefaults` and `processSyncWithDefaults`), with options it is `zlibBufferSync(new Deflate(opts), buffer)`, and `deflate(buffer, opts, callback)` is `zlibBuffer`, which processes the whole input with the finish flush in one write unless the engine is handed back (`info`) or a custom `flush` is set, and otherwise ends the stream with the input and gathers its output, with node's growth of the output buffer and its `maxOutputLength` check.

zlib 1.3.1 is fetched by `build.zig.zon` from zlib's own release and built, unmodified, with `Z_SOLO` by `link_zlib` in `build.zig` into each runtime image and the runtime tests, so a compiled program carries it and needs no shared library. `Z_SOLO` leaves zlib's file functions and its default allocator out, so the binding passes node's `AllocForZlib` and `FreeForZlib`, which keep each block's size before it, as the runtime's allocator needs.

Brotli and zstd keep jsn's earlier streams for now: they gather their input chunks and give the whole output when the stream ends, running the operation on the immediate queue. `flush`, `params`, `reset` and `close` are on a shared prototype between those classes and `Transform`.

The brotli, zstd, ZIP and web stream paths use three files that import only the standard library, so their tests run without the runtime:

- `node-zlib-core.zig` holds the CRC-32, CRC-32C and Adler-32 checksums, which `crc32`, the ZIP archives and the web streams use, deflate compression through the standard library compressor at the level asked for, an inflate decoder written for jsn so a preset dictionary works as history, the gzip and zlib wrappers with their header and footer checks (a gzip input may hold several members), `unzip` choosing by the identification bytes, and zstd frames.
- `node-brotli-core.zig` holds the brotli decoder and encoder.
- `node-zip-core.zig` holds the ZIP archive reader and writer: central directory parsing including zip64, stored and deflated entries, and archive writing with DOS times and mode attributes. `ZipFile` reads and writes the archive file through `node:fs`.

`CompressionStream` and `DecompressionStream` are in `node-web-streams.zig` beside the other web stream classes, over the same cores. Their input gathers and the output comes when the writable side closes.

## What differs from node

For the seven zlib modes:

- A handle's `write` does its work at once and calls back from `setImmediate`, where node's runs on the thread pool, so a long operation blocks the event loop, as the file operations do. The order of callbacks and events is node's.
- A gzip header's last byte names the system: zlib writes the one it was built for, 3 for Unix, 19 for macOS and 10 for Windows. A runtime image is built once for each processor and runs on every system, so the binding sets the byte of the system the program runs on with zlib's `deflateSetHeader` (`gzip_os_code` in `node-zlib-binding.zig`), where node leaves it to zlib, and the header is node's on each system.
- Node warns with DEP0184 when a class is called without `new`; jsn leaves the deprecated call's warning out and makes the instance, as it did before, without the warning.

For brotli and zstd, which still use jsn's earlier streams:

- A stream gives its output at the end rather than as input arrives, so `flush` calls back without emitting, and a program that reads a long stream piece by piece sees one piece. The bytes are the same.
- Brotli compression gives stored meta-blocks, so the output is a little larger than the input rather than smaller. Brotli decompression reads every stream node produces.
- Zstd compression gives a frame of raw blocks, so the output is a little larger than the input. Zstd decompression reads node's frames through the standard library decoder.
- The brotli and zstd `params` options are read and validated, and the encoder does not act on them.
- Trailing bytes after a brotli or zstd stream are ignored, with `rejectGarbageAfterEnd` validated.

For `CompressionStream`, `DecompressionStream` and the ZIP archives, which use `node-zlib-core.zig`:

- Compressed bytes can differ from node's encoder. Decompressing node's output works, and node's decompressors read jsn's output.
- A streaming ZIP entry gathers its source when it is created, so its content is ready when an archive is written in a later turn; writing it in the same turn as creating it throws the synchronous serialisation error, as node's does.

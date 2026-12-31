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
    program[/"import zlib from 'node:zlib'"/] --> module["node-zlib.zig<br/>module.exports"]
    module --> stream["node-zlib-stream.zig<br/>ZlibBase, Zlib, Brotli, Zstd<br/>and the buffer helpers"]
    stream --> zbinding["node-zlib-binding.zig<br/>the native handles"]
    zbinding --> zlib["zlib 1.3.1"]
    zbinding --> brotli["brotli"]
    zbinding --> zstd["zstd 1.6.0"]
    module --> zip["node-zip.zig<br/>the ZIP archive API"]
    zip --> zipcore["node-zip-core.zig, node-zlib-core.zig<br/>and node-brotli-core.zig"]
    globals[/"new CompressionStream('gzip')"/] --> web["node-web-streams.zig"]
    web --> zipcore
```

## How it works

node:zlib is a translation of node v26's `lib/zlib.js` over a port of its native binding, `src/node_zlib.cc`, with zlib, brotli and zstd as unmodified libraries:

- `node-zlib.zig` is the end of `lib/zlib.js`: `crc32` and `crc32c`, the eleven classes, the convenience methods `createConvenienceMethod` makes (`syncBufferWrapper` and `asyncBufferWrapper`, with `withPledgedSrcSize` and a separate end call for `zstdCompress`), the `create<Class>` factories `createProperty` makes, `constants` and `codes` (an ordinary object mapping each code to its name and back, frozen), and the ZIP archive API, in `module.exports`' order with node's attributes.
- `node-zlib-stream.zig` is the rest of `lib/zlib.js`: `ZlibBase`, `Zlib` and the seven zlib classes, `Brotli` and its two classes as functions whose prototypes chain as node's do, `Zstd` and its two classes as classes, the option checks in node's order, `_transform`, `_flush`, `_final`, `flush`, `params`, `reset`, `close`, `_destroy` and `_processChunk`, `processChunkSync`, `processCallback`, `zlibBuffer`, `zlibBufferSync`, `zlibBufferSyncWithDefaults` and the error handlers.
- `node-zlib-binding.zig` ports `ZlibContext`, `BrotliEncoderContext`, `BrotliDecoderContext`, `ZstdCompressContext`, `ZstdDecompressContext` and `CompressionStream<Context>`: the binding's `Zlib`, `BrotliEncoder`, `BrotliDecoder`, `ZstdCompress` and `ZstdDecompress` classes with `init`, `params`, `reset`, `write`, `writeSync` and `close`, and `crc32` and `crc32c`, driving each library through its C interface with node's allocators, error messages and codes. A `write` does its work at once and calls back from `setImmediate`, where node's runs on the thread pool and calls back from the loop.

zlib 1.3.1, brotli and zstd 1.6.0 are fetched by `build.zig.zon` from their own releases, the ones node v26 bundles, and built unmodified with node's defines by `link_zlib`, `link_brotli` and `link_zstd` in `build.zig` into each runtime image and the runtime tests, so a compiled program carries them and needs no shared library. zlib is built with `Z_SOLO`, which leaves its file functions and its default allocator out, so the binding passes node's `AllocForZlib` and `FreeForZlib`; brotli and zstd get node's allocators too. The few C library functions they name are in `src/runtime/libc.zig`.

A program holds brotli's and zstd's code only when it names them. The binding's brotli and zstd classes take their constructors and methods from one bundle each (`define.kept_codes_of_names`, `kept_names` in `node-zlib-binding.zig`), kept under the names a program reaches that class by: `BrotliCompress`, `brotliCompress`, `brotliCompressSync` and `createBrotliCompress` keep `BrotliEncoder`, and so on for the other three. The ZIP archive API reaches zstd through `zstd_codes` in `node-zip.zig` (`define.kept_value_of_names`), kept under `ZipEntry`, `ZipFile`, `ZipBuffer`, `createZipArchive`, `createZipArchiveSync` and `zipFiles`. Every one of those names is a label in the module's tables and in the code that makes the classes, so loading node:zlib names none of them, and `fetch`, which looks up `createBrotliDecompress` and `createZstdDecompress` by text when it decodes a body, keeps the two decoders. A program that only gzips holds no brotli or zstd ([tree-shaking.md](tree-shaking.md)). Anyone adding a name by which a program reaches brotli or zstd adds it to `kept_names`, or to `zip_names`, and writes it as a label everywhere the runtime holds it.

The ZIP archive API is `node-zip.zig`, still jsn's own code over `node-zip-core.zig`, `node-zlib-core.zig` and `node-brotli-core.zig`, and is to be replaced by a translation of node's `lib/internal/zip/*.js`, as [faithful-port-audit.md](faithful-port-audit.md) records. `CompressionStream` and `DecompressionStream` are in `node-web-streams.zig` over the same cores until that file is translated from node's `lib/internal/webstreams/compression.js`.

## What differs from node

- A handle's `write` does its work at once and calls back from `setImmediate`, where node's runs on the thread pool, so a long operation blocks the event loop, as the file operations do. The order of callbacks and events is node's.
- A gzip header's last byte names the system: zlib writes the one it was built for, 3 for Unix, 19 for macOS and 10 for Windows. A runtime image is built once for each processor and runs on every system, so the binding sets the byte of the system the program runs on with zlib's `deflateSetHeader` (`gzip_os_code` in `node-zlib-binding.zig`), where node leaves it to zlib, and the header is node's on each system.
- Node warns with DEP0184 when a class is called without `new`; jsn leaves the deprecated call's warning out and makes the instance, without the warning.
- zlib.js copies every zlib constant onto the module object besides `zlib.constants`, under "These should be considered deprecated", and gives the binding's `Zlib` prototype a legacy `jsref` accessor it calls "not public API"; jsn leaves both out, as legacy features.
- zstd is built without its worker threads, so the `ZSTD_c_nbWorkers`, `ZSTD_c_jobSize` and `ZSTD_c_overlapLog` parameters are accepted and change nothing, where node's zstd runs the threads. This is open in [faithful-port-audit.md](faithful-port-audit.md).
- The ZIP archive API and `CompressionStream` are not yet translations of node's code, and their compressed bytes can differ from node's; decompressing node's output works.

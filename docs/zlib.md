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
    module --> core["node-zlib-core.zig<br/>deflate, inflate, gzip, zstd, checksums"]
    module --> brotli["node-brotli-core.zig<br/>brotli decode and encode"]
    module --> zipcore["node-zip-core.zig<br/>ZIP archive read and write"]
    globals[/"new CompressionStream('gzip')"/] --> web["node-web-streams.zig"]
    web --> core
    web --> brotli
```

## How it works

The module surface is `src/runtime/builtins/node-zlib.zig`. Each operation is one entry in a table giving its kind, class name, factory name and mode number; the synchronous, callback and stream forms all run the one operation over the whole input. A stream gathers its input chunks and gives the whole output when it ends, running the operation on the immediate queue so the output or an error comes in a later turn, as node's thread pool callback does, and callback work runs on the immediate queue, as the file and crypto callback work does. `flush`, `params`, `reset` and `close` are on a shared prototype between the operation classes and `Transform`, as node's `ZlibBase` and `Zlib` prototypes sit there; `params` sets the level and strategy the operation runs with.

The algorithms are in three files that import only the standard library, so their tests run without the runtime:

- `node-zlib-core.zig` holds the CRC-32, CRC-32C and Adler-32 checksums, deflate compression through the standard library compressor at the level asked for, an inflate decoder written for jsn so a preset dictionary works as history, the gzip and zlib wrappers with their header and footer checks (a gzip input may hold several members), `unzip` choosing by the identification bytes, and zstd frames.
- `node-brotli-core.zig` holds the brotli decoder and encoder.
- `node-zip-core.zig` holds the ZIP archive reader and writer: central directory parsing including zip64, stored and deflated entries, and archive writing with DOS times and mode attributes. `ZipFile` reads and writes the archive file through `node:fs`.

`CompressionStream` and `DecompressionStream` are in `node-web-streams.zig` beside the other web stream classes, over the same cores. Their input gathers and the output comes when the writable side closes.

## What differs from node

- A stream gives its output at the end rather than as input arrives, so `flush` calls back without emitting, and a program that reads a long stream piece by piece sees one piece. The bytes are the same.
- Callback work runs on the immediate queue rather than a thread pool, so a long operation blocks the event loop, as the file operations do.
- Compressed bytes can differ from node's encoder. Decompressing node's output works, and node's decompressors read jsn's output; the examples print round-trip results rather than compressed bytes.
- Brotli compression gives stored meta-blocks, so the output is a little larger than the input rather than smaller. Brotli decompression reads every stream node produces.
- Zstd compression gives a frame of raw blocks, so the output is a little larger than the input. Zstd decompression reads node's frames through the standard library decoder.
- A deflate stream with a `dictionary` is stored blocks under a header naming the dictionary, since the standard library compressor cannot match against one. It decompresses with the dictionary, at stored size. Inflating with a dictionary works for every stream, including ones that match into the dictionary.
- `windowBits` is validated and written into the zlib header, and the compressor always uses the full 32 KiB window, which every decoder that accepts the stream accepts.
- The `strategy` values narrow the match search rather than switching the encoder to node's filtered, Huffman-only or run-length modes.
- The brotli and zstd `params` options are read and validated, and the encoder does not act on them.
- Error messages for corrupt data are node's codes with a fixed message per operation, where node names the exact failure, such as a bad check value or an invalid distance.
- A `finishFlush` other than the finishing value is validated and the output is still the finished stream, where node gives the unterminated stream that flush value produces.
- Trailing bytes after a finished deflate-family stream follow node: ignored after zlib and raw streams, refused after gzip members unless zero padding, and refused with `ERR_TRAILING_JUNK_AFTER_STREAM_END` when `rejectGarbageAfterEnd` is set. For brotli and zstd the option is validated and trailing bytes are ignored either way.
- A streaming ZIP entry gathers its source when it is created, so its content is ready when an archive is written in a later turn; writing it in the same turn as creating it throws the synchronous serialisation error, as node's does.

# TextEncoder, TextDecoder, atob and btoa

`TextEncoder` and `TextDecoder` are translated from node v26's `lib/internal/encoding.js`, with the two helper files it requires and the C++ it calls. `atob` and `btoa` are translated from `lib/buffer.js` and the binding functions it calls. This page says where each piece is and what to know before changing one.

## The modules

```mermaid
flowchart LR
    globals["node:internal/globals/encoding<br/>defines the TextEncoder and TextDecoder globals"] --> encoding["node:internal/encoding<br/>node-encoding.zig"]
    encoding --> single["node:internal/encoding/single-byte<br/>node-encoding-single-byte.zig"]
    encoding --> util["node:internal/encoding/util<br/>node-encoding-util.zig"]
    encoding --> binding["encoding_binding<br/>node-encoding-binding.zig"]
    encoding --> icu["icu binding<br/>node-i18n.zig"]
    encoding --> internal_buffer["node:internal/buffer<br/>FastBuffer"]
    single --> buffer_binding["node:internal/buffer-binding<br/>isAscii, atob, btoa"]
    webstreams["node:internal/globals/web-streams<br/>TextEncoderStream, TextDecoderStream"] --> encoding
    fetch["node:internal/globals/fetch"] --> encoding
```

- **`node-encoding.zig`** is `node:internal/encoding`, a translation of `encoding.js`. It exports `getEncodingFromLabel`, `getUtf8Decoder`, `TextDecoder` and `TextEncoder`, in node's order. It also holds `evaluate_globals_encoding`, which is `node:internal/globals/encoding`: it defines the two globals, not enumerable, as node's bootstrap exposes them.
- **`node-encoding-single-byte.zig`** is `node:internal/encoding/single-byte`, from `lib/internal/encoding/single-byte.js`. It holds the 27 tables of the legacy single-byte encodings in single-byte.js's own form, as differences from one code point to the next from byte 0x80 on, and the decoders built from them.
- **`node-encoding-util.zig`** is `node:internal/encoding/util`, from `lib/internal/encoding/util.js`: `unfinishedBytesUtf8` and `mergePrefixUtf8`, which carry a character split across streamed chunks. It also has `view_bytes` and `buffer_bytes`, jsn's readers of a view's memory, which the other files use.
- **`node-encoding-binding.zig`** is what `encoding.js` calls in `internalBinding('encoding_binding')`, from `src/encoding_binding.cc`: `encodeInto` with its `findBestFit`, `encodeUtf8String` and `decodeUTF8`, over the ports of simdutf, V8's UTF-8 code and `StringBytes` that [string-bytes.md](string-bytes.md) explains.
- **`node-i18n.zig`** is what `encoding.js` calls in `internalBinding('icu')`, from `src/node_i18n.cc`: `getConverter` and `decode`. It ports ICU's UTF-16BE and UTF-16LE converters from `ucnv_u16.cpp`, and the parts of `ucnv_toUnicode` and its callbacks they reach from `ucnv.cpp`, `ucnv_err.cpp` and `ucnv_cb.cpp`.
- **node:util** takes `TextDecoder` and `TextEncoder` from `node:internal/encoding`, as util.js's `defineLazyProperties` does; it reads them when it is evaluated rather than when they are first asked for, as it reads `MIMEType` and `parseArgs`.
- **`node-buffer-base64.zig`** holds `lib/buffer.js`'s `atob` and `btoa` and the binding's `_atob` and `_btoa` beneath them, ports of `Atob` and `Btoa` in `src/node_buffer.cc` over simdutf's `base64_to_binary` and `binary_to_base64`. `node:internal/buffer-binding` exports the two, `node:buffer` re-exports them, and `node:internal/globals/buffer` defines the `atob` and `btoa` globals, enumerable, as node's bootstrap defines them from `node:buffer`.

## How decoding goes

A `TextDecoder` keeps its state under ten symbols, as `encoding.js` does, so `Object.getOwnPropertySymbols` shows the same keys in the same order and a getter reads `this[kDecoder]` through the prototype chain. The constructor picks one of three paths from the encoding:

- **UTF-8** decodes through `decodeUTF8`, with the streamed tail kept in `[kChunk]` and joined with `mergePrefixUtf8`. `decodeUTF8` counts its BOM and fatal flags only when they are `true` itself, as V8's `IsTrue` does, so `ignoreBom || prefix` with a prefix passes a Uint8Array and leaves the BOM to be dropped, as in node.
- **A single-byte encoding** gets a decoder from `createSinglebyteDecoder`, made once for each encoding and kept per fatal or loose. `iso-8859-8-i` shares `iso-8859-8`'s decoder, which still names `iso-8859-8` in its error, as node's does.
- **Anything else** goes to the ICU binding. `getConverter` opens only `utf-16le` and `utf-16be`, because jsn holds no ICU data; for every other encoding node's full ICU reads, such as `gb18030`, `big5` or `shift_jis`, it fails as ICU fails for a name it does not know, and the constructor throws `ERR_ENCODING_NOT_SUPPORTED`. The converter object is an instance of a `Converter` function, as node's ObjectTemplate makes it, and its state is in a `WeakMap`.

## What to know before changing it

- `encodeInto` must stop where node stops, not where the buffer is full. node's `findBestFit` counts a unit from U+0400 to U+07FF as three bytes near the end of the buffer, so it can stop one character early; `node-encoding-binding.test.zig` holds cases measured against node v26. node reads a Latin-1 string's bytes as C++ `char`, so where `char` is signed, as on x86_64, macOS and Windows, a byte from 0x80 on counts three bytes there too, and on aarch64 Linux, where it is unsigned, two; `unit_of_char` and `char_is_signed` keep that. A string of at most 32 units goes through V8's own writer instead, which fills the buffer.
- Errors thrown from the C++ parts, such as `decodeUTF8`'s "list" argument error and the ICU binding's errors, are plain `TypeError`s with a `code` property, as node's `THROW_ERR_*` macros make them, not node's JavaScript error classes; their stacks have no `[CODE]` in the first line. `throw_coded` in `node-i18n.zig` makes them.
- `TextEncoder`'s private `#encoding` is kept in a `WeakMap`, which gives V8's brand-check errors: "Receiver must be an instance of class TextEncoder" from `encode` and `encodeInto`, and "Cannot read private member #encoding from an object whose class did not declare it" from the getter and the inspect method. `encodeInto` checks its arguments before the receiver, as the class does.
- `atob`'s -3 case, any other simdutf error, cannot happen with simdutf's loose decoder; it throws `ERR_INTERNAL_ASSERTION` with errors.js's message, made in `node-buffer-base64.zig` because `node-errors.zig` does not have that error yet.

## Departures from node

- jsn's ICU binding opens only the UTF-16 converters, as above, and [scope.md](scope.md) lists the encodings left out.
- `node:internal/encoding/single-byte` takes `isAscii` from the buffer binding instead of `node:buffer`, which reaches this module through the web streams, so the two would depend on each other. A decoder is only ever given a FastBuffer, which `node:buffer`'s type check always passes. For the same reason, and because a program that never loads `node:buffer` has no Buffer methods on FastBuffer's prototype, a decoder calls the binding's `latin1Slice` and `ucs2Slice` with the buffer where single-byte.js calls `buf.latin1Slice()` and `b.ucs2Slice()`, which node sets to those same binding functions; only a program that replaces those Buffer methods could tell.
- `encodeInto` returns its two numbers instead of leaving them in node's shared `encodeIntoResults` array, and `#encode` writes a short string into a fresh array instead of through node's shared scratch buffer. Nothing can see either.
- The ICU port leaves out the replay of bytes that an m:n extension table held back and the offsets, which the UTF-16 converters never use and node never asks for.

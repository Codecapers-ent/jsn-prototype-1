# Strings and bytes: StringBytes, simdutf, nbytes and V8's UTF-8

Node turns strings into bytes and bytes into strings in C++: its own `StringBytes`
(`src/string_bytes.cc`) over two libraries it bundles, simdutf and nbytes, and V8's API.
jsn ports each of them to Zig, function by function from node v26.15.0's sources, so
`Buffer`, `TextEncoder`, `TextDecoder`, `atob`, `btoa` and node:http2's string writes give
node's bytes and strings, its errors included. This page says where each port is and what
to know before changing one.

```mermaid
flowchart LR
    buffer_js["node:buffer<br/>node-buffer-module.zig"] --> binding["internalBinding('buffer')<br/>node-buffer-binding.zig"]
    encoding_js["node:internal/encoding<br/>node-encoding.zig"] --> encoding_binding["encoding_binding<br/>node-encoding-binding.zig"]
    binding --> string_bytes["StringBytes, ParseEncoding<br/>node-string-bytes.zig"]
    encoding_binding --> string_bytes
    http2["node:http2 stream writes<br/>node-http2-binding.zig"] --> string_bytes
    binding --> base64["Atob, Btoa<br/>node-buffer-base64.zig"]
    string_bytes --> simdutf["simdutf, scalar kernel<br/>simdutf.zig"]
    string_bytes --> nbytes["nbytes<br/>nbytes.zig"]
    string_bytes --> v8["V8's UTF-8 code<br/>v8-unicode.zig"]
    binding --> nbytes
    base64 --> simdutf
    simdutf --> tables["base64 tables<br/>simdutf-base64-tables.zig"]
```

## The files

- **`node-string-bytes.zig`** is `StringBytes` from `src/string_bytes.cc`: `write` (Write and
  WriteUCS2), `storage_size`, `size`, `encode`, `encode_valid_utf8` and `encode_units`, and
  `ParseEncoding` from `src/api/encoding.cc` (`parse_encoding_name` reads the name as a C
  string, as node's does). It also has node's `Utf8Value` and `TwoByteValue` from
  `src/util.cc`, `utf8_value` and `two_byte_value`. `Encoding` is node's `enum encoding`
  with node's numbers (ASCII 0 to BASE64URL 7), and `encoding_names` is the
  string_decoder binding's `encodings` array, which buffer.js's `encodingsMap` is made
  from.
- **`node-buffer-binding.zig`** holds the ports of `src/node_buffer.cc`'s binding methods:
  `StringSlice`, `StringWrite` and `SlowWriteString`, `SlowByteLengthUtf8`,
  `ByteLengthUtf8FastFallback`, `Compare`, `CompareOffset`, `SlowCopy`, `Fill`,
  `IndexOfString`, `IndexOfBuffer`, `SlowIndexOfNumber`, `Swap16`/`32`/`64`, `IsUtf8`,
  `IsAscii`, `IsLatin1` and `StringLengthUtf8`, with `ParseArrayIndex`, `IndexOfOffset` and
  the `THROW_AND_RETURN_*` errors. Each is made as `SetMethod` makes it: named, of length
  0, with no prototype and not a constructor (`make_binding_method`).
- **`node-buffer-base64.zig`** is lib/buffer.js's `atob` and `btoa` over `Atob` and `Btoa`.
- **`simdutf.zig`** is simdutf 7.7.0's scalar code, the code its fallback kernel runs, with
  the fallback kernel's entry points. Every simdutf kernel gives the scalar code's results,
  so this gives what node's simdutf gives on any processor. It has ASCII, UTF-8, UTF-16 and
  Latin-1 validation, lengths and conversions, and the base64 decoders
  (`base64_to_binary`, `base64_to_binary_safe`, with `find_end`, `base64_tail_decode_impl`
  and `patch_tail_result`) and encoder (`binary_to_base64`).
- **`simdutf-base64-tables.zig`** holds simdutf's base64 tables, generated from simdutf's
  own `simdutf.cpp` by `scripts/generate-simdutf-base64-tables.py`. Its header names the
  command that fetches that file from node's repository. Change the script and run it
  again, never the tables.
- **`nbytes.zig`** is nbytes 0.1.5: `StringSearch` with its single-character, linear,
  Boyer-Moore-Horspool and Boyer-Moore strategies (`search_string`), `SwapBytes16`/`32`/`64`,
  the legacy `Base64Decode` and `HexDecode` that StringBytes falls back on, `HexEncode` and
  `ForceAscii`.
- **`v8-unicode.zig`** is the V8 code node reaches through its API: the lossy UTF-8 decoder
  that `String::NewFromUtf8` runs (`Utf8Decoder` with the DFA of
  `third_party/utf8-decoder/utf8-decoder.h`), the UTF-8 writer `String::WriteUtf8V2` runs
  (`unibrow::Utf8::Encode`, `encode` here, and `write_utf8`) and `String::Utf8LengthV2`
  (`utf8_length`).

## What to know before changing them

- A V8 string's flat content is one-byte or two-byte, and node's code often branches on
  which. jsn's `string.Units` is that content, a Latin-1 slice or a UTF-16 slice, so each
  branch is kept. jsn keeps a string one-byte whenever its units fit, where V8 may keep
  such a string two-byte; V8's two paths give the same result for such content.
- node picks external strings for long results and stack buffers for short ones
  (`ExternString`, `MaybeStackBuffer`); those choose only where the units live, so jsn
  makes an ordinary string from the units every time. A `MaybeStackBuffer` that cannot
  grow ends node; jsn ends the program when its memory runs out there too, and throws
  node's `ERR_MEMORY_ALLOCATION_FAILED` where node's `ExternString` throws it.
- node's binding has fast methods that V8 calls in place of the slow ones from optimized
  code only. jsn compiles no such code, so the slow method always runs, as in node's
  unoptimized code: `byteLengthUtf8Fast` always gives -1, and lib/buffer.js then calls
  `byteLengthUtf8`.
- jsn has no external strings, so `SlowWriteString`, `Atob` and `Btoa` take the branch node
  takes for any other string; the external branch gives the same bytes.
- node's `CHECK`s end the process; `check` in `node-buffer-binding.zig` ends it with the
  failed expression, as node prints it.
- A search for UTF-16 reads the haystack as `uint16_t`; a buffer whose bytes are not two-byte
  aligned is copied to aligned memory first (`units16_of`), which gives the same units on
  the little-endian processors jsn builds for.
- `simdutf.test.zig`, `nbytes.test.zig`, `v8-unicode.test.zig`, `node-string-bytes.test.zig`
  and `node-buffer-binding.test.zig` test the ports, and `v8-unicode.test.zig` compares the
  decoder with a maximal-subpart decoder on random bytes.

## Not ported yet

`transcode` in `node-buffer.zig` is still written to give what node's `Transcode` in
`src/node_i18n.cc` gives over ICU; [faithful-port-audit.md](faithful-port-audit.md) lists it.

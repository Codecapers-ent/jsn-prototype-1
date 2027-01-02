# The Bun global

`Bun` is the object that holds Bun's own functions and constants. [bun.md](bun.md) says what of Bun's standard library jsn is to give, and [check-compat-bun.sh](../scripts/check-compat-bun.md) measures it against Bun 1.4.5.

## How it is made

`node:internal/globals/bun` is a built-in module that defines the global. Like the other modules of `global_modules` in `src/lib/node-modules.zig`, it goes into a program that names `Bun`, `globalThis` or `global`, and it runs before the program's first module. `evaluate_bun` in `src/runtime/builtins/bun-global.zig` makes the object, and each file below defines its members on it:

| File in `src/runtime/builtins` | Members | Where the work is done |
| --- | --- | --- |
| `bun-program.zig` | `env`, `argv`, `main`, `version`, `revision`, `isMainThread`, `which`, `sleep`, `peek`, `gc`, `concatArrayBuffers`, the UUIDs, the file URL functions, the zlib and zstd functions | Ports of Bun's functions; zlib and zstd through `node:zlib` |
| `bun-strings.zig` with `bun-ansi*.zig` | `stringWidth`, `stripANSI`, `sliceAnsi`, `wrapAnsi`, `escapeHTML`, `indexOfLine` | Ports. [gen-bun-ansi-tables.mjs](../scripts/gen-bun-ansi-tables.md) writes the width tables |
| `bun-toml.zig` | `TOML` | tomlc17, with its number formatting by eyalroz/printf |
| `bun-xml.zig` | `XML` | expat |
| `bun-yaml.zig`, `bun-yaml-core.zig`, `bun-libyaml.zig` | `YAML` | libyaml |
| `bun-json5.zig`, `bun-jsonc.zig`, `bun-jsonl.zig` | `JSON5`, `JSONC`, `JSONL` | Ports of Bun's parsers |
| `bun-markdown*.zig` | `markdown` | md4c, as [bun-markdown.md](bun-markdown.md) explains |
| `bun-streams.zig`, `bun-sink.zig` | `readableStreamToArray`, `readableStreamToArrayBuffer`, `readableStreamToFormData`, `ArrayBufferSink` | The runtime's own web streams |
| `bun-csrf.zig` | `CSRF` | The HMAC of Zig's standard library |
| `bun-deep-equals.zig` | `deepEquals`, `deepMatch` | Ports |
| `bun-inspect*.zig` | `inspect` | A port of Bun's formatter |
| `bun-color*.zig`, `bun-css-*.zig` | `color` | A port of Bun's CSS colors |
| `bun-semver*.zig` | `semver` | A port |

The libraries are built unmodified from the releases `build.zig.zon` names, and a `link_` function in `build.zig` compiles each into the runtime. `src/runtime/libc.zig` gives them the C functions they call.

A file whose name ends in `-core.zig` knows nothing of the runtime. To add a member, define it in one of these files, or in a new one that `evaluate_bun` calls.

## Differences from Bun

- **Errors of TOML, XML and YAML:** the class is Bun's `SyntaxError`, and the message is the library's.
- **TOML:** fractions of a second stop at microseconds. A number out of range such as `1e400`, second 60, year 0000 and arrays over 30 deep are refused.
- **XML:** an undeclared entity in an attribute becomes empty text, and some names in other scripts are refused.
- **YAML:** a lone `...`, an unknown `%` directive and a raw control character are refused, `a: [\n1\n]` is read where Bun refuses it, and a block scalar at the end of a file without a line feed gets none.
- **JSONL:** `parseChunk` gives another status for text cut off in some places, such as `1e`.
- **Data formats:** a `Blob` is not read as input.
- **`Bun.inspect`:** an error shows no excerpt of its source and no frames, since jsn's stack has no lines. `Headers`, `Blob`, `Event` and the like print as node's or as plain objects. A getter of the runtime prints as `[Getter]`.
- **`Bun.color`:** CSS blocks over 256 deep give `null`, and so does `atan2()` on sums of unlike units.
- **The zlib functions:** `library: "libdeflate"` is done by zlib, so the compressed bytes differ and the data is the same.
- **`Bun.fetch`** is the global `fetch`.
- **The `direct` type of `ReadableStream`** is not there.

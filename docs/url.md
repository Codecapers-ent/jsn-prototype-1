# URL, URLSearchParams, URLPattern and node:url

The `URL`, `URLSearchParams` and `URLPattern` globals and the `node:url` module are native Zig, following the [WHATWG URL Standard](https://url.spec.whatwg.org/) and the [URL Pattern Standard](https://urlpattern.spec.whatwg.org/) as node v26 implements them. [node-modules.md](node-modules.md) explains how native modules and globals modules work, and [builtin-internals.md](builtin-internals.md) how a built-in function works.

## Where the code is

| File | What it holds |
| --- | --- |
| `src/runtime/builtins/node-url-parser.zig` | The basic URL parser and its states, the host parser with IPv4, IPv6, domain to ASCII and Unicode, and punycode, the percent-encode sets, serialisation, the setters, and the query pair forms. It works on UTF-8 text with an allocator its caller gives it, so its unit tests reach it without a runtime. |
| `src/runtime/builtins/node-url-pattern.zig` | The pattern-string compiler: one component pattern in, an anchored regular expression source and its group names out. It uses only the standard library. |
| `src/runtime/builtins/node-url.zig` | The three classes, their instance state in WeakMaps only the module reaches, and the `node:url` functions. |
| `src/lib/node-modules.zig` | The table entries: `node:internal/globals/url`, which defines the three globals, and `node:url`, which depends on it, on `node:internal/errors` and on `node:buffer`. |

```mermaid
flowchart TD
    program["Program: new URL(), URLSearchParams, URLPattern, node:url"]
    globals["node:internal/globals/url<br/>node-url.zig"]
    module["node:url<br/>node-url.zig"]
    parser["WHATWG parser, host parser,<br/>punycode, percent encoding<br/>node-url-parser.zig"]
    pattern["Pattern compiler<br/>node-url-pattern.zig"]
    program --> globals
    program --> module
    module --> globals
    globals --> parser
    globals --> pattern
```

## How a URL is kept

A URL instance holds no own properties. Its parts live in a state object in a WeakMap: the scheme, username and password as strings, the host, query and fragment as strings or null, the port as a number or null, and the path as an array of segments or, for a URL that cannot be a base such as a `data:` URL, one opaque string. Each getter reads the state into a parsed URL, takes its part from it and writes the part as a string; each setter parses the new value into the URL with the parser's state override for that part, as the standard's setters do, and writes the result back, so an edit the rules refuse leaves the URL as it was. The `searchParams` object is made with the instance and kept in its state, so the getter gives the same object every time; editing the pairs writes the serialised query back into the URL, and setting `search` or `href` refreshes the pairs.

`URLSearchParams` keeps its pairs as an array of two-element arrays in its own WeakMap state, with a link to its URL instance when it belongs to one. The constructor reads a query string, a sequence of pairs, a record, or another `URLSearchParams` through the sequence form. Its iterators read the list as it stands at each step, as node's do.

`URLPattern` keeps each component pattern string with the regular expression the pattern compiler made from it and the group names in order. `test` and `exec` parse the input as a URL, take its eight component texts, and run each component's expression over its text. A port pattern naming the protocol's default port matches the empty port, as node's does.

## Domains

`fileURLToPath` and `fileURLToPathBuffer` share `path_of_file_url`, a port of `getPathFromURLPosix`, `getPathFromURLWin32` and the two that give a Buffer in node's `lib/internal/url.js`. The string refuses an encoded separator and decodes as `decodeURIComponent` does, so an escape that is not UTF-8 throws a `URIError`; the Buffer keeps the bytes of every escape. Its third kind, `native`, is node's C++ `url::FileURLToPath`, which the package.json reader uses.

Domain to ASCII runs the UTS #46 processing node runs with hyphens unchecked and STD3 rules off: the full stop variants become dots, ignored code points drop out, the rest is compatibility-normalised, composed and lowercased, and each label with a non-ASCII code point is punycode-encoded behind `xn--`. Empty labels and labels of underscores stand, as node's do. The mapping is not the whole of UTS #46: a code point whose mapping is more than normalisation and case folding, such as a ligature node folds to two letters in a hostname pattern, can give a different label here. Domain to Unicode decodes each `xn--` label whose decoding encodes back to itself and leaves the rest as they stand.

## What is left out

The legacy `url.parse`, `url.resolve`, `url.resolveObject` and `Url` class are left out, as node deprecates them (DEP0169 and DEP0156); [scope.md](scope.md) lists them. `URL.createObjectURL` and `URL.revokeObjectURL` register and drop a `Blob` in the registry the web streams module keeps, which `buffer.resolveObjectURL` reads back, and anything that is not a `Blob` is refused with node's error, as [streams.md](streams.md) explains.

A custom regular expression in a pattern passes through to the runtime's RegExp engine as written, so it gives what the engine gives for `v`-flag constructs. The pattern compiler refuses the common invalid forms itself; a construct it accepts that node refuses, such as a `\p{}` naming a script that does not exist, fails when the expression is made, with the engine's error rather than node's.

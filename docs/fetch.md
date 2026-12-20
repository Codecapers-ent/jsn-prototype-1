# fetch and the classes node takes from undici

Node's `fetch`, `Headers`, `Request`, `Response`, `FormData` and `WebSocket` globals come from undici, the HTTP client node bundles in `deps/undici` (version 8.14.1 in node v26.15.0, built from undici's `index-fetch.js`). jsn translates undici's JavaScript into Zig, one file for each of undici's, so each class checks its arguments, converts them and throws in the order and with the messages node gives.

## Where the code is

| undici | jsn |
| --- | --- |
| `lib/web/webidl/index.js` | `src/runtime/builtins/node-webidl.zig` |
| `lib/web/fetch/headers.js`, and the iterator mixin of `lib/web/fetch/util.js` | `src/runtime/builtins/node-fetch-headers.zig` |
| `lib/web/fetch/formdata.js` | `src/runtime/builtins/node-fetch-formdata.zig` |
| `index-fetch.js` | `src/runtime/builtins/node-fetch.zig` |

`node-fetch.zig` evaluates `node:internal/globals/fetch`, which defines the globals, writable, not enumerable and configurable, as node defines them. The compiler adds the module to a program that names one of its globals, through `global_modules` in `src/lib/node-modules.zig`. The module depends on `node:internal/errors` and `node:util`, whose `inspect`, `formatWithOptions` and `types` it keeps in its state.

```mermaid
flowchart LR
  program["a program names Headers"] --> globals["node:internal/globals/fetch<br>node-fetch.zig"]
  globals --> headers["Headers<br>node-fetch-headers.zig"]
  headers --> webidl["Web IDL conversions<br>node-webidl.zig"]
  headers --> list["HeadersList<br>a plain object with headersMap, cookies and sortedMap"]
```

## Web IDL

`node-webidl.zig` holds the parts of undici's `webidl` object the classes use: the errors (`exception`, `conversionFailed`, `invalidArgument`), the brand check, whose TypeError "Illegal invocation" carries the code `ERR_INVALID_THIS` as undici sets it for node, the argument count check, and the converters for `DOMString`, `ByteString`, `USVString`, sequences and records. Where undici builds a converter from other converters with a closure, such as `sequence<sequence<ByteString>>`, the Zig function takes the element converter as an argument.

## Headers

A `HeadersList` is a plain object with undici's three fields: `headersMap`, a `Map` from the lowercase name to `{ name, value }`, `cookies`, null or the list of `Set-Cookie` values, and `sortedMap`, null or the cached result of sorting and combining. Every operation on it is a function in `node-fetch-headers.zig` named after undici's method, such as `list_append` for `HeadersList.prototype.append`, so `Request` and `Response` share the list the way undici's do.

A `Headers` instance keeps its guard (`none`, `request`, `response` or `immutable`) and its list in a WeakMap that only the file reaches, as undici keeps them in private fields, and it is marked as uncloneable, as `webidl.util.markAsUncloneable` marks it. `getHeadersGuard`, `setHeadersGuard`, `getHeadersList` and `setHeadersList` read and write them for the other classes, and `construct_empty` is `new Headers(kConstruct)`.

Iterating sorts the names and combines the values, keeping one pair for each `Set-Cookie` value, and caches the result in `sortedMap` until the list changes. undici sorts with a binary insertion sort for 32 names or fewer and `Array.prototype.sort` above that, and both give a stable sort by code unit, which is the sort jsn uses. `util.inspect` shows a `Headers` through its custom inspect method, which formats the original names and combined values with `util.formatWithOptions`.

The iterator mixin gives `keys`, `values`, `entries`, `forEach` and `Symbol.iterator` to `Headers` and `FormData`. Each class's iterator objects inherit from a prototype tagged `Headers Iterator` or `FormData Iterator`, whose own prototype is `%IteratorPrototype%`, and each iterator reads the class's pairs afresh on every `next`, as undici's does, so a change made while iterating shows in the rest of the iteration.

## FormData

A `FormData` instance keeps undici's `#state`, its list of `{ name, value }` entries, and `#boundary` in a WeakMap only `node-fetch-formdata.zig` reaches. `append` and `set` take a Blob value when given three arguments or a Blob, and a string otherwise; `makeEntry` turns a Blob that is not a File into a File named `blob`, or into a File with the filename given. `getFormDataState`, `setFormDataState` and `getFormDataBoundary` serve the body code: the boundary is made once, from `----formdata-undici-0` and a random number below 10¹¹ padded to eleven digits, drawn by rejection sampling from the system's random bytes as `crypto.randomInt` draws it. Its iterator pairs each entry's name and value through the iterator mixin. `util.inspect` shows the entries grouped by name, as undici's custom inspect method does with `Object.groupBy`.

## Testing

`src/runtime/builtins/node-fetch-headers.test.zig` checks the list operations, the value and name checks, the guard and brand check, and the Web IDL messages, and `node-fetch-formdata.test.zig` the range of the boundary's random number. `examples/node/globals/headers.js` and `examples/node/globals/form-data.js`, run by [test-node-globals.sh](../scripts/test-node-globals.md), print what every method returns and every error it throws, which must match node's output.

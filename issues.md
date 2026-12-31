# Known faults

Every fault known in jsn's existing code, first gathered on 31 December 2026 from the docs, the audits, the comments in the source and CI. A fault is a place where jsn itself is broken: a program crashes, hangs, loses data or gets a wrong result. The asserts and comments in jsn's source that are wrong are here too. Each is here once, with a link to where it was found.

The list was made by reading, not by running programs. A line says "not confirmed" where reading could not show whether the fault is still there.

These are not faults in existing code, so they are not on the list:

- What node or TypeScript supports or does and jsn doesn't yet, options that jsn ignores included, which [compatibility.md](compatibility.md) lists.
- What jsn leaves out on purpose or has put off, which [skipped.md](skipped.md) lists with the reasons, and the planned features in [future-features.md](docs/future-features.md).
- Features jsn doesn't have yet. [scope.md](docs/scope.md), [HANDOVER.md](docs/HANDOVER.md) and each module's own doc say what is missing.
- Code that works but is not a port of its original, which [faithful-port-audit.md](docs/faithful-port-audit.md) lists.
- Checks that don't run in CI, which [remaining-work.md](docs/remaining-work.md#checks-off-in-ci-on-windows-and-the-macs) lists, and the hardening in [TODO.md](TODO.md) and [security.md](docs/security.md).
- Bun's standard library, and the npm packages still to be tested.

## JavaScript built-ins

- **Time zone on Linux:** programs always run in UTC, whatever `TZ` or the machine says. [executables.md](docs/executables.md), [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`Intl.DateTimeFormat` with no `timeZone`:** it uses UTC on every system, where node uses the machine's zone. [intl.md](docs/intl.md)
- **Regular expressions that backtrack a lot:** after 50 million steps the attempt gives a wrong "no match" instead of going on. [regexp.md](docs/regexp.md#limits)
- **Many capture groups:** a repeat restores at most 32 groups and a lookaround at most 64, so later groups can keep a wrong value. [regexp.md](docs/regexp.md#limits)
- **Repeated capture groups on long input:** a pattern such as `/(ab)*/` can run out of stack and end the process. [regexp.md](docs/regexp.md#limits)
- **Lookbehind with an unbounded repeat:** `(?<=^x*)` takes time that grows with the square of the input's length. [regexp.md](docs/regexp.md#limits)
- **The `i` flag on wide ranges:** a class range of more than 16,384 characters ignores `i`. [regexp.md](docs/regexp.md#case-insensitive-matching)
- **`Temporal` and the `era` option:** used alone it writes the date too, and with a time field, or alone on a year-month, it throws, where node gives text. [temporal.md](docs/temporal.md)
- **`WeakRef`:** its target can be collected within the job that read it, where the specification keeps it alive until the job ends. [garbage-collection.md](docs/garbage-collection.md#differences-from-the-specification)
- **Printing deeply nested values:** `inspect` has no stack check, so it can end the process instead of throwing a `RangeError`. [stack-limits.md](docs/stack-limits.md#what-isnt-covered)

## Event loop

- **Standard input blocks:** waiting for input stops timers, sockets and everything else. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **Slow work blocks:** file operations, name lookups, compression and slow cryptography run on the program's one thread, and their callbacks run with the immediates. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`unref()` on a server or socket:** it accepts and receives nothing while only a timer keeps the program alive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`unref()` on a child process:** its output and `'exit'` event don't arrive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)
- **`immediate.unref()`:** does nothing, so the immediate keeps the program alive. [event-loop.md](docs/event-loop.md#where-it-differs-from-node)

## The process object

- **`process.stdin.setEncoding`:** a character split between two chunks comes out wrong. [node-modules.md](docs/node-modules.md#the-process-global)
- **`process.stdin.pause()` and `pipe`:** a read already waiting still delivers its chunk, `pipe` ignores backpressure, and `unpipe` leaves the pipe's listeners on. [node-modules.md](docs/node-modules.md#the-process-global)

## Files and streams

- **`fs.cp`:** ignores its `filter` and `mode` options. [node-fs.zig](src/runtime/builtins/node-fs.zig) (`op_cp`)

## Networking

- **`http` client `req.destroy()` before the response:** gives no `'error'` event, where node gives `ECONNRESET`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **`http` backpressure:** the parser doesn't pause the socket, so a large body can gather in memory. [http.md](docs/http.md#differences-from-node)
- **`dns` answers cut short:** the `resolve` functions don't ask again over TCP, so records can be missing. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`dns` on Windows:** the resolver has no servers until `setServers` names some. [dns.md](docs/dns.md#where-jsn-differs-from-node)
- **`http2` rate limits:** they never refill, so a long connection can be cut off for resets node would allow. [http2.md](docs/http2.md#departures-from-node)

## Cryptography

- **`createHash` with cSHAKE options:** `functionName` and `customization` are ignored for shake128 and shake256, so the digest is wrong with no error. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **AES-CTR in Web Crypto:** the `length` option is ignored, so a counter that wraps within fewer bits gives wrong output. [crypto.md](docs/crypto.md#what-differs-from-node)

## SQLite

These come from jsn's own SQL engine, which the real SQLite is to replace.

- **Writing the database file:** the whole file is written over in one pass, so a failure part way leaves a broken database. [sqlite.md](docs/sqlite.md)
- **Two connections to one file:** they don't see each other's changes until one reopens, and there is no write-ahead log. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **The authorizer:** it reports fewer actions than node, and `SQLITE_IGNORE` lets the action through. [sqlite.md](docs/sqlite.md#what-differs-from-node)
- **`backup`:** misses changes made while it runs. [sqlite.md](docs/sqlite.md#what-differs-from-node)

## Other Node.js modules

- **Deep equality of keys:** `util.isDeepStrictEqual` and `node:assert` lack node's checks for `Buffer`, `KeyObject` and `CryptoKey`. [node-comparisons.zig](src/runtime/builtins/node-comparisons.zig)
- **`path.resolve("C:file")` on Windows:** uses the drive's root, where node uses the drive's own current folder. [node-modules.md](docs/node-modules.md#nodepath)
- **International domain names:** some characters, such as ligatures, can give another label than node's. [url.md](docs/url.md#domains)
- **`async_hooks` callbacks that throw:** the error is dropped, where node ends the program. [async-hooks.md](docs/async-hooks.md#differences-from-node)
- **`diagnostics_channel`:** channels are never collected, so an unused channel stays for the life of the program. [diagnostics-channel.md](docs/diagnostics-channel.md#where-it-departs-from-node)
- **`readline` character widths:** some combining and wide characters are counted as one column. [node-readline.zig](src/runtime/builtins/node-readline.zig)

## Asserts and comments that are wrong

- **`process.getBuiltinModule` in `node-globals-process.zig`:** its comment says it throws for a module the program doesn't hold, but a computed name now brings in every built-in module. Not confirmed. [faithful-port-audit.md](docs/faithful-port-audit.md)
- **Asserts that check nothing:** 28 end in `or true`: 18 in `node-fs.zig`, 7 in `node-url-pattern.zig` and 3 in `node-url-parser.zig`. [HANDOVER.md](docs/HANDOVER.md#known-problems)
- **Layout comment in `linker.zig`:** gives the wrong order for what is in the text segment. [TODO.md](TODO.md#from-the-binary-layout-review-17-december-2026)
- **Comments in `parser.zig`:** they say the tree holds one item and that an import starts loading while the parser carries on, which is an older design. [front-end.md](docs/front-end.md#limits)
- **Comment in `node-dgram.zig`:** says jsn has no `node:cluster`, which it has. [node-dgram.zig](src/runtime/builtins/node-dgram.zig)

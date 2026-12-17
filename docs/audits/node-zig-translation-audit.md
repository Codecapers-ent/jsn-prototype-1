# Audit: the Zig code that replaced the embedded Node.js JavaScript

Date: 2026-12-17. Audited at main 8dedea7 (code and binaries) and 84b11ef (behaviour comparison). This is a review only: no module code was changed.

## Summary

- **Binaries: clean.** No JavaScript source, no compiler code and no eval or JIT path is built into the runtime library files or into a compiled program, and no runtime is built into the compiler.
- **Code quality: smelly.** The modules work, but most are a line-by-line transliteration of node's JavaScript that keeps its state in JavaScript objects with string keys and calls its own functions by name while running. Helpers are copied between files, several large modules have very few unit tests, and the biggest change landed as one 74k-line commit.
- **Faithfulness to node: mixed.** Modules whose JavaScript was in the repo (buffer, path, querystring, events, util, assert, string_decoder, timers/promises) follow that JavaScript closely. fs, crypto, streams, os, URL and Web Streams never had JavaScript in the repo; they were written fresh in Zig from node's API and differ from node in the ways listed below. CLAUDE.md now requires a faithful translation of node's source (commit fd388ed).
- **Broken build (since fixed):** commit 4f191d7 removed five Temporal entries from the `Intrinsic` enum, and main did not build until d8603e5 restored them.

## Commits reviewed

The embedded JavaScript in `src/node/` was replaced with Zig over about 25 commits on 2026-12-17, from ac0a500 ("Banned embedded JavaScript and made seven Node modules native") to 8dedea7 ("Added os, process properties, URL, console, stream, Web Streams, fs and crypto"). The last JavaScript files were deleted in d74015f and 84b11ef. Before ac0a500, `src/lib/node-modules.zig` built 39 JavaScript files into the compiler with `@embedFile`.

## Broken build on 4f191d7

4f191d7 ("Removed the dead import.meta.jsn machinery") deleted `temporal_plain_time_prototype`, `temporal_plain_date_time_prototype`, `temporal_plain_year_month_prototype`, `temporal_plain_month_day_prototype` and `temporal_zoned_date_time_prototype` from the `Intrinsic` enum in `src/runtime/runtime-state.zig`, though the Temporal files added in 8d8ac2e to 4e10b75 still use them. The runtime failed to compile with 10 errors, and the Test Compiler workflow failed on 4f191d7, 9c55c36 and 8dedea7, although the commit message says the build and tests passed. It looks like a merge that dropped another agent's changes. d8603e5 restored the five lines.

## Code quality

- **Transliterated JavaScript, not native Zig.** Most modules keep their state in a JavaScript object keyed by strings and reach their own functions by name at run time: across `src/runtime/builtins/node-*.zig` there are about 1,060 `state_get` calls, 860 `call_method` calls, 290 `read_global` calls and 190 `call_state` calls, plus `node-primordials.zig`, a Zig copy of node's primordials. The worst case is `node-buffer-module.zig` (190 state lookups in 4,061 lines), then `node-events.zig` and `node-util.zig`. `node-path.zig` and `node-querystring.zig` are written as real Zig and are the exceptions. The pattern is slow and hard to follow, though it does keep the code close to node's.
- **Copied helpers.** `call_method` is defined in 8 files, `make_module_state` in 8, `throw_invalid_arg_type` in 7, `join_text` in 7 and `number_value` in 6, although `node-shared.zig` exists for shared helpers.
- **Assertions that check nothing.** 28 asserts end in `or true`, such as `assert(mode <= 0o7777 or true)` in `node-fs.zig` line 3055, in `node-fs.zig`, `node-url-parser.zig` and `node-url-pattern.zig`.
- **Thin unit tests.** Lines of code against lines of tests: `node-web-streams.zig` 5,347 / 16, `node-crypto.zig` 7,195 / 93, `node-fs.zig` 7,762 / 132, `node-url.zig` 3,328 / 221, `node-url-parser.zig` 3,180 / 200. These files cannot reach the repo's 90% coverage goal.
- **One very large commit.** 8dedea7 adds 74,173 lines across 115 files (os, URL, console, stream, Web Streams, fs and crypto) in one change, which is too big to review.
- **Home-made cryptography.** `node-crypto-core.zig` implements AES-192, RIPEMD-160, AES-GCM, AES-CCM and ChaCha20-Poly1305 itself, because `std.crypto` lacks them or has only one-shot forms. Its unit tests are 1,435 lines; home-made cryptography needs checking against published test vectors.
- **Module dispatch by string.** `evaluate_native_module` in `node-modules.zig` picks a module with 52 `std.mem.eql` comparisons on its path.
- **Dead JavaScript left behind.** 23 JavaScript files (12,040 lines) stayed in `src/node/` after their Zig replacements, although CLAUDE.md asks for them to be removed. They were deleted later in d74015f and 84b11ef.

## Binary check

Built locally with Zig 0.16.0 (`zig build`), at 8dedea7 with the five enum lines restored, and inspected:

- **Runtime library files** (`zig-out/lib/jsn-runtime-x86_64` and `-aarch64`): static PIE, stripped. The dynamic symbol table holds 115 symbols, all `jsn_` exports, and no imports. No segment is both writable and executable. The only `mprotect` and `VirtualProtect` calls set no-access guard pages (`protect_none`).
- **No JavaScript inside:** 95 random lines from the removed JavaScript files appear in none of the runtime files, the compiler or a compiled program. The largest strings in the runtime are the Intl and time zone tables.
- **No compiler inside:** of 402 string literals from `src/lib/` and `src/main.zig`, 335 are in the compiler and none of the compiler-only ones are in the runtime or a compiled program; the one shared string is the eval error message. No file in `src/runtime/` imports from `src/lib/`.
- **No runtime inside the compiler:** none of 200 samples of the runtime's machine code appear in `zig-out/bin/jsn`. With `zig-out/lib` moved away, jsn reports the missing library file and stops.
- **Compiled program:** a test program using buffer, path, util, assert, events and querystring compiled to a static executable with no dynamic loader and no writable and executable segment. `eval`, `new Function` and the `AsyncFunction` constructor all throw `EvalError`.

## Faithfulness to node's JavaScript

The removed JavaScript was node v26.15.0's own `lib/` source with jsn's edits (deprecated APIs left out, some features stubbed). Spot checks compared the Zig with both the removed JavaScript in the repo's history and node v26.15.0's `lib/`.

- **Close translations:** where JavaScript existed, the Zig follows it function by function. For example, `from_value` in `node-buffer-module.zig` makes the same checks in the same order as `Buffer.from` in node's `lib/buffer.js` (string, any ArrayBuffer, `valueOf`, `fromObject`, `Symbol.toPrimitive`) and throws the same `ERR_INVALID_ARG_TYPE`.
- **Fresh implementations:** fs, crypto, stream, os, URL and Web Streams had no JavaScript in the repo. Their files say they "follow" node, but they are new designs: for example `node-stream.zig` keeps each stream's state in its own record in a WeakMap rather than translating `lib/internal/streams/`, and `node-crypto.zig` is written from node's API rather than `lib/internal/crypto/`.

### Behaviour differences found

Five test programs (about 150 checks over buffer, fs, crypto, streams, path, util, events, assert, querystring and string_decoder) were compiled with jsn and compared with node. fs matched completely, including the order of callbacks, timers, immediates, ticks and promises. These differences change behaviour:

| Area | Difference | Where |
|---|---|---|
| crypto | `createHash('shake128' / 'shake256', { functionName, customization })` ignores both cSHAKE options without an error and returns the plain SHAKE digest. Node v26 supports them (`normalizeCShakeParameter` in `lib/internal/crypto/hash.js`). A program gets the wrong hash silently. | `read_output_length` and `make_hash`, `src/runtime/builtins/node-crypto.zig` lines 992 and 1233 |
| crypto | `pbkdf2Sync` / `pbkdf2` with no digest names the argument `"algorithm"` in its `ERR_INVALID_ARG_TYPE` message; node names it `"digest"`. | `read_pbkdf2_task`, `node-crypto.zig` line 2702 |
| crypto | `generateKeyPairSync` and the other asymmetric key functions (RSA, EC, Ed25519, Diffie-Hellman, X.509, sign and verify) throw `ERR_NOT_IMPLEMENTED`. | `node-crypto.zig`, recorded in `docs/crypto.md` |
| streams | With both a `'readable'` and a `'data'` listener, node lets `'readable'` take over and sends no `'data'` (nor `'end'` until something reads). jsn still sends `'data'`, `'end'` and `'close'`. | flowing and readable handling, `src/runtime/builtins/node-stream.zig` around lines 1365 and 1848 |
| streams | Some events fire in a different order: the `'error'` for a write after `end()` comes after other queued work, and a `pipeline` with an async generator finishes before a parallel `pipeline` where node finishes it after. | `node-stream.zig` |
| buffer | The largest Buffer is 4 GiB (`byte_length_max = 1 << 32`), so `Buffer.alloc` says `<= 4294967296` where node says `<= 9007199254740991`. This is a runtime limit on typed arrays rather than part of the translation. | `src/runtime/typed-array-buffer.zig` line 26, read by `node-buffer-binding.zig` line 162 |
| fs | The `'as'`, `'sa'`, `'as+'` and `'sa+'` open flags use `O_DSYNC`; node uses `O_SYNC`. (`'wx'` and `'wx+'` leave out `O_TRUNC`, which makes no difference with `O_EXCL`.) | `flags_of_text`, `src/runtime/builtins/node-fs.zig` line 1171 |
| fs | Callback and promise forms run the same synchronous operation on the immediate queue instead of a thread pool, and read `setImmediate` from the global object when called, so a program that replaces `globalThis.setImmediate` changes how fs callbacks run. | `queue_task`, `node-fs.zig` line 4972 |
| util | `util.format('%o', [1])` leaves out hidden properties (`[ 1 ]` instead of `[ 1, [length]: 1 ]`), and `util.inspect` prints symbol keys as `Symbol(k): 1` instead of `[Symbol(k)]: 1`. `util.inspect` is jsn's own `src/runtime/inspect.zig`, not a translation of node's `lib/internal/util/inspect.js`. | `src/runtime/inspect.zig` around line 574, `node-util.zig` |
| events | No `MaxListenersExceededWarning` is emitted when an emitter passes its listener limit; the list is only marked as warned. This was already left out of the repo's JavaScript (`src/node/events.js`) and the Zig copies it. | `node-events.zig` line 1339 |

### Test caveat

The Zig was compared with node v26.15.0's source, but the behaviour tests ran against node v22.23.5, because installing node v26 was blocked in the review environment. Differences that come from node changing between v22 and v26 were set aside after checking v26's source: for example `Buffer.poolSize` is 65536 in v26 (jsn matches v26) and 8192 in v22. A run against node v26 may find a few more differences.

## Suggested next steps

These are for the agent that owns Node.js compatibility, under CLAUDE.md's new faithful translation rule:

1. Support cSHAKE `functionName` and `customization`, or throw for them, so no wrong digest is returned silently.
2. Translate the `'readable'` and `'data'` listener rules and the event order from `lib/internal/streams/readable.js` and `writable.js`.
3. Name the `digest` argument in the pbkdf2 error, and use `O_SYNC` for the `'as'` family of flags.
4. Emit `MaxListenersExceededWarning` as node does.
5. Put the copied helpers in `node-shared.zig`, remove the `or true` asserts, and add unit tests to Web Streams, crypto, fs and URL to reach 90% coverage.

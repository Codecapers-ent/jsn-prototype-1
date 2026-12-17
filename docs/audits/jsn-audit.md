# jsn audit

Date: 2026-12-17. The Zig code that replaced the embedded Node.js JavaScript was audited at main 8dedea7 (code and binaries) and 84b11ef (behaviour comparison). This is a review only: no module code was changed. The TypeScript and JavaScript standard library results are rechecked separately and recorded in their own section below.

## Summary

- **Binaries: clean.** No JavaScript source, no compiler code and no eval or JIT path is built into the runtime library files or into a compiled program, and no runtime is built into the compiler.
- **Code quality: smelly.** The modules work, but most are a line-by-line transliteration of node's JavaScript that keeps its state in JavaScript objects with string keys and calls its own functions by name while running. Helpers are copied between files, several large modules have very few unit tests, and the biggest change landed as one 74k-line commit.
- **Faithfulness to node: mixed.** Modules whose JavaScript was in the repo (buffer, path, querystring, events, util, assert, string_decoder, timers/promises) follow that JavaScript closely. fs, crypto, streams, os, URL and Web Streams never had JavaScript in the repo; they were written fresh in Zig from node's API and differ from node in the ways listed in [node-differences.md](node-differences.md). CLAUDE.md now requires a faithful translation of node's source (commit fd388ed).

## Commits reviewed

The embedded JavaScript in `src/node/` was replaced with Zig over about 25 commits on 2026-12-17, from ac0a500 ("Banned embedded JavaScript and made seven Node modules native") to 8dedea7 ("Added os, process properties, URL, console, stream, Web Streams, fs and crypto"). The 23 JavaScript files left over were deleted afterwards: 9 in d74015f to 685246b, and the last 14 (6,914 lines) in the commit that updated this note, so `src/node/` no longer exists. Before ac0a500, `src/lib/node-modules.zig` built 39 JavaScript files into the compiler with `@embedFile`.

## Code quality

- **Transliterated JavaScript, not native Zig.** Most modules keep their state in a JavaScript object keyed by strings and reach their own functions by name at run time: across `src/runtime/builtins/node-*.zig` there are about 1,060 `state_get` calls, 860 `call_method` calls, 290 `read_global` calls and 190 `call_state` calls, plus `node-primordials.zig`, a Zig copy of node's primordials. The worst case is `node-buffer-module.zig` (190 state lookups in 4,061 lines), then `node-events.zig` and `node-util.zig`. `node-path.zig` and `node-querystring.zig` are written as real Zig and are the exceptions. The pattern is slow and hard to follow, though it does keep the code close to node's.
- **Copied helpers.** `call_method` is defined in 8 files, `make_module_state` in 8, `throw_invalid_arg_type` in 7, `join_text` in 7 and `number_value` in 6, although `node-shared.zig` exists for shared helpers.
- **Assertions that check nothing.** 28 asserts end in `or true`, such as `assert(mode <= 0o7777 or true)` in `node-fs.zig` line 3055, in `node-fs.zig`, `node-url-parser.zig` and `node-url-pattern.zig`.
- **Thin unit tests.** Lines of code against lines of tests: `node-web-streams.zig` 5,347 / 16, `node-crypto.zig` 7,195 / 93, `node-fs.zig` 7,762 / 132, `node-url.zig` 3,328 / 221, `node-url-parser.zig` 3,180 / 200. These files cannot reach the repo's 90% coverage goal.
- **One very large commit.** 8dedea7 adds 74,173 lines across 115 files (os, URL, console, stream, Web Streams, fs and crypto) in one change, which is too big to review.
- **Home-made cryptography.** `node-crypto-core.zig` implements AES-192, RIPEMD-160, AES-GCM, AES-CCM and ChaCha20-Poly1305 itself, because `std.crypto` lacks them or has only one-shot forms. Its unit tests are 1,435 lines; home-made cryptography needs checking against published test vectors.
- **Module dispatch by string.** `evaluate_native_module` in `node-modules.zig` picks a module with 52 `std.mem.eql` comparisons on its path.
- **Dead JavaScript left behind.** 23 JavaScript files (12,040 lines) stayed in `src/node/` after their Zig replacements, although CLAUDE.md asks for them to be removed. They have all been deleted since, and `src/node/` no longer exists.

## Binary check

Built locally with Zig 0.16.0 (`zig build`) at 8dedea7 and inspected:

- **Runtime library files** (`zig-out/lib/jsn-runtime-x86_64` and `-aarch64`): static PIE, stripped. The dynamic symbol table holds 115 symbols, all `jsn_` exports, and no imports. No segment is both writable and executable. The only `mprotect` and `VirtualProtect` calls set no-access guard pages (`protect_none`).
- **No JavaScript inside:** 95 random lines from the removed JavaScript files appear in none of the runtime files, the compiler or a compiled program. The largest strings in the runtime are the Intl and time zone tables.
- **No compiler inside:** of 402 string literals from `src/lib/` and `src/main.zig`, 335 are in the compiler and none of the compiler-only ones are in the runtime or a compiled program; the one shared string is the eval error message. No file in `src/runtime/` imports from `src/lib/`.
- **No runtime inside the compiler:** none of 200 samples of the runtime's machine code appear in `zig-out/bin/jsn`. With `zig-out/lib` moved away, jsn reports the missing library file and stops.
- **Compiled program:** a test program using buffer, path, util, assert, events and querystring compiled to a static executable with no dynamic loader and no writable and executable segment. `eval`, `new Function` and the `AsyncFunction` constructor all throw `EvalError`.

## Faithfulness to node's JavaScript

The comparison with node's JavaScript, every behaviour difference, every test and its result, and the test programs are in [node-differences.md](node-differences.md).

## TypeScript and JS standard library results

The recheck of the TypeScript and JavaScript standard library results is in progress; this section will be filled in when it finishes.

## Suggested next steps

These are for the agent that owns Node.js compatibility, under CLAUDE.md's new faithful translation rule:

1. Support cSHAKE `functionName` and `customization`, or throw for them, so no wrong digest is returned silently.
2. Translate the `'readable'` and `'data'` listener rules and the event order from `lib/internal/streams/readable.js` and `writable.js`.
3. Name the `digest` argument in the pbkdf2 error, and use `O_SYNC` for the `'as'` family of flags.
4. Emit `MaxListenersExceededWarning` as node does.
5. Put the copied helpers in `node-shared.zig`, remove the `or true` asserts, and add unit tests to Web Streams, crypto, fs and URL to reach 90% coverage.

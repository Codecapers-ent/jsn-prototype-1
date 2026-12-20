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

Rechecked on 2026-12-18, from main d7e1969 to 9f060f7. Each 100% figure was rerun, and each check was read to see what it compares. Two of them measured less than they claimed. Both now compare real values, and the numbers here come from the stronger checks. Every run used a local build with Zig 0.16.0 and node v26.15.0.

- **TypeScript: 688 of 689, not 689 of 689.** 643 of the 689 counted tests printed nothing under node, so they passed whenever jsn compiled them and exited with code 0. Comparing each test's values found 20 false passes. 19 are fixed, and the last one is outside jsn's scope.
- **JavaScript standard library: still 909 of 909, but it checks definitions only.** It compares how each member is defined, never what it does. It now also compares names, lengths and property attributes.
- **What the standard library does, by Test262: 21,565 of 22,626 (95.3%).** The 4,636 Temporal tests had never run, although the standard library check counted every Temporal member.

### TypeScript check

`scripts/check-compat-typescript.sh` runs TypeScript's conformance tests. For each test it keeps, node runs the JavaScript that `ts.transpileModule` makes from it and jsn compiles the `.ts` file. A test passes when the exit codes match and the output is byte for byte the same; error output is not compared, and each run may take 10 seconds. A test that node itself fails is listed and not counted.

It leaves out 4,339 tests whose baseline expects compile errors, that need several files or that use compiler settings jsn does not follow; 439 tests that are JavaScript only; and 27 tests of the legacy decorators, which are left out as deprecated.

**What was wrong.** 643 of the 689 counted tests declare types, classes and values but print nothing, so node's output and jsn's were both empty. Those tests only showed that jsn compiled the file and exited with code 0, not that the values were right.

**The fix (d7e1969).** The check now adds a short observer to the end of each test, in the `.ts` and in node's `.js`, that prints every top-level binding the test declares, two levels deep. It reads properties through their descriptors, so no getter runs, and prints standard globals such as `Object.prototype` by name. It prints only names that appear in the TypeScript source, so the helpers TypeScript emits, such as `__esDecorate`, are left out. 725 tests now print something to compare.

**What it found.** The first run gave 669 of 689, so 20 tests had passed falsely:

- **12 leaked private fields.** jsn stores a private element such as `#x` as a property keyed by a private symbol, and `Reflect.ownKeys` and `Object.getOwnPropertySymbols` listed those keys, so any code could see that a class has private state. Tests such as `classStaticBlock17` and `autoAccessor2`. Fixed in `append_table_keys` in `src/runtime/object.zig`, and recorded in [security.md](../security.md).
- **1 dropped namespace.** In `ambientInsideNonAmbient`, a namespace whose members are all `declare` statements produced no namespace object. Fixed in `src/lib/ts-parse-ambient.zig` and `src/lib/ts-parse-namespaces.zig`.
- **6 mistakes in the observer itself**: 5 printed names of TypeScript's emitted helpers and 1 depended on the key order of built-in objects. Fixed in the check.
- **1 left as a failure.** `additionOperatorWithAnyAndEveryType` adds a function to a string, which needs `Function.prototype.toString` to return the function's source text. CLAUDE.md bans JavaScript and TypeScript source text in a compiled program, so jsn prints `function foo() { [native code] }`, as [scope.md](../scope.md) says. The test also compares against the JavaScript TypeScript emits, whose text differs from the `.ts` source, so carrying the source would not pass it either.

**Tests node fails.** Node fails 203 tests, mostly because `declare` statements transpile to references to values that do not exist; 4 time out in node and 2 throw at the top level. They are listed and not counted. jsn passes 188 of them.

**No special cases.** No conformance test name appears in `src/`, and the parser and runtime do not test for test files.

### JavaScript standard library check

`scripts/check-compat-stdlib.sh` takes the JavaScript built-in members that MDN's browser compatibility data lists, keeps those node v26 has (25 are left out because node lacks them), and asks node and jsn the same question about each member.

**What was wrong.** It compared only whether each member exists and its kind, such as function or number. A member that existed with the wrong name, length or attributes passed, and so would an empty function.

**The fix (914ba6d).** For each member it now also compares the function's `name` and `length`, whether the property is writable, enumerable and configurable, and whether an accessor has a getter and a setter. jsn still passes 909 of 909. The check still says nothing about what a member does; Test262 measures that.

### Test262 built-ins

`scripts/check-conformance.sh` compiles each test under Test262's `test/built-ins` with its harness files as one module, runs it and counts it as passed when it exits with code 0 (an async test must also print its completion line, and a runtime negative test must throw the named error). The runs used a release build and Test262 commit b990dfe9.

**What was wrong.**

1. It skipped every feature after ECMAScript 2025, including the ones node v26 ships and the standard library check counts: Temporal (4,636 tests), `using` and DisposableStack, `Map.prototype.getOrInsert`, `Error.isError`, Base64 on `Uint8Array`, `RegExp.escape`, `Array.fromAsync`, `Iterator.concat`, `JSON.rawJSON` and `Atomics.pause`. These now run (914ba6d).
2. The harness file `resizableArrayBufferUtils.js` makes its typed array subclasses with `new Function`, which jsn refuses, as CLAUDE.md requires. Its list of constructors then held `undefined`, and about 170 Array and TypedArray tests failed for that alone. The check now writes the three classes out (914ba6d).
3. Among the newly run features were proposals that node v26 lacks too: iterator chunking, `Iterator.prototype.includes` and `join`, the `Error.prototype.stack` accessor and the RegExp `\A` and `\z` boundaries. Their 170 failures measured nothing jsn is meant to have, so they are skipped now (9f060f7).

**Results.**

| Run | Tests run | Passed | Failed | Skipped |
| --- | --- | --- | --- | --- |
| The check as it was | 17,615 | 16,434 | 1,181 | 6,393 |
| Running the features node v26 ships | 22,813 | 21,413 | 1,400 | 1,195 |
| With the typed array helper fixed | 22,813 | 21,582 | 1,231 | 1,195 |
| With proposals node lacks skipped | 22,626 | 21,565 | 1,061 | 1,382 |
| After the fixes up to 51362cc (2026-12-18) | 22,626 | 22,508 | 118 | 1,382 |

The features that had never run:

| Feature | Passed |
| --- | --- |
| Temporal | 4,441 of 4,636 |
| explicit-resource-management | 228 of 232 |
| Array.fromAsync | 85 of 97 |
| upsert | 70 of 70 |
| uint8array-base64 | 67 of 68 |
| iterator-sequencing | 39 of 40 |
| json-parse-with-source | 15 of 21 |
| RegExp.escape | 19 of 19 |
| Error.isError | 10 of 10 |
| Atomics.pause | 5 of 5 |

**Where the 1,061 failures are.** RegExp 466, Temporal 195, Array 100, Object 68, Promise 30, Function 26, String 26, Atomics 19, Iterator 18, TypedArrayConstructors 16, TypedArray 11, DataView 10, JSON 10, and 66 across smaller folders. The biggest causes:

- **442 crashes in RegExp property escapes.** Every test under `RegExp/property-escapes` that jsn fails ends in a segmentation fault (exit code 139). `\p{...}` classes are broken in the compiled regular expressions.
- **116 Temporal tests** throw "jsn does not support the relativeTo option of Temporal.Duration yet".
- **About 95 tests are harness differences, not jsn bugs.** Each test runs as a module, so top-level `this` is `undefined`, where a script test expects the global object; tests such as `Infinity/prop-desc.js` fail on that. 3 more tests time out.

**What is skipped and why.** 192 parse-phase tests, which the parser check covers; 183 that run only as scripts; 180 that call a `Function` constructor and 48 that need `eval`, which jsn must not support; 158 that need a second realm and 112 that need the `$262.agent` host hook; and the proposals node v26 does not ship. `wellKnownIntrinsicObjects.js` also looks intrinsics up with `new Function`, so its 75 tests run with those lookups giving `undefined`.

The `test/language` folder was not rerun in this recheck.

**Update, 2026-12-18 at 51362cc: 22,508 of 22,626 (99.5%).** The RegExp property escapes, Temporal `relativeTo`, the Array, Object, Promise and Function failures and the rest of the list below were fixed in batches. Of the 118 tests left, node fails 97 too, so they are not jsn's to fix: Promise 25, Temporal 22, Atomics 15, Function 9, Iterator 7, DataView 6, RegExp 4, Array 2 and 7 more. The other 21 are out of scope:

- **10 need the source text of a function.** The tests under `Function/prototype/toString` for classes, methods and private methods compare `toString` with the function's source. CLAUDE.md bans JavaScript source text in a compiled program, so jsn gives the `[native code]` placeholder.
- **9 compile code at run time.** `Function/S15.3_A2_T1`, `A2_T2` and `A3_T1` call the `Function` constructor, four `Object/seal` tests and `Function/prototype/toString/AsyncGenerator` use the `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors, and `Proxy/create-target-is-not-a-constructor` calls `eval`. CLAUDE.md requires each of these to throw `EvalError`.
- **2 leave a rejection unhandled.** `Promise/prototype/then/rxn-handler-fulfilled-next-abrupt` and `rxn-handler-rejected-next-abrupt` throw in a handler whose promise nobody handles, and node also exits with code 1 when it runs them as modules, as the check does.

So every built-ins test that node passes and that jsn may pass now passes. TypeScript stays at 688 of 689 and the JavaScript standard library at 909 of 909.

### CI during the recheck

8dedea7 broke the build on several platforms. abfbade fixed the Temporal build, and 3c635eb fixed Arm Linux and macOS on Arm; afd6ae6, from another agent, fixed the macOS and Windows test failures. On afd6ae6 three jobs still failed, and were left alone as asked, because the agent fixing CI owns them: the Windows unit tests (the `node-os` system error test expects Linux error codes from the host), the Windows memory check of the hello program (17,484 KiB against a 15,360 KiB limit) and the coverage job.

### A Node.js difference found

In a `.cjs` file, top-level `this` is `undefined` in jsn, but node sets it to `module.exports`. It is in the Node.js agent's scope and is recorded here for it.

### What to fix next in this scope

1. Fix the crash in RegExp property escapes, which accounts for 442 of the 1,061 Test262 failures.
2. Support `relativeTo` in Temporal.Duration (116 failures).
3. Work through the Array, Object, Promise and Function failures, about 220 in all.
4. Give script tests a global `this` in the Test262 check, or compile them as scripts, so the 95 harness failures stop hiding real ones.

## Suggested next steps

These are for the agent that owns Node.js compatibility, under CLAUDE.md's new faithful translation rule:

1. Support cSHAKE `functionName` and `customization`, or throw for them, so no wrong digest is returned silently.
2. Translate the `'readable'` and `'data'` listener rules and the event order from `lib/internal/streams/readable.js` and `writable.js`.
3. Name the `digest` argument in the pbkdf2 error, and use `O_SYNC` for the `'as'` family of flags.
4. Emit `MaxListenersExceededWarning` as node does.
5. Put the copied helpers in `node-shared.zig`, remove the `or true` asserts, and add unit tests to Web Streams, crypto, fs and URL to reach 90% coverage.

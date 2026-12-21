# Handover

This file is for the next agent who picks up jsn's work toward 100% completion. It is updated in the same commit as every batch, so read it first and trust the repository over anything older.

## Where things stand

As of 21 December 2026, when work stopped at the maintainer's word:

- **Pushed:**
  - d3eab87, which added the what-changed pre-commit hook;
  - 56d205b, which turns the hook off again, brings this file up to date and adds the bans to CLAUDE.md (no skipping tests, and the direct-eval Test262 files named as banned tests);
  - d6c6da0, batch 1, described below;
  - 4274de4, which brings AGENTS.md in step with CLAUDE.md. The maintainer's 8b088a4 asks for the two files to be changed together.
- **The pre-commit hook is turned off.** `.githooks/pre-commit`, the scripts that installed and drove it, `what-changed.yaml`, `docs/what-changed.md` and what-changed in `mise.toml` are gone, and so is every local hook. Before every push, run every test in full by hand, as CLAUDE.md's "Run every test before every push" says.
- **Thrown away:** half-done work, at the maintainer's word, including the start of batch 2 (a resumable zlib inflater for WebSocket). Start batch 2 from the plan below.
- **Completion with batch 1:** 96.0% (48962 of 51005 checks).

| Checklist | Passed |
| --- | --- |
| ESM | 933 of 933 |
| Stdlib | 909 of 909 |
| Node | 1551 of 1686 |
| JavaScript conformance | 43365 of 45205 |
| TypeScript | 2204 of 2272 |

### CI on main

On 01e9bac every job was green on all five platforms, the Linux compatibility job included, except the unit tests on both macOS runners. The commit after it fixes both causes:

- **http2 event order (x86_64 macOS):** `node-http2-session.test.zig` and `node-http2-binding.test.zig` logged the server's `localSettings` (`settingsAck`) and the request's end after the server stream's `finish`. macOS can deliver a program's own loopback bytes a segment at a time, and `read_socket` handed the http2 session the first part as one chunk and the rest as another, after the ticks the first chunk queued. A Linux read takes them all at once. `loopback_fill` in `node-net.zig` now waits for the rest of the program's own bytes and reads them into the same chunk, as [networking.md](networking.md) explains, with a unit test in `node-net.test.zig`.
- **undici fast timers (both macOS runners):** "the fast timers fire on the shared tick and can be cleared" in `node-undici.test.zig` failed on 3 of 5 runs. The code is undici's: a 1001 ms FastTimer fires on the third 499 ms tick, about 1497 ms in, and the test's keep-alive timer ended the loop at a fixed 1600 ms, so a macOS runner that woke the loop late for two ticks ended it first. The keep-alive timer is now cleared by the fast timer's callback, with ten seconds as the limit, so the test checks the same things without racing the runner's clock. The maintainer left this call to the agent on 21 December 2026.

Check that the run on that commit is green on every job before starting batch 2.

### Next steps, in order

1. Check that CI is green on every job, as above.
2. Do batch 2, the 10 items listed below, following the method of working.

### Batch 1

fetch, the Request global and undici's dispatcher, translated from undici 8.14.1:

- **Code:** `node-fetch-index.zig`, `node-fetch-request.zig`, `node-fetch-sri.zig` and the `node-undici*.zig` files. These cover util, request, timers, connect, Client, the HTTP/1.1 client, Pool, Agent, compose, the legacy handler wrapper and the error classes. [fetch.md](fetch.md) explains them.
- **Node items now passing:** `fetch`, `Request`, "Behaviour: fetch, Response and Blob" and "Behaviour: an HTTP server and client".
- **Fixes to other modules, each faithful to node:**
  - streams: `'readable'` and `'data'` listener rules, end scheduling, and `finished` on web streams;
  - net: end of input;
  - timers: a timeout refreshed from its own callback fires again;
  - http: a set-cookie array goes out one line per value;
  - zlib: a stream's flush finishes in a later turn;
  - web streams: erroring a byte stream rejects its waiting reads.

## The rules for every batch

- **Size:** a batch is exactly 10 checklist items. Do one batch at a time, and don't start the next while one is in CI.
- **Before each commit:** run the full unit suite with `scripts/test-unit.sh tmp/unit-tests` and coverage with `CI=true scripts/test-coverage.sh tmp/coverage`, which must print `PASS: Coverage` (at least 90%).
- **Testing before a push:** the pre-commit hook is turned off, so run every test in full by hand before each push (the list is in CLAUDE.md, "Run every test before every push"). Never push with a test failing or not run.
- **Pushing:** work on main only, with no branches, no pull requests and a flat history. Run `git fetch origin main && git rebase origin/main`, then `git push origin HEAD:main`. Never merge, force-push or use git revert.
- **After pushing:** watch the CI run until every job is green, then update this file in the next batch's commit.
- **Commit messages** end with the `Co-Authored-By` line that the session's instructions give.
- **Workflows:** never change anything in `.github/workflows`. If a CI fix seems to need a workflow change, stop and ask instead.
- **Making things pass:** fix the code, never the tests or the checks. No hacks, workarounds or faked results.
- **The method and the bans:** follow the method of working and every ban below.

## Method of working

Work through one batch at a time, in these steps. Do not skip or shorten any of them.

1. **Pick the batch.** Take the next 10 failing items from the checklist results (`tmp/compat-node/results.tsv` after a local run, or the list under "The next 10 items" below). Write them down in this file before starting.
2. **Read the source you are translating.** For a node module, that is node v26.15.0's own JavaScript in `lib/`, and for fetch and WebSocket it is undici 8.14.1. Where that code calls into C++ (`internalBinding`), read what the C++ does.
3. **Translate it faithfully into Zig**, as CLAUDE.md says:
   - Keep each function's branches, argument checks, conversions and defaults in the same order.
   - Use the same error classes, codes and messages, and emit the same events, warnings and callbacks in the same order.
   - Don't simplify, skip, reorder or approximate anything, don't write a module from the documentation, and don't silently ignore an option.
   - Where a rule in CLAUDE.md forces a departure, note it in a comment at that place and in the module's doc.
4. **Check the behaviour against real node:**
   - Write a small reference program that covers the items' normal cases, error cases and edge cases, and run it with node v26.15.0.
   - Compile the same program with `zig-out/bin/jsn prog.mjs out`, run `./out`, and compare the output line for line.
   - Fix jsn until the two outputs match, and never change the program to hide a difference.
   - A difference that comes from another module (streams, net, http, zlib and so on) is a bug in that module: fix it there, faithfully to node's source, with its own test.
5. **Write unit tests**, with the expected output taken from node's run:
   - Put them in the module's `*.test.zig`.
   - Import each new test file from its module with `test { _ = @import(...); }`.
   - Cover the new code well enough that the total stays at 90% or more.
6. **Document it.** Add the feature to `docs/`, explaining how it works, where the code is and what to know before changing it, and link it from [how-it-works.md](how-it-works.md) or [runtime.md](runtime.md). Diagrams are Mermaid.
7. **Run everything before committing.** While you work, you may test single files with `zig build test-file`. Before the commit you must run, in full:
   - the full unit suite: `scripts/test-unit.sh tmp/unit-tests`, which must print `PASS`;
   - coverage: `CI=true scripts/test-coverage.sh tmp/coverage`, which must print `PASS: Coverage`;
   - the smoke tests, the performance tests, the parser check, the compatibility checklists and conformance.
   A quick or partial run is never enough before a push.
8. **Update this file** with the new completion figures, what the batch did, the next 10 items and any new known problems.
9. **Commit.** There is no hook, so the runs in step 7 are the check. If any of them failed, fix the code and run them all again before committing.
10. **Push** with `git fetch origin main && git rebase origin/main`, then `git push origin HEAD:main`.
11. **Watch CI** until every job on every platform is green. If a job fails, fix the cause in a new commit, run every test again, and push again. Don't start the next batch until CI is green.

## What is banned

[CLAUDE.md](../CLAUDE.md) is the source for the rules on the code, and this list must stay in step with it. If the two ever differ, CLAUDE.md wins: fix this file.

From CLAUDE.md:

- **Dynamically compiled code:** no `eval`, no `Function` or `new Function` with code strings, and no `AsyncFunction`, `GeneratorFunction` or `AsyncGeneratorFunction` constructors. That also rules out any interpreter, JIT, run-time parser, writing machine code into memory, making memory executable, or importing functions for that. Each such call stays an error, and its compatibility checks are left out.
- **FFI:** no `node:ffi`, no `dlopen`, `dlsym` or `LoadLibrary` layer, no native call or callback trampolines, and no dynamically linked executables, not even as groundwork. `process.dlopen` falls under this.
- **Embedded JavaScript:** no JavaScript or TypeScript source text built into the compiler, the runtime or a compiled program. That means no `@embedFile` of `.js` or `.ts` files and no string literals holding source to parse. Everything is written in Zig or compiled ahead of time to native code.
- **Compiler code in a generated binary:** none. The runtime in `src/runtime/` must never import from `src/main.zig` or `src/lib/`.
- **Embedding the runtime in the compiler:** never. It is its own library file per processor in `zig-out/lib/`, and a compiler with no library file beside it stops.
- **Deprecated Node.js APIs:** anything Node.js v26 deprecates is left out (for example `node:punycode`, `module.parent` and `require.extensions`). Such items are listed in `docs/scope.md`.
- **Legacy features:** no new legacy or deprecated features of any language jsn compiles, such as Annex B additions, TypeScript's `experimentalDecorators`, parameter decorators and the `module` keyword for namespaces. Such items are listed in `docs/scope.md`.
- **Unfaithful translations:** a Node.js module is never written from the documentation, simplified or approximated.
- **Parsers out of step:** never change one of the two parsers without the other when the change fits both.
- **Undocumented features:** never add a feature without documenting it in `docs/`.
- **Skipping tests:** never skip a test to make a run pass. That rules out marking a test skipped or disabling it, filtering failures out of a checklist or a suite, and taking a test, a check or a hook target out of a run. Fix the code it tests. The direct-eval Test262 files are banned tests, not skipped ones, because direct eval itself is banned.
- **Pushing untested work:** never push before every test has run in full and passed. The pre-commit hook that used to enforce this is turned off, so nothing stops a push but you.

From the maintainer, for this project:

- **Workflows:** never change anything in `.github/workflows`. If a CI fix seems to need a workflow change, stop and ask.
- **Hacks:** no hacks, workarounds, faked results or tests changed to pass. Fix the code, never the tests or the checks.
- **Branches and history:** no branches and no pull requests. Push to main only, keep the history flat, and never merge, force-push or `git revert`.
- **Unready pushes:** never push code you know fails, and never leave finished work unpushed.
- **Batch size:** never do more than one batch of exactly 10 items at a time, and never start the next batch while one is in CI.
- **Coverage:** never push without the full unit suite passing and coverage at 90% or more.
- **Questions:** don't stop to ask questions that can be settled from the repository, this file or CLAUDE.md. Decide and keep going.

## Setting up a clone

1. Run `mise install`, which installs Zig, the one tool `mise.toml` pins.
2. Install node v26.15.0 and put it on the PATH. The checklists and the conformance run compare against it.
3. Run `zig build`.

There is no pre-commit hook to install. It was turned off on 21 December 2026. Run every test before every push, as CLAUDE.md says. The full set takes about an hour and a half, since conformance alone takes about 20 minutes on four CPUs.

## The parser check and the banned eval tests

The parser check, `scripts/check-test262-parser.sh`, used to fail on 527 Test262 files that call eval directly. Direct eval is banned in jsn, so those files are **banned tests**: the maintainer's ruling is that they are banned, not skipped. They don't break the ban on skipping tests.

- A file that must be accepted counts as a banned test only when jsn's one error is its exact message, `<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time`.
- Any other error, or a second line of output, still fails.
- So does an eval refusal in a file that must be rejected.
- The banned tests are listed in `banned.txt` in the result directory and counted in their own column.

[check-test262-parser.md](../scripts/check-test262-parser.md) explains it.

## How to work

- **Test one file while you work on it:** `zig build test-file -Dtest-file=<path>` or `-Dtest-files=a,b`, with `-Dtest-filter=<text>` for one test.
  - Under `zig build`, any output a test writes to stderr marks the step " w" even when every test passed.
  - `scripts/test-unit.sh` runs the binaries directly and is the real check.
- **Check a translation against node:** write a reference program and run it with node, then compile the same program with `zig-out/bin/jsn prog.mjs out` and run `./out`.
  - For undici internals, `require` the npm undici 8.14.1 package in node.
  - The dispatcher tests reach jsn's internal classes through the fetch module's state.
- **Every new `*.test.zig`** has to be imported from its module with `test { _ = @import(...); }`, or the runtime test binary and the coverage run never run it.
- **The coverage margin is thin**, at about 100 lines over 90%. Write tests for the new code in the same batch.
- **On loopback in containers,** listen on `127.0.0.1`. A bare `listen(0)` can fail there with EAFNOSUPPORT.

## The next 10 items (batch 2)

These come from `tmp/compat-node/results.tsv`, with the checklist and item for each:

1. Globals: `WebSocket`
2. node:http: `WebSocket`
3. node:inspector: `import "node:inspector"`
4. node:inspector: `inspector.Session`
5. node:inspector: `session.connect`
6. node:inspector: `session.connectToMainThread`
7. node:inspector: `session.disconnect`
8. node:inspector: `session.post`
9. node:inspector: `inspector.close`
10. node:inspector: `inspector.open`

### WebSocket needs zlib streams that inflate as data arrives

WebSocket is undici's `lib/web/websocket` (about 3400 lines). Its permessage-deflate extension writes to `zlib.createInflateRaw()` and calls `flush()` for each message, and it keeps the window from one message to the next.

jsn's zlib streams gather all their input and only inflate when the stream ends (see [zlib.md](zlib.md)), so they need two changes first:

- A resumable inflater in `node-zlib-core.zig`: an `Inflater` that takes input piece by piece and decodes a cut-off block again from its start once more bytes come. An early version was thrown away with the other half-done work, so write it fresh.
- The ZlibBase streams of node's `lib/zlib.js`, translated over that inflater.

After the WebSocket and inspector items, the rest of the failing node items are:

- node:crypto's asymmetric keys (Sign, Verify, DiffieHellman, ECDH, X509Certificate, key generation and prime functions);
- node:tls, https and `http2.createSecureServer`, which need TLS;
- node:inspector's Network events;
- v8's profiler functions;
- `process.report.writeReport`.

`process.dlopen` loads native addons, which is FFI, so it should be left out and listed in `docs/scope.md`, not implemented.

## Known problems

- **zlib:** streams emit their output only when they end or flush, and they compress each flush as independent blocks. [zlib.md](zlib.md) records both.
- **http:** a client `req.destroy()` before the response sometimes gives no 'error' event.
- **fetch:** `https:` URLs fail with NotSupportedError until node:tls exists, and HTTP/2 connections are not supported yet. [fetch.md](fetch.md) lists the departures.
- **timers:** `start_timer`, `refresh_timer` and a repeating timer's restart in `event-loop.zig` start from `rt.loop_milliseconds`, the clock read at the start of the turn, where node's `insert` reads `getLibuvNow()`, which updates the loop's clock first (`Environment::GetNowUint64`). A timer set after a long stretch of JavaScript in one turn so fires early. The event-loop tests move `rt.loop_milliseconds` by hand, so a fix has to keep that clock from going backwards.
- **Conformance:** 1840 JavaScript conformance tests fail. `tmp/compat-conformance/failures.txt` lists them by area after a local run.

# Handover

This file is for the next agent who picks up jsn's work toward 100% completion. It is updated in the same commit as every batch, so read it first and trust the repository over anything older.

## Where things stand

As of 20 December 2026:

- **main:** CI green on every job at 2c19d61.
- **Completion:** 96.0% (48958 of 51005 checks).

| Checklist | Passed |
| --- | --- |
| ESM | 933 of 933 |
| Stdlib | 909 of 909 |
| Node | 1547 of 1686 (1551 with batch 1) |
| JavaScript conformance | 43365 of 45205 |
| TypeScript | 2204 of 2272 |

- **This commit:** sets up [what-changed](what-changed.md) and the pre-commit hook.
- **Batch 1:** fetch, the Request global and undici's dispatcher, translated from undici 8.14.1. It passes the full unit suite, coverage (90.05%), the smoke tests and the checklists locally, and it is the next commit.

## The rules for every batch

- **Size:** a batch is exactly 10 checklist items. Do one batch at a time, and don't start the next while one is in CI.
- **Before each commit:** run the full unit suite with `scripts/test-unit.sh tmp/unit-tests` and coverage with `CI=true scripts/test-coverage.sh tmp/coverage`, which must print `PASS: Coverage` (at least 90%).
- **Committing:** commit only through the pre-commit hook. Never use `--no-verify`, and never capture a what-changed baseline by hand.
- **Pushing:** work on main only, with no branches, no pull requests and a flat history. Run `git fetch origin main && git rebase origin/main`, then `git push origin HEAD:main`. Never merge, force-push or use git revert.
- **After pushing:** watch the CI run until every job is green, then update this file in the next batch's commit.
- **Commit messages** end with the `Co-Authored-By` line that the session's instructions give.
- **Workflows:** never change anything in `.github/workflows`. If a CI fix seems to need a workflow change, stop and ask instead.
- **Making things pass:** fix the code, never the tests or the checks. No hacks, workarounds or faked results.
- **CLAUDE.md:** follow all of it, in particular:
  - Every Node.js module is a faithful translation of node v26.15.0's `lib/`; undici 8.14.1 is the version for fetch.
  - No eval or other dynamically compiled code.
  - **No FFI:** no `node:ffi`, dlopen layer or native call trampolines, not even as groundwork.
  - No embedded JavaScript, and no compiler code in the runtime.
  - Leave out what is deprecated or legacy.
  - Keep the two parsers in sync.
  - Document every feature in `docs/`, with Mermaid for diagrams.

## Setting up a clone

1. Run `mise install` and then `scripts/install-hooks.sh`, which symlinks `.githooks/pre-commit` into the clone. Never run `git config core.hooksPath`.
2. Install node v26.15.0 and put it on the PATH. The checklists and the conformance run compare against it.
3. Run `zig build`.

The hook runs `scripts/run-changed.sh`, which runs each target that watches a changed file:

- compile, the unit tests and coverage;
- the smoke tests and the performance tests;
- the parser check;
- the compatibility checklists and conformance.

[what-changed.md](what-changed.md) lists the targets and the files each one watches. The first commit in a fresh clone runs every target, which takes about an hour, since conformance alone takes about 20 minutes on four CPUs.

## The parser check and eval

The parser check, `scripts/check-test262-parser.sh`, used to fail on 527 Test262 files that call eval directly, because jsn refuses direct eval on purpose. The maintainer chose option 1:

- A file that must be accepted is skipped only when jsn's one error is its exact message, `<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time`.
- Any other error, or a second line of output, still fails.
- So does an eval refusal in a file that must be rejected.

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

- A resumable inflater in `node-zlib-core.zig`. One has been written and tested on its own (`Inflater`, fed piece by piece, which redecodes a cut-off block once more bytes come), but it is not committed yet.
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
- **Conformance:** 1840 JavaScript conformance tests fail. `tmp/compat-conformance/failures.txt` lists them by area after a local run.

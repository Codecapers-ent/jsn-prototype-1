# Testing jsn

jsn's tests are unit tests of every function in `src/`, smoke tests that run each example under node v26 and compiled with jsn and compare the two, performance tests of the compiler, checks of the parser against Test262 and acorn, and compatibility checks that measure how much of a complete implementation jsn gives. This doc says what each one checks and how to run it. Each script has a `.md` file beside it in `scripts/` with its arguments.

Build the compiler first. Every smoke test runs `zig-out/bin/jsn`:

```sh
zig build
```

## Unit tests

Every function in `src/`, in the compiler and in the runtime, has direct unit tests in the test file beside its source file: `x.zig` has its tests in `x.test.zig`. Tests that allocate use `std.testing.allocator`, which fails a test that leaks, and functions that allocate are also tested with every allocation failing in turn. The runtime's tests run on the host against a test platform, so they need no target machine.

### Every test is checked for leaks

Every unit test runs on Zig's debug allocator, `std.testing.allocator`, so a block a test leaves unfreed fails it, with the place the block was allocated. No test uses an arena or the page allocator, which would hide a leak. Memory the code under test makes with its own allocators goes there too:

- **The runtime's own memory.** In a test build, `realm.create_runtime` calls `system_memory.check_with_debug_allocator`, so every block of the runtime's system memory comes from `std.testing.allocator` instead of its pages, zeroed and counted as before. A runtime test that leaks a table, a message being built or a built-in's native state fails.
- **The compiler's workers.** In a test build each worker's `WorkerAllocator` takes `std.testing.allocator` as its backing allocator and `check_with_debug_allocator` hands every block straight to it, with no slab or cache. The test of `frees_modules` off gives `compile` a `KeptModules`, which keeps what `compile` leaves and `free_kept_modules` frees.
- **The runtime library the compiler tests link.** Each compiler test that compiles reads it with `open_test_runtime` and frees it with `close_test_runtime`.
- **The platform tests' fake memory.** The fake `mmap` and `VirtualAlloc` of the macOS and Windows platform tests take their memory from `std.testing.allocator`.

A leak is fixed in the code that leaks, never by loosening the check. Native state a built-in keeps for a JavaScript object goes in a native resource, which the collector frees with the object and the runtime frees when it is destroyed, as [garbage-collection.md](garbage-collection.md#native-resources) explains, and a message being built is freed by its owner with `defer`, so a call in the middle that throws leaks nothing.

| Command | What it runs |
| --- | --- |
| `zig build test` | Every unit test, of the compiler and of the runtime. |
| `zig test -fllvm src/runtime/runtime.zig` | The runtime's unit tests alone. |
| `scripts/test-unit.sh tmp/unit-tests` | Every unit test, with an overview of the results by test file. |
| `scripts/test-coverage.sh tmp/coverage` | Every unit test and one compile under kcov. It fails on a failed test, a crash or a leak, as test-unit.sh does, so it is the unit test run of CI's Linux x86_64 workflow. Run by hand it also fails unless every line of `src/` ran; in CI, unless at least 90% of them ran. |

The coverage check holds every non-test file in `src/` to 100% line coverage when it runs locally. In CI, where GitHub sets `CI` to `true`, it passes when at least 90% of the lines of `src/` ran, because some files, such as the macOS and Windows platform layers, cannot run on the Linux runner. `COVERAGE_MINIMUM_PERCENT` sets the share for any run. The overview opens with the total, the share of the lines of `src/` that ran, with the lines counted and the minimum required, marked ✅ or ❌, so the run summary shows it first; below it, each file with lines that never ran is marked. It runs on Linux x86_64 and needs `kcov` and `jq`. Each run first deletes the reports of earlier runs from the report directory, because kcov keeps a report for every build of a binary and its merge counts them all, which once let a local run count lines the code no longer had and pass where CI failed.

The performance targets are looser in CI too: [performance.md](performance.md#targets-in-ci) explains how.

## Smoke tests

Each example in `examples/` is a `.js` file, or a `.ts` file in `examples/typescript/`: a program, or a module of a program made of several modules. Its smoke test checks it against node live: node v26 runs the example as an ES module, jsn compiles it for the platform the test runs on and the executable runs, both from the example's folder. The executable must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes as node, also when every write to standard output fails. Node is the only reference, and the smoke tests read no stored output. Every `.js` file in a smoke test's folder is checked as an entry, the modules that other examples import included, since node runs each one as an entry. The examples in `examples/skipped/` cover features that [scope.md](scope.md) skips on purpose, and no smoke test checks them.

The examples are grouped by area:

| Folder | What its examples cover |
| --- | --- |
| `examples/language/` | Each area of the language: classes, closures, destructuring, generators, iterators, exceptions, regular expressions, template literals and more. |
| `examples/builtins/` | Each area of the built-ins, such as `Array`, `Map` and `Set`, `JSON`, `Date`, `RegExp`, `Proxy` and `Reflect`, typed arrays and timers. |
| `examples/node/` | Each built-in Node.js module jsn gives, such as `node:path`. |
| `examples/async/` | Promises, async functions, async iteration, top-level `await` and the order of jobs and timers. |
| `examples/modules/` | Imports and exports in every form, cycles, live bindings, namespaces, dynamic `import()`, JSON modules and `import.meta`. |
| `examples/programs/` | Larger programs that use many features together, such as a calculator and a Markdown converter. |
| `examples/getting-started/` | The programs of the getting started guides, run with the arguments, and for a server the requests, a reader would give them. The guides must show the same code. |
| `examples/typescript/` | Each TypeScript feature jsn compiles, as `.ts` files, which node v26 runs by erasing their types and jsn reads with its TypeScript parser. [examples/typescript/README.md](../examples/typescript/README.md) lists the features. |
| `examples/syntax/` and `examples/syntax-errors/` | The parser alone, checked live: `jsn --parse` must print the same tree that acorn gives for each module in `syntax/`, and must reject each module in `syntax-errors/` on the same line that `node --check` reports, with exit code 1. |

| Command | What it runs |
| --- | --- |
| `scripts/test-examples.sh zig-out/bin/jsn tmp/examples` | Every smoke test, as many at once as the machine has processors, with an overview of the results. |
| `scripts/test-<name>.sh zig-out/bin/jsn` | One smoke test, such as `scripts/test-hello-world.sh` or `scripts/test-language-classes.sh`. |
| `scripts/test-targets.sh zig-out/bin/jsn` | Compiles `examples/hello.js` for every target and checks each executable's file format and processor. Run it before a push: the workflows build and test each platform on its own runner. |

To add an example, write the `.js` file in a folder that a smoke test checks, and check it with `scripts/test-smoke.sh zig-out/bin/jsn <file>`. A new folder needs its own smoke test script with its `.md` file, copied from an existing pair. `scripts/smoke-test-lib.sh` holds the steps every smoke test shares.

## Performance tests

The performance tests hold the compiler to targets for compile time and peak memory, among them perf-parse for the parser alone. [performance.md](performance.md) lists the targets and explains how the tests measure.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/test-performance.sh tmp/release-safe/bin/jsn tmp/performance
```

## The collector's tests

Three checks hold the garbage collector to keeping what is reachable and freeing what is not, as [garbage-collection.md](garbage-collection.md#testing-the-collector) explains:

| Command | What it checks |
| --- | --- |
| `scripts/check-gc-stress.sh tmp/gc-stress` | Builds jsn with `-Dgc-stress`, whose runtime collects at every 97th heap allocation and spoils the cells it frees, and runs every smoke test and a fiftieth of JavaScript conformance with it. A conformance test that passes with the normal build and not the stress build fails the check. `all` as the second argument runs every conformance test and `none` runs none. `GC_STRESS_INTERVAL=1` collects at every allocation, the full mode. |
| `scripts/test-gc.sh zig-out/bin/jsn` | A smoke test: every kind of value that holds others keeps them through many collections, as node does. |
| `scripts/perf-gc-flat-heap.sh tmp/release-safe/bin/jsn` | A performance test: long programs whose memory must stay flat when they run four times as many rounds. |

The pre-commit hook leaves the stress check out, at the maintainer's word of 30 December 2026, to keep the commit check short: with the default of a collection at every 97th allocation, `examples/gc/holds-values.js` alone takes about 7 minutes. CI runs it on every push in its own job beside the others, and `scripts/test-everything.sh --only gc-stress` runs its smoke tests by hand.

## Parser check

One script measures the parser against the published references and reports a pass rate. CI's Linux x86_64 workflow runs it after every push, in its Parser check job, and local runs leave it out. `scripts/test-everything.sh --force --only parser-check` runs it by hand and installs Test262 and acorn, which it needs in `/tmp`.

| Command | What it checks |
| --- | --- |
| `scripts/check-test262-parser.sh zig-out/bin/jsn tmp/test262-parser` | The parser, with `jsn --parse`, against the Test262 parser tests and the syntax tests of Test262. Each file that must parse must print acorn's exact tree, and each file that must fail must be rejected. |

Its `.md` file gives the commands that install acorn and clone Test262 into `/tmp`. The JavaScript conformance checklist, below, runs the rest of Test262. Node v26, run live by every smoke test, is the reference for every example, and acorn gives the tree of every syntax example, so a difference from either is a bug in jsn. The syntax tests need acorn, which `scripts/install-acorn.sh` installs.

## Compatibility checks

The compatibility checks measure jsn against what a complete implementation gives, beyond jsn's [scope](scope.md), so many of them fail and a failed check never fails a script or CI. Each writes a collapsible checklist, with a ticked box for each check jsn passes, to the run summary in CI and to standard output locally. They run node v26 as the reference, or Bun for Bun's own API.

One command runs all six and prints the project's completion percentage, the share of their counted checks that jsn passes. [check-completion.md](../scripts/check-completion.md) says what it needs:

```sh
scripts/check-completion.sh
```

| Command | What it checks |
| --- | --- |
| `scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm` | ECMAScript, ES5 to ES2025 run as ES modules: every test of the [ECMAScript compatibility table](https://github.com/compat-table/compat-table), and the ES module checks in `compat/esm`. |
| `scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib` | The JavaScript standard library: every built-in object, constructor, function, method and property that [MDN's browser compatibility data](https://github.com/mdn/browser-compat-data) lists as standard, including `Intl`, found where the specification puts it with the same kind as in node. |
| `scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node` | Node.js v26 as an ES module sees it: every module, class, method and property that [node's API documentation](https://nodejs.org/docs/latest-v26.x/api/) names, checked to exist with node's type, and the behaviour checks in `compat/node`. |
| `scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun` | [Bun's standard library](bun.md): every name that Bun 1.4.5's own type definitions declare and node does not have, checked to exist with Bun's type, and the behaviour checks in `compat/bun`. Bun is the reference, fetched into `tmp/bun`. |
| `scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance` | JavaScript conformance: every test of the JavaScript language standard, ECMA-262, under `test/language` and `test/built-ins` of [Test262](https://github.com/tc39/test262), its official test suite, at a pinned commit that the script fetches into `/tmp/test262` when that folder is missing. jsn compiles and runs each test, node runs the same file, and the tests of code made at run time and of host hooks are left out. The first run takes about 25 minutes on four CPUs, a run with nothing changed seconds; `tmp/compat-conformance/results.tsv.md` is the checklist and `failures.txt` the failures. [compatibility.md](compatibility.md#running-the-javascript-conformance-checklist-locally) explains it. |
| `scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript` | TypeScript, which jsn compiles in part, with its TypeScript parser: the checks in `compat/typescript`, one folder per chapter of the [TypeScript Handbook](https://www.typescriptlang.org/docs/handbook/), and every single-file [conformance test](https://github.com/microsoft/TypeScript/tree/v6.0.3/tests/cases/conformance) of TypeScript 6.0.3 that its compiler accepts and that is not plain JavaScript. TypeScript's compiler makes the JavaScript node runs as the reference. |

[compatibility.md](compatibility.md) explains how the checklists decide that a check passes, what they leave out and what a completion of 100% guarantees. [compat/README.md](../compat/README.md) explains how to write an ES module check, a Node.js or Bun behaviour check or a TypeScript check.

## Target times

Every test suite has a target time, one for a local run and one for the workflow, and a suite that has not finished by its target fails with an error, at the maintainer's word on 28 December 2026. `scripts/test-targets.tsv` holds the targets, which the pre-commit hook and the workflow both read, so they cannot drift apart. Each suite's script sources `scripts/test-target-lib.sh` and calls `run_within_target` first thing, so the limit holds however the script is started: the hook, the workflow or by hand. When a suite reaches its target, the library stops the script and every process it started and fails with an error that names the suite, its target, the platform and the script's last line of output. A finished suite prints how long it took against its target, and every run is added to `tmp/test-durations.tsv`, so the hook records each target's time. `JSN_TEST_TARGETS_FILE` names another file of targets, which is how the library is tested with a target set absurdly low. A checklist's failing checks still do not fail a run; only running past the target, or not being able to run, does.

The workflow targets are each job's time on 30d58d2, the last green run before tree shaking (run 52054193798), plus about half, rounded up: they come from a healthy run, never a slow one. The local targets are the measured ones where there is a measurement: conformance 30 minutes, against 24 on 23 December, and the whole hook 60 minutes, against 50 on 23 December. The other local targets come from the slowest passing time each suite had in the hooks of 28 December 2026, with the other suites running beside it, plus a margin of a quarter to a half, rounded up: unit tests 458 s, coverage 436 s, compatibility checks from 54 s (standard library) to 229 s (ESM) and 525 s (TypeScript, whose 12 minutes stand), and performance tests 29 s. A target is only ever tightened from a measured time, never loosened.

| Suite | Local | Workflow |
| --- | --- | --- |
| Whole hook (`hook`) | 60 min | - |
| `compile` (`zig build`) | 10 min | - |
| Unit tests | 10 min | 11 min x86_64 Linux, 10 aarch64 Linux, 30 x86_64 macOS, 23 aarch64 macOS, 14 Windows |
| Coverage | 10 min | 14 min |
| Smoke tests | 10 min | 10 min x86_64 Linux, 11 aarch64 Linux, 22 x86_64 macOS, 17 aarch64 macOS, 16 Windows |
| Performance tests | 3 min | 16 min Linux, 34 x86_64 macOS, 23 aarch64 macOS, 21 Windows |
| Parser check | 10 min | 10 min |
| Each compatibility checklist | 2 min standard library, 2.5 Node.js and Bun, 6 ESM, 12 TypeScript | 12 min |
| JavaScript conformance | 30 min | - |
| A conformance share | - | 17 min |

## Before every push

The pre-commit hook runs [scripts/test-everything.sh](../scripts/test-everything.md), which runs the debug build, the unit tests and the smoke tests, each when its files changed since it last passed, as [what-changed](what-changed.md) decides, and refuses the commit when one fails. `scripts/install-hooks.sh` enables it in a clone. Before pushing, run the unit tests and the smoke tests in full as well, which `scripts/test-everything.sh --force` does, as [CLAUDE.md](../CLAUDE.md) says, and push only when both pass.

Those two suites are the only tests of a local run, at the maintainer's word on 31 December 2026. The coverage check, the parser check, the compatibility checklists, JavaScript conformance, the performance tests with their ReleaseSafe build and the collector's stress check are left to CI, where they must pass after every push. `scripts/test-everything.sh --only <target>` still runs any of them by hand. A local run builds jsn once, the debug build, as [CLAUDE.md](../CLAUDE.md) says under "One build per push".

## Continuous integration

The [test workflows](workflows/test-compiler.md), one for each platform, run the unit tests, the smoke tests and the performance tests on every platform, JavaScript conformance on Linux and Windows, the five compatibility checklists and the project completion on Linux, and, on Linux x86_64 alone, the parser check, the collector's stress check and the coverage check, since kcov runs there and the unit tests run only under coverage there. No workflow runs the smoke test `test-targets`, which writes executables for other platforms, or the performance test `perf-parallel-scaling`, which the runners' processors can't show. Conformance and the checklists are off on the Macs, and the checklists on Windows, for now, as [test-compiler.md](workflows/test-compiler.md) says, and are to come back. Where one job runs several suites, it runs them side by side through `scripts/test-everything.sh --ci`, the pre-commit hook's runner. They run on every push to `main` and on pull requests, but not on one that changes only documentation, and show an overview of each on the run page.

### CI

The two runtime packages, which every build compiles for freestanding x86_64 and aarch64, are the longest part of a build, several minutes even on a fast runner, and they are the same files whatever machine builds them. So each test workflow's runtime packages job builds them once for that workflow, with `zig build runtime-packages`, since a job cannot wait for a job of another workflow, and every job that builds the compiler waits for it, downloads them and names their folder in `JSN_RUNTIME_PACKAGES`, which `build.zig` (`add_runtime_images`) then uses in place of building them. A local build never sets it and builds them itself. The unit test script runs `jsn-tests` and `jsn-runtime-tests` side by side, since each test runner runs its tests one at a time, and adds their logs and results in the same order as before.

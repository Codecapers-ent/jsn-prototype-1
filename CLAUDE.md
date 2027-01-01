# CLAUDE.md

Keep `CLAUDE.md` and `AGENTS.md` in sync: update the other file in the same edit whenever either changes.

## Update this file only on request

The maintainer's rule, 31 December 2026: "the agent only updates this file when requested by the human. The agent must not update this file without a request."

Something becomes a rule in this file only when the maintainer says it is a rule, 31 December 2026: "Rules already go in claude.md." and "I have to say it's a rule. You don't decide on rules."

The maintainer's rule, 31 December 2026: "you don't come up with any rules by yourself. You don't come up with any random bullshit and tell it to the worker."

Never put the source of a rule in this file.

## Follow the maintainer's global rules

The maintainer's rule, 31 December 2026: "add a reference to it from claude.md so I know you will follow the rules from now on. Prior to commit you must check that your changes follow the rules." The rules are in the maintainer's [agent-config](https://github.com/ashleydavis/agent-config) repository.

- At the start of every task, read its [CLAUDE.md](https://github.com/ashleydavis/agent-config/blob/HEAD/home/.claude/CLAUDE.md) and the rule files it lists for that kind of work. Follow them.
- Before every commit, check the changes and the commit message against them.

## No hacks or workarounds

The maintainer's rule, 31 December 2026: "hacks and workarounds are not tolerated. You check every change before commit and reject the change if it's a hack or workaround. 'for convenience' changes are banned."

## Do only the work that is requested

The maintainer's rule, 31 December 2026: "don't do work that isn't requested."

## Estimate and time every task

The maintainer's rules, 31 December 2026: "For every task I ask you measure the duration from start to push and tell me at the end of the task. As you collect these numbers in a local file you can use them to give me time estimates for each new task." and "Any task you do comes with an estimate at the start."

- At the start of a task, give the maintainer an estimate based on the times in the file.
- At the end, add the time from start to push to the file and report it to the maintainer.
- The file is `/mnt/project-files/jsn-task-times.tsv`, kept outside the repository.

## No dynamically compiled code

jsn compiles every program ahead of time, and it must never compile or run code from a string at run time. That rules out `eval`, `Function` and `new Function` with code strings, the `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors, and any other way to turn text into code while a program runs. Each of these must stay an error: a compile error where jsn can see it, otherwise an `EvalError` when it runs. `Function()` with no arguments compiles nothing and may keep working. Don't add an interpreter, a JIT or anything else that would make these work, and leave their compatibility checks out instead of fixing them (see `docs/scope.md`). The same goes for the parts such a feature would need: the runtime holds no parser or lowering for source text, never writes machine code into memory or makes memory executable, and the executables import no function for it, such as `pthread_jit_write_protect_np` or `FlushInstructionCache`. Don't add them back, even unused.

## No FFI

FFI is banned. jsn does not support `node:ffi` or any other way for a program to load a native library and call into it: no `node:ffi` module, no `dlopen`/`dlsym`/`LoadLibrary` layer in the runtime, no native call or callback trampolines, and no dynamically linked executables to make library loading possible. Don't add any of it back, even as groundwork, and leave `node:ffi` out of the compatibility checklists (it is listed in `docs/scope.md` under "Skipped on purpose").

## No embedded JavaScript code

Embedded JavaScript code is banned. jsn's job is to convert JavaScript code to machine code, so no JavaScript or TypeScript source text may be built into the compiler, the runtime or a compiled program: no `@embedFile` of a `.js` or `.ts` file, no string literal that holds the source of a module or function for the compiler to parse, and no source text carried in a binary for later compilation. A built-in module, a global or any other part of jsn must be implemented in Zig, or compiled ahead of time to machine code that is linked in as native code. Don't add a feature as embedded JavaScript, and take out embedded JavaScript that is there, such as the built-in Node.js modules in `src/node/`, replacing each with a native implementation.

## Node.js modules are a faithful translation of Node.js's JavaScript

Every built-in Node.js module in Zig must be a faithful translation of Node.js's own JavaScript for the version jsn targets (Node.js v26.15.0, `lib/` in the Node.js repository), kept as close to the original JavaScript as possible. Translate each function from Node.js's source, keeping its branches, argument checks, conversions and defaults in the same order, with the same error classes, codes and messages, the same events, warnings and callbacks in the same order, and the same results. Don't simplify, skip, reorder or approximate behaviour, don't silently ignore an option Node.js accepts, and don't write a module from Node.js's documentation instead of its source. Where Node.js's JavaScript calls into C++ (`internalBinding`), implement what that C++ does natively, matching its behaviour. The only departures allowed are the ones the other rules here name outright, such as leaving out what Node.js deprecates or legacy features, and the ones the maintainer has accepted. Any difference from node needs the maintainer's acceptance first, with the reason. An agent never decides one on its own. Note each departure in a comment at that place and in the module's docs. This holds for new modules and for changes to existing ones, so a module that does not yet match Node.js's source is brought into line when it is next changed.

## Libraries or faithful ports, nothing written to match

The maintainer's rule, 23 December 2026: "It's ok to use zig implementations and 3rd party implementation so long as you don't vendor and modify them and that they are compatible with nodejs. Otherwise they must be faithful ports." So every piece of jsn that does what another project's code does is one of two things:

- the Zig standard library, or a third-party implementation used as it is published: fetched as a dependency in `build.zig.zon` or taken from Zig's own bundled copy, never copied into this repository and never changed, and compatible with Node.js, such as the OpenSSL release node v26 itself bundles;
- a faithful port of the original code, translated function by function and kept as close to it as possible, as the rule on Node.js modules above asks of node's JavaScript and C++.

Code written natively "to match" another implementation's behaviour, from its documentation or its output, is neither, and is not allowed. A port differs from its original only where another rule here names the difference outright or the maintainer has accepted it, with the reason, first; an agent never decides a difference on its own. Files generated from a dependency by its own build scripts, with a script here that generates them again, are not a copy of it. Where a library is used, the functions it needs from the operating system or the C library are supplied by the runtime, and each such function is either a port or a call into the runtime's platform layer.

## One self-contained binary

The maintainer's rule, 23 December 2026: "Just make sure we ship one binary that's not dependent on anything else." Every executable jsn writes is one file that runs on its own: every library jsn uses, such as OpenSSL, is compiled into the runtime library and linked statically into the executable, and the executable needs no other file at run time: no shared library, DLL or framework of jsn's or a third party's, no runtime library file beside it and no data file it must find. The only things it loads are the operating system's own interface, which the system requires: nothing on Linux, libSystem on macOS and the system DLLs (kernel32.dll and bcryptprimitives.dll) on Windows. Don't add a dependency that breaks this.

## Whatever works in node works the same in jsn

The maintainer's rule: "What ever works in node, besides banned features, must work the same in jsn." Node v26 is the reference for everything jsn runs. Where node and the ECMAScript specification, or Test262, differ, jsn does what node does, even when that fails a conformance test that node fails too; only a feature this file bans is left out. Check each behaviour against node v26 itself, not against the specification alone.

## What a fault is

A fault is existing jsn code that crashes, hangs, loses data or gives a wrong result. The test: would it still be wrong if Node.js didn't exist?

These are not faults:

- A missing feature, an ignored option or any other difference from Node.js. Those go in `compatibility.md`.
- Anything wrong in code that is to be replaced. Drop it.
- A wrong comment or assert.

If it isn't clear that something is a fault, it isn't one.

## Known faults are not tolerated

The maintainer's rule, 30 December 2026: "Known faults are not tolerated."

The maintainer's rule, 31 December 2026: "No faults need my approval. You have no excuse to leave faults unfixed."

## Failing tests first, then the smallest fix

The maintainer's rule, 31 December 2026: "The rules of fixing faults is to create the failing tests first then make the simplest/smallest change to fix."

## Whatever works in Bun's standard library works the same in jsn

The maintainer's rule, 27 December 2026: "I want 100% compatibility with bun std lib as well. Not including dynamic code, deprecated or banned features." Bun's standard library is the `Bun` global, the `bun:*` modules and what Bun adds to the global object, `process` and `import.meta`, and Bun 1.4.5, which `scripts/install-bun.sh` pins, is its reference. For a name node has too, node stays the reference, as the section above says. The other rules here hold for Bun's API as for node's: port Bun's own source faithfully or use an unmodified library, leave out what Bun's type definitions mark `@deprecated`, and leave out what this file bans, such as `bun:ffi`, `Bun.build`, `Bun.Transpiler` and `ShadowRealm`. Leave out nothing else without the maintainer's acceptance. [docs/bun.md](docs/bun.md) explains the goal, and `scripts/check-compat-bun.sh` measures it.

## Debug builds for every test

The maintainer's rules, 28 December 2026: "debug builds are the default and used for all tests", "ONLY PROD BUILDS WILL BE RELEASE. WE ARE NOWHERE NEAR DOING PROD BUILDS." and "performance tests can use ReleaseSafe". Everything is built debug: plain `zig build` builds the compiler, the runtime inside it, the C libraries the runtime uses (zlib, brotli, zstd and hdr_histogram), the runtime packer and the unit tests as debug code, and every test, check, checklist and CI job runs that build (`zig-out/bin/jsn`). The one exception is the performance tests, hello world's size test included, which time the ReleaseSafe build, `zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe`, for the compiler and the runtime and C libraries inside it alike. `ReleaseFast` is used nowhere. `-Doptimize` stays for the prod builds to come, which are the only builds that will be release builds and are not being made yet. Don't make any part of a build optimized when `-Doptimize` does not ask for it, and don't tell anyone to build with `-Doptimize` other than for the performance tests.

## No branches

The maintainer's rule, 30 December 2026: "No other branches are allowed ever." Everything goes directly on main: commit and push to main only, never create or push another branch, and never open a pull request. This replaces the rule of 28 December 2026, which allowed a branch when the maintainer asked for one.

## Don't talk about main

The maintainer's rule, 30 December 2026: "Don't talk about main again." Working on main is the only way, so it goes without saying. In a message to the maintainer, say that a change is pushed, with its hash, and never say where. The one exception is a change that failed to land or ended up anywhere else, which the maintainer has to be told.

## One clone

The maintainer's rules, 30 December 2026: "No separate copies are allowed." and "You have one local clone. All changes are committed to main." Work in one local clone of the repository, on its branch named main, and commit every change there. Don't make a second clone, a git worktree or any other copy of the repository to work in, build in or test in.

## No patch files

The maintainer's rule, 30 December 2026: "Making patch files is banned." Never make a patch file, for any reason: no `git diff` or `git format-patch` written to a file, no `.patch` or `.diff` file and no bundle or archive of changes. Unfinished work stays as uncommitted edits in the one clone, or in its git stash while CI is being fixed.

## Commit messages

Title every commit by what it changes, like "Bound the parameters of a generator or async generator at its call". Never put a batch name or number in a commit message.

## One commit and push for stacked edits

The maintainer's rule, 31 December 2026: "when multiple edits like that are stacked up you Merge them into one commit/push."

## No compiler code in a generated binary

Compiler code must never be included in a generated binary. A generated executable holds only the program's compiled code and data, the startup stub, and the runtime library for the target processor. No parser, lowering, code generation, linker, command line or other compiler code from `src/main.zig` or `src/lib/` may be built into it, and the runtime in `src/runtime/` must not import compiler code. A change that would put compiler code in a generated binary is wrong however it is reached, such as a runtime file importing a compiler file for a shared helper: move the helper into the runtime, or copy what the runtime needs there, instead.

## jsn is one self-contained file

The maintainer's rule, 27 December 2026: "No extra files are allowed. Jsn must be self contained." The jsn compiler is one file that needs no other file beside it to compile a program for any target: no runtime library file, no lib folder and no data file. A person can copy `jsn` alone into any folder, such as `~/.local/bin`, run it from any working directory, and it compiles for every target, either processor included. The compiler carries the runtime library for each processor inside itself. When it compiles a program, it links the runtime of the target processor, and only that processor's runtime, into the generated binary, which then holds the program's compiled code and that runtime, and no compiler code, as the section above states. The runtime in `src/runtime/` is still compiled on its own, apart from the compiler, and never imports compiler code. `scripts/test-self-contained-compiler.sh` checks this rule.

## Leave out what Node.js deprecates

jsn leaves out every Node.js API and behaviour that Node.js v26 deprecates, whether its deprecation is documentation-only, at run time or for applications: a module, function, property, class, option or behaviour listed in [Node.js's deprecations](https://nodejs.org/docs/latest-v26.x/api/deprecations.html) that is not end-of-life or revoked, or marked deprecated (stability 0) in node's API documentation. Don't add one, and take out one that is there, such as `node:punycode` (DEP0040), `module.parent` (DEP0144) or `require.extensions` (DEP0039). Leave such items out of the compatibility checklists too, rather than counting them as failures, and list each item left out, with its DEP code, in the "Left out because Node.js deprecates them" table in `docs/scope.md`. Examples and smoke tests must not use them, since jsn's executable would not match node there.

## Leave out legacy features

New work on jsn adds no legacy or deprecated feature of any language or platform jsn compiles: nothing that its own specification or documentation calls legacy, deprecated or kept only for old code. That covers the rest of Node.js's deprecations, which the section above lists, ECMAScript's legacy features, such as those of Annex B ("Additional ECMAScript Features for Web Browsers") that jsn does not have yet, and TypeScript's legacy and deprecated features, such as `experimentalDecorators` and `emitDecoratorMetadata`, decorators on parameters, the `module` keyword for a namespace and options TypeScript 6 deprecates. Implement the current feature that replaces one instead, such as ECMAScript's decorators. Leave such items out of the compatibility checklists rather than counting them as failures, and list each in the "Left out because they are legacy" table in `docs/scope.md`. This rule is for new work: a legacy feature jsn already has stays as it is, so don't take one out.

## Skipping tests is banned

Never skip a test to make a run pass. That rules out:

- marking a test skipped or disabling it;
- filtering failures out of a checklist or a suite;
- taking a test, a check or a hook target out of a run;
- letting a step stop running a test it ran before.

A failing test is fixed in the code it tests. A test of a feature this file bans, such as a Test262 file that calls eval directly, is a banned test, not a skipped one. The parser check lists those files as banned, only when jsn's one error is its exact "eval is not supported" refusal.

## Keep the JavaScript and TypeScript parsers in sync

jsn has two parsers: the JavaScript parser (`src/lib/parser.zig` and the `src/lib/parse-*.zig` files) and the TypeScript parser (`src/lib/ts-parser.zig` and the `src/lib/ts-parse-*.zig` files), which started as a copy of the JavaScript one. When a change to either parser also fits the other, such as a bug fix, a new JavaScript feature or a better error message, make the same change in both parsers, with their tests and docs, in the same commit, so the two stay in sync. Only changes that belong to one language alone, such as erasing TypeScript's types, go in one parser.

## Document every feature's implementation

Every feature added to jsn needs its implementation documented in `docs/`, in the same change: how it works, where the code is and what a person about to change it must know. A change to how an existing feature works updates its documentation too. [docs/how-it-works.md](docs/how-it-works.md) and [docs/runtime.md](docs/runtime.md) link to every doc that explains part of the implementation.

## No dates

Never put a date in any doc, code or file.

## Docs that describe planned features

The maintainer plans features by documenting them first, 28 December 2026: the README, the getting started guides and various docs describe features that don't exist yet, as if they worked. [docs/future-features.md](docs/future-features.md) lists every one, with the docs that describe it and where jsn stands today.

- Check that list before relying on a doc. When a doc describes something the list holds, the list is right and the feature isn't built.
- Don't take a description of a planned feature out of a doc, or "correct" it, because the feature is missing. Don't add notes to those docs that say it is missing either: the list says so.
- Don't count a planned feature as done: it gets no tick in `docs/scope.md`, no pass in a checklist and no part in the completion percentage, and every measured figure stays a measured one.
- When a feature is planned, or its commands or design change, change the list first, then the docs it names.
- The bans in this file stay in force until opting in to banned features, which that list plans, is built and the maintainer changes them. Don't prepare for it.
- When a feature is built, bring its docs into line with what was built and take it off the list, in the same commit.

## Diagrams

Diagrams in `.md` files are Mermaid diagrams, in a fenced code block marked `mermaid`, so GitHub draws them and they stay text that a diff can show.

## JavaScript conformance checklist

The JavaScript conformance checklist is Test262, the official test suite for the JavaScript language standard (ECMA-262, published by Ecma International). It runs about 45,000 tests of the language itself and counts toward the completion figure. Tests of excluded run-time code features (eval, the Function constructor and the other exclusions listed in docs/compatibility.md) are left out. Call it "JavaScript conformance" in docs, script output and messages, and mention Test262 only to say where the tests come from.

Run it locally with `zig build`, then `scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance`, with node v26 on the PATH. The script fetches the pinned Test262 commit into `/tmp/test262` when that folder is missing, has a target of 30 minutes on four CPUs the first time, and takes seconds when nothing changed, and writes the checklist to `tmp/compat-conformance/results.tsv.md` and the failures to `tmp/compat-conformance/failures.txt`. `scripts/check-conformance.md` and `docs/compatibility.md` explain it.

## Security concerns and JavaScript design flaws

A stricter mode is planned that fixes the known security and usability problems of JavaScript. Two docs collect what it should fix:

- [docs/security.md](docs/security.md) lists the features jsn keeps for compatibility that carry a security risk, such as `__proto__` and the RegExp legacy statics.
- [docs/design-flaws.md](docs/design-flaws.md) lists JavaScript's design flaws and weird behaviours, such as `==` coercion, `typeof null` and automatic semicolon insertion.

Keep both up to date: when work on jsn turns up a new security concern, design flaw or weird behaviour, add it to the right doc as you find it, with what it is, why it is a problem, where jsn implements it if it does and what the stricter mode could do about it.

## Test one file, or a handful, while working on it

When an agent focuses on one file or a handful of files, it runs only those files' unit tests, built into one test binary, instead of the full unit suite:

```sh
zig build test-file -Dtest-files=src/runtime/builtins/node-stream.test.zig,src/runtime/builtins/node-web-streams.test.zig
```

`-Dtest-file=<path>` names one file, and `-Dtest-filter=<text>` runs only the tests whose names hold the text, for one failing test. Measured on the development machine, 18 December 2026, with `-j1`: the first build of the two-file binary above took about 75 seconds and an edit to `node-stream.test.zig` and a rerun took about 44 seconds, because the test files import much of the runtime and that module is recompiled. Only the named files' own tests run, unless `-Dtest-filter` names others. The full unit suite, `zig build test`, is for verifying a batch before it is reported ready to push, not for iteration: run the focused files while fixing, then the full suite once for the batch.

## Install the build and test tools without asking

The maintainer's rule, 31 December 2026: "yes install them, the human doesn't want to have to constantly approve it." An agent installs the tools the build and the tests need whenever they are missing, without asking first: Zig, node and what-changed at the versions `mise.toml` pins, from their official sources, and what the build and the test scripts fetch themselves, such as acorn, TypeScript and the C libraries in `build.zig.zon`. The rule covers those tools and nothing else. It does not cover the git hooks, which the next section leaves off.

## Run every test before every push

The what-changed pre-commit hook in `.githooks/pre-commit` stays off until the maintainer asks for it: don't run `scripts/install-hooks.sh`, and don't set `core.hooksPath`. Where the maintainer has it on, every commit goes through it. It runs `scripts/test-everything.sh`, which runs the debug build, the unit tests and the smoke tests, each when [what-changed](docs/what-changed.md) finds that a file it watches changed since it last passed, and refuses the commit when one fails. When the maintainer asks for it, `scripts/install-hooks.sh` links it into the clone's hooks directory without changing git's configuration. Don't bypass it with `--no-verify`, and never capture a what-changed baseline by hand for a target that did not run and pass: each target's own command records its baseline when its whole suite passed (`scripts/baseline-lib.sh`), as what-changed's guide has it. When you add a test script or a folder of tests, add its paths to `what-changed.yaml` under the target that runs it, or add a target and its command in `scripts/test-everything.sh`, and keep [docs/what-changed.md](docs/what-changed.md) up to date.

The hook runs only the targets whose files changed, so before a batch is pushed, run every local test in full as well, which `scripts/test-everything.sh --force` does, and push only when all of them pass:

- `zig build`;
- the full unit suite, `scripts/test-unit.sh tmp/unit-tests`;
- the smoke tests, `scripts/test-examples.sh zig-out/bin/jsn tmp/examples`.

Those are the only tests of a local run, at the maintainer's word on 31 December 2026: "It should have only these: Unit tests, Smoke tests. Remove the others." Every other test runs in CI after every push and must pass there, and `scripts/test-everything.sh --only <target>` runs any of them by hand:

- the coverage check, which must print `PASS: Coverage` (at least 90% of `src/`), in the Linux x86_64 workflow;
- the parser check, `scripts/check-test262-parser.sh`, in the Linux x86_64 workflow, where a Test262 file that calls eval directly is a banned test, counted only when jsn's one error is its exact "eval is not supported" refusal, and any other error fails;
- the compatibility checklists, in the Linux workflows.

JavaScript conformance is left out of local runs, at Ashley's word on 30 December 2026: the hook and `scripts/test-everything.sh` skip it unless `--ci` or `--only conformance` asks for it, and it must pass in CI, whose Linux and Windows test workflows run it after every push. `scripts/check-conformance.sh` still runs it by hand.

The performance tests, and the ReleaseSafe build that only they use, are left out of local runs too, at the maintainer's word on 30 December 2026: the hook and `scripts/test-everything.sh` skip them unless `--ci` or `--only performance-tests` asks for them, and they must pass in CI, whose test workflows run them on all five platforms after every push. `scripts/test-everything.sh --only performance-tests` still runs them by hand. The collector's stress check, `scripts/check-gc-stress.sh`, runs only in CI's stress job and by hand, never in the hook.

## Don't ask to push

The maintainer's rule, 31 December 2026: "don't ask to push, if the push follows the rules, just push."

## Fix CI before the next task goes on

The maintainer's rule, 31 December 2026: "You may start your next task (same repo) while CI is running. If CI fails though you must stash the work in progress and focus on fixing CI. Only when CI is fully passing can you unstash and resume that next task."

## Don't check GitHub frequently

The maintainer's rule, 31 December 2026: "if the agent checks github frequently, the agent gets rate limited, severely limiting their ability to work."

## Never block on a CI wait

Run CI waits in the background, so they don't block work or messages. Carry on with the next work while CI runs. If there is nothing else to do, end the turn instead of sleeping, so a new message is read straight away.

## One build per push

The maintainer's rule, 30 December 2026: "No second builds ever." A local run builds jsn once, the debug build, and every test of the run uses that build: `scripts/test-everything.sh` makes it before its targets start and no target builds again. Locally, make no ReleaseSafe build and no stress build; CI's performance and stress jobs make their own. Don't add a step that builds jsn a second time, and when a bug can only be chased with another build, ask the maintainer first.

[docs/testing.md](docs/testing.md) gives each command. Never push with a test failing or not run.

Every suite has a target time, local and in the workflow, in `scripts/test-targets.tsv`, and fails with an error when it runs past it (the maintainer's rule, 28 December 2026). A suite that gets slower is fixed where it got slower, not given a higher target; [docs/testing.md](docs/testing.md#target-times) lists the targets.

## Handover

[docs/HANDOVER.md](docs/HANDOVER.md) tells the next agent where the work stands, the rules for each batch of checklist items, how to set up a clone and the next items to do. Update it in the same commit as every batch.

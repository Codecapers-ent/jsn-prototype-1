# How the compatibility checks measure compatibility

jsn's goal is to run every program exactly as node v26.15.0 runs it, and to give Bun's standard library as Bun 1.4.5 gives it, except for the features that need code made while a program runs, which jsn bans. Six compatibility checklists measure how close jsn comes to that goal, and the project's completion is the share of their checks that jsn passes. This doc explains how each checklist works, why a pass can be trusted, what a completion of 100% guarantees and what it leaves to the other tests. [testing.md](testing.md) lists every kind of test, and each script's `.md` file in `scripts/` gives its arguments.

## Node is the reference, and Bun for its own API

Every check runs the same program twice: under node v26, and as the executable jsn compiles from it. jsn passes when its executable does what node did. The Bun checklist does the same with Bun in node's place, since node has none of the names it checks. Nothing a check compares against is written by hand: node's output is the expected output, produced afresh on every run, and the lists of checks come from published sources that jsn does not control.

| Checklist | Script | Where its checks come from | What a check compares |
| --- | --- | --- | --- |
| ECMAScript | [check-compat-esm.sh](../scripts/check-compat-esm.md) | Every test of the [ECMAScript compatibility table](https://github.com/compat-table/compat-table) from ES5 to ES2025, at a pinned commit, and the ES module checks in [compat/esm](../compat/esm). | A table test passes when it returns `true` and the program ends with exit code 0 or node's exit code. A module check passes when the standard output and exit code are node's. |
| JavaScript standard library | [check-compat-stdlib.sh](../scripts/check-compat-stdlib.md) | Every built-in object, constructor, function, method and property that [MDN's browser compatibility data](https://github.com/mdn/browser-compat-data) lists as standard, `Intl` included, at a pinned version checked by its SHA-256. | How the member is defined: a function's name and length, an accessor's getter and setter, a value's type, and the writable, enumerable and configurable attributes, read from the property descriptor, the same as node's. |
| Node.js | [check-compat-node.sh](../scripts/check-compat-node.md) | Every module, class, method and property that node's own API documentation, the `all.json` of the node on the PATH, names, and the behaviour checks in [compat/node](../compat/node). | A documented name passes when it has node's type, or is on the class's prototype as in node, and is not a stub. A behaviour check passes when the standard output and exit code are node's. |
| Bun standard library | [check-compat-bun.sh](../scripts/check-compat-bun.md) | Every function, constant, class and member that Bun's own type definitions, the `bun-types` package at a pinned version, declare and that node does not have, and the behaviour checks in [compat/bun](../compat/bun). [bun.md](bun.md) explains the list. | A name passes when it has Bun's type, or is on the instance or prototype as in Bun, and is not a stub. A behaviour check passes when the standard output and exit code are Bun's. |
| JavaScript conformance | [check-conformance.sh](../scripts/check-conformance.md) | The tests of the JavaScript language standard, ECMA-262, from [Test262](https://github.com/tc39/test262), its official test suite: every test under `test/language` and `test/built-ins`, at a pinned commit, about 45,000 tests of what the syntax and every built-in do, case by case. | jsn compiles the test with the Test262 harness and runs it, and node runs the same file. A test passes when it ends with exit code 0 (and prints `Test262:AsyncTestComplete` when it is asynchronous), throws the error a negative test names, or, for a test that must not parse, is rejected by jsn's compiler. |
| TypeScript | [check-compat-typescript.sh](../scripts/check-compat-typescript.md) | The checks in [compat/typescript](../compat/typescript), one folder per chapter of the TypeScript Handbook, and every single-file conformance test of TypeScript 6.0.3 in which the compiler finds no syntax or grammar error. | TypeScript's compiler makes the JavaScript node runs. jsn compiles the TypeScript itself and passes when the standard output and exit code are node's, also when the program throws. |

[write-compat-completion.sh](../scripts/write-compat-completion.md) adds the six checklists up. The completion is the number of counted checks jsn passes divided by the number of counted checks, and each checklist shows its own share beside it. jsn can pass a check on one platform and fail it on another, so a completion is always for one platform, which its heading names, such as `Project completion on x86_64-linux`. The checklists ran on every platform from 29 December 2026 until, the same day, they were turned off on Windows and the Macs, which did not fit them in their time limits; for now they run, and the completion is worked out, on Linux only, and they are to come back on the other platforms ([test-compiler.md](workflows/test-compiler.md)). [check-completion.sh](../scripts/check-completion.md) builds jsn, runs the six checklists and prints the completion, all with one command.

A seventh checklist is to be built, a goal the maintainer set on 28 December 2026: the top npm packages, which [remaining-work.md](remaining-work.md#top-npm-packages) names. It will run a real program that uses each package under node and compiled by jsn, pass when the two do the same, and count toward the completion. It isn't built yet, so the completion leaves it out.

```mermaid
flowchart LR
    sources["Published sources:<br/>compatibility table, MDN data,<br/>node's API docs, Bun's types,<br/>Test262, TypeScript tests, compat/ checks"] --> programs["One program per check"]
    programs --> node["node v26 runs it,<br/>or Bun for its own API"]
    programs --> jsn["jsn compiles it,<br/>the executable runs"]
    node --> compare{"Same result?"}
    jsn --> compare
    compare --> checklist["Checklist on the run page"]
    checklist --> completion["Completion: counted checks passed<br/>over counted checks"]
```

## What is counted

A check is counted unless one of three rules takes it out. Each rule is written into its script, and each script says in its checklist how many checks the rule took out, so nothing leaves the count without showing.

- **Banned features.** jsn compiles every program ahead of time and never makes code while a program runs, as [CLAUDE.md](../CLAUDE.md) requires. The checks of the features that need such code are taken out of the checklists and listed by feature in the "Features removed from the checklists" table of the completion: `eval` and the `Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors, `node:vm`, `node:repl`, `WebAssembly`, `node:wasi`, `module.stripTypeScriptTypes`, and a function's source text from `Function.prototype.toString`, along with `node:ffi`, which CLAUDE.md bans because it loads native libraries and calls into them. For Bun they are `bun:ffi`, `Database.setCustomSQLite` and `Database.prototype.loadExtension`, `Bun.build`, `Bun.Transpiler` and `ShadowRealm`. [scope.md](scope.md#skipped-on-purpose) explains each.
- **Deprecated and legacy features.** jsn leaves out what node v26 deprecates and what a language or platform calls legacy, as CLAUDE.md requires, so the Node.js checklist leaves out every name the documentation marks deprecated (stability 0) or that node's list of deprecations names, the Bun checklist leaves out what Bun's type definitions mark `@deprecated`, and the TypeScript checklist leaves out the conformance tests that turn on the experimental decorators. [scope.md](scope.md#left-out-because-nodejs-deprecates-them) lists each item with its DEP code or its reason.
- **Names two checklists would count.** Bun gives most of node's globals and modules too. Node runs the Bun checklist's programs as well, and a name node gives is left out there, since node's names count in the other checklists. [bun.md](bun.md#what-node-has-too) explains it, and `shared.txt` in the result directory lists the names.
- **Checks node fails itself.** A check that node v26 cannot pass is no measure of jsn. A compatibility table test that node fails, such as one that needs non-strict mode, which no ES module has, and a TypeScript program node cannot load, because its JavaScript does not parse or link, are listed with the note "node v26 fails this too" and not counted. A TypeScript program that node loads and that then throws is not such a check: jsn must throw too.

The JavaScript conformance checklist leaves out two kinds of test, and lists each test it leaves out, with the reason, in `skipped.txt`, and the counts in its checklist:

- **Code made at run time.** Every test under `built-ins/eval` and `language/eval-code`; every test whose source calls `eval` directly or calls `Function`, `AsyncFunction`, `GeneratorFunction` or `AsyncGeneratorFunction`, by name, as the constructor of a function it writes, or in a fixture module it imports; and every test that jsn fails with an `EvalError` and whose source names `eval` or a Function constructor, which reached one in a way the listing cannot see, such as `(0, eval)(...)`; and every test jsn fails with its `EvalError` for an `import()` of a module it did not compile, since compiling that module would need code made at run time. jsn gives an `EvalError` there, as CLAUDE.md requires.
- **Legacy features.** The Test262 feature `caller`, and the tests that expect a legacy octal number or escape to work, which [scope.md](scope.md#left-out-because-they-are-legacy) lists.
- **Host hooks a compiled program cannot provide.** The tests whose `features` need a second realm (`cross-realm`), `IsHTMLDDA` or a garbage collector the test can call (`host-gc-required`), and the tests that use `$262.createRealm`, `$262.evalScript`, `$262.agent`, `$262.gc` or `$262.AbstractModuleSource`. These are hooks of a Test262 host, not part of the language, and node gives none of them to a program either.

Every other test runs, including the tests of features node v26 does not ship, such as decorators or `ShadowRealm`, which node fails and so are not counted, the tests that must fail to parse, and the tests that run only as a script (`noStrict` and `raw`), which run as CommonJS files in non-strict mode. `test/annexB`, the legacy features for web browsers that CLAUDE.md leaves out, and `test/intl402` are not run. A test that is not a module runs as a module, so in strict mode, inside a function called with `globalThis` as `this`, so its top-level declarations do not become properties of the global object; node runs the same file, so a test that needs them fails in node too and is not counted.

A few kinds of input are not checks at all and are never listed: a documented Node.js name that node itself does not give an ES module, such as `require` or `__dirname`; a name in Bun's definitions that Bun does not give a running program, such as `import.meta.hot`; a standard library member node v26 does not have, such as one of a proposal node does not ship; a TypeScript conformance test that is plain JavaScript, more than one file, about JavaScript files, helpers or output files, or calls `Math.random`, whose output differs from run to run. Each checklist's description gives how many it left out of each kind.

### Running the JavaScript conformance checklist locally

With node v26 on the PATH:

```sh
zig build
scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance
```

The script fetches the Test262 commit it pins into `/tmp/test262` when that folder is missing (`TEST262_DIRECTORY` names another folder), runs every test under jsn and under node, as many at once as there are CPUs, and prints the counts of each folder. The first run takes about 25 minutes on four CPUs; results are cached in `tmp/compat-conformance/cache`, so a second run with the same build takes seconds. `tmp/compat-conformance/results.tsv.md` is the checklist, `failures.txt` lists each failure with its reason, grouped by folder, and `skipped.txt` each test left out with the reason. Directories under `test/`, such as `built-ins/Array`, after the result directory run only those tests. [check-conformance.md](../scripts/check-conformance.md) gives every argument and variable. The other checklists run the same way, each with its own script, as [testing.md](testing.md#compatibility-checks) shows.

## Differences no check covers

[compatibility.md](../compatibility.md) lists differences from node and TypeScript that were found by reading jsn's docs and source, one unticked box for each. No program checks them and they are not part of the completion.

## Why a pass can be trusted

A check is only worth counting if it fails whenever jsn differs from node in what the check covers. These rules keep a check from passing for the wrong reason.

- **The program is compiled.** Every check compiles its program with jsn and runs the executable. jsn holds no interpreter, no parser at run time and no embedded JavaScript, as CLAUDE.md requires, so a pass always comes from code jsn compiled ahead of time and from the runtime's native code, never from source text carried into the executable or run by another engine.
- **Exit codes count.** A compatibility table test passes only when its program also ends with exit code 0 or node's exit code, so a program that prints `PASS` and then crashes fails. An ES module check, a Node.js behaviour check and a TypeScript check compare the exit code beside the standard output.
- **Stubs fail.** A function jsn gives with node's name and length but that throws `ERR_NOT_IMPLEMENTED` whenever it is called would pass a check of its type. The Node.js checklist therefore runs a stub probe in jsn: it calls every documented function with no arguments, and constructs it with none, and fails each one that throws `ERR_NOT_IMPLEMENTED` or gives a promise that rejects with it. A function that works throws an argument error or returns, whatever its arguments, so the probe tells the two apart. [check-compat-node.md](../scripts/check-compat-node.md) explains the probe, which the Bun checklist runs too.
- **Members are found where node puts them.** A documented member of a class, such as `hash.digest` in `crypto.Hash`, is looked up on the class's prototype, also when the module exports a function of the same name, such as `crypto.hash`, so no documented member drops out of the list by being looked up in the wrong place.
- **Silent tests are observed.** Most TypeScript conformance tests print nothing, so the check appends code, to the TypeScript and to node's JavaScript alike, that prints the value of each top-level variable, function and class once the test has run, and compares that too.
- **Type errors are no excuse.** A TypeScript conformance test whose only errors are type errors still has JavaScript that node runs, and jsn erases types without checking them, as node does. Such a test is a check like any other. Only a syntax or grammar error takes a test out, since it makes the program one that is not TypeScript, which jsn may reject as it rejects a JavaScript program that does not parse.
- **Nothing is skipped quietly.** A program that does not compile, does not finish within `COMPAT_TIMEOUT` seconds or stops early fails every check it did not print. A check that cannot run at all, such as when node is missing, makes its script end with code 1, so a checklist is never written from a partial run.

## What 100% guarantees

When every counted check passes, these hold for node v26.15.0 and, for its own API, Bun 1.4.5, with the banned, deprecated and legacy features left out:

- **ECMAScript.** Every test of the compatibility table from ES5 to ES2025 gives node's answer in a compiled program, and every ES module behaviour in `compat/esm`, such as live bindings, cycles, evaluation order and top-level `await`, prints what node prints.
- **The standard library.** Every standard built-in member that node has is in jsn, defined exactly as node defines it: the same kind of property, the same name and length, the same attributes.
- **Node.js.** Every module, class, method and property in node's API documentation that an ES module can reach is in jsn with node's type, none of them is a stub, and every behaviour check in `compat/node` prints what node prints.
- **Bun.** Every name Bun's type definitions declare that a program can reach under Bun 1.4.5 and not under node is in jsn with Bun's type, none of them is a stub, and every behaviour check in `compat/bun` prints what Bun prints.
- **JavaScript conformance.** Every test of the JavaScript language standard under Test262's `test/language` and `test/built-ins` that node v26 passes, apart from the tests of code made at run time and of host hooks, passes in a compiled program: the syntax, the early errors and what every built-in does, case by case.
- **TypeScript.** Every Handbook check and every single-file conformance test without a syntax or grammar error runs as the JavaScript TypeScript's compiler makes from it runs in node, with the same output, the same exit code and the same top-level values.

A check of the standard library looks at how a member is defined, not at what it does; what each built-in does is the JavaScript conformance checklist's part. A check of a Node.js name looks at its type and whether it is a stub, not at every result it gives. The behaviour behind those names is checked by the behaviour checks and by the tests beside the checklists:

| Test | What it checks |
| --- | --- |
| [check-test262-parser.sh](../scripts/check-test262-parser.md) | The parser, against Test262's syntax tests and acorn's trees. |
| The smoke tests | Every example in `examples/`, run under node and compiled with jsn, with the same standard output, standard error, order of lines and exit code, on every platform. |
| The behaviour checks in `compat/node` | What a Node.js module does: files, streams, sockets, HTTP, processes, workers, timers and more, against node's output. |
| The unit tests | Every function in `src/`, with every allocation failing in turn. |

So the completion measures the reach of jsn's compatibility, the surface every program sees, and each part of a module's behaviour is guaranteed by a behaviour check, an example or a JavaScript conformance test that covers it. A Node.js behaviour that matters to programs gets a behaviour check in `compat/node`, as [compat/README.md](../compat/README.md) explains, and the checklist counts it from then on.

## Where the code is

| File | What it holds |
| --- | --- |
| [scripts/compat-lib.sh](../scripts/compat-lib.md) | The steps every checklist shares: running each program under node and jsn in parallel, the four ways of comparing (`marker`, `compare`, `transpiled` and `typeof`), the stub probe, and writing the checklist. |
| `scripts/check-compat-*.sh` | One script per checklist, which lists its checks from its source, writes a program for each and runs them through compat-lib.sh. |
| [scripts/check-conformance.sh](../scripts/check-conformance.md) | The JavaScript conformance checklist, which runs each Test262 test under jsn and node itself and writes its results in the same columns as the others. |
| [scripts/write-compat-completion.sh](../scripts/write-compat-completion.md) | The completion, from the six results files. |
| [scripts/check-completion.sh](../scripts/check-completion.md) | The one command that builds jsn, runs the six checklists and prints the completion, for a local run. |
| `compat/` | The checks written for jsn: ES modules, Node.js and Bun behaviours and TypeScript Handbook chapters. |
| [The test workflows](workflows/test-compiler.md) | Run the six checklists and the completion on Linux, and conformance on Windows too, and show them on each platform's run page; the rest is off on Windows and the Macs for now. |

A change to how a checklist decides that a check passes, or to what it leaves out, belongs in this doc, in the script's `.md` file and, for what is left out, in [scope.md](scope.md#left-out-of-the-compatibility-checklists).

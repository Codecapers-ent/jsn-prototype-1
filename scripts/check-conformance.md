# check-conformance.sh

Runs the JavaScript conformance checklist, by hand or in CI: the pre-commit hook and local runs of [test-everything.sh](test-everything.md) leave it out, at the maintainer's word on 30 December 2026, and the Linux and Windows test workflows run it after every push, where it must pass. It runs the tests of the JavaScript language standard, ECMA-262, from [Test262](https://github.com/tc39/test262), its official test suite, the `test/language` and `test/built-ins` folders. Each test runs through jsn and through node v26, the reference, and the checklist counts toward the project's completion, as [compatibility.md](../docs/compatibility.md) explains. The parser has its own local check, [check-test262-parser.sh](check-test262-parser.md).

```sh
zig build
scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance
scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance built-ins/Array language/statements/for-of
CONFORMANCE_SHARD=2/8 scripts/check-conformance.sh zig-out/bin/jsn tmp/conformance-share-2
scripts/check-conformance.sh --merge tmp/compat-conformance tmp/conformance-share-1 tmp/conformance-share-2
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and its `cache` folder is kept between runs. |
| `<directory>...` | No | Paths under Test262's `test/`, such as `built-ins/JSON`, that limit the run to the tests in them. The default is `language` and `built-ins`. |

| Variable | Default | What it does |
| --- | --- | --- |
| `TEST262_DIRECTORY` | `/tmp/test262` | The clone of Test262. When the folder does not exist, the script fetches the commit it pins (`test262_commit` in the script) into it, so a local run and CI run the same tests. A clone at another commit is used as it is, with a note that the counts may differ. |
| `TEST262_TIMEOUT` | `10` | The seconds each compile and each run of a test may take. A test that takes longer fails. |
| `TEST262_KEEP_MODULES` | `0` | `1` keeps the file written for each test in `<result-directory>/modules`, named as in `jobs.tsv`, so a failing test can be run again. |
| `PARALLEL_COUNT` | the CPUs | How many tests run at once. |
| `CONFORMANCE_SHARD` | unset | `<i>/<n>` runs only the i-th of n equal shares of the tests: every n-th line of `jobs.tsv`, from the i-th on, so n runs, one for each share, run every test once between them. A share writes its own `results.tsv` and checklist, but adds nothing to the run summary. |

`--merge <result-directory> <shard-directory>...`, in place of the compiler, runs no test. A share's run writes its share, such as `3/16`, to `share.txt` in its result directory, and the merge fails unless it has every share of one split once, since a missing share would leave its tests out of the count; on 29 December 2026 the Windows merge read 8 of 16 shares and counted 22,067 of 45,133 tests without a word. It reads each share's `runs.tsv`, `skipped.txt`, `jobs.tsv` and `test262-commit.txt`, puts their runs together, keeps each line the shares' `skipped.txt` files share once (each lists every test the listing left out), and writes the results, the failures and the checklist from them, with the checklist added to the run summary. Every table is sorted, so the merge writes the same files as one run of every test; it fails when a share's file is missing, since its count would be short. CI runs the checklist as eight shares on eight machines at once, then merges them, as [the Linux and Windows test workflows](../docs/workflows/test-compiler.md) describes. Each run writes the short Test262 commit it ran to `test262-commit.txt`, which the checklist names.

It needs `node` v26 on the PATH, which lists the tests, writes the files and runs every test as the reference, `timeout`, and `git` to fetch Test262.

For each test it writes one file: a `print` function and a `$262` object, the harness files `assert.js` and `sta.js`, `doneprintHandle.js` for an `async` test, the files the test's `includes:` lists, then the test. `$262` has `global` and `detachArrayBuffer`, which detaches the buffer by calling `ArrayBuffer.prototype.transfer` on it. The file goes in a folder of its own with a `package.json` of `"type": "module"`, so node runs a `.js` file as a module, as jsn does. jsn compiles it with `<compiler> <file> <program>` and runs the program; node runs the file. Each result is classified the same way:

- A test passes when the program exits with code 0. An `async` test must also print `Test262:AsyncTestComplete`.
- A test with `negative:` and `phase: parse` passes in jsn when the compiler rejects it, and in node when node fails to load it with the named error, before printing anything.
- A test with `negative:` and `phase: runtime` passes when the program fails and its error output names the expected error type. With `phase: resolution` it also passes when the compiler rejects the module.

How a test runs depends on its flags:

- A test flagged `module` runs as a module, from a copy of its folder, so the files it imports are beside it.
- A test flagged `noStrict` runs as a CommonJS file, `test.cjs`, which is non-strict code, as a script is. A test flagged `raw` does too, with no harness and nothing added.
- Any other test runs as a module, so in strict mode. Test262 runs such a test in both modes; the checklist runs it in strict mode only.
- A test that is not a module, and that must not fail to parse, runs inside a function called with `globalThis` as `this`, so its top-level `this` is the global object, as a script's is. Its top-level declarations then stay inside that function instead of becoming properties of the global object, so a test that needs them fails in node too and is not counted.
- That function is called with `globalThis` as `this`, and the shim's `$262` holds `global: globalThis`, only for a test that may reach the global object through them: a test whose source, harness files or `_FIXTURE` files beside it name `globalThis` or `$262` anywhere, comments included, or whose wrapped code reads `this` outside every function of its own (one in a class field or static block counts), or that acorn cannot parse. Every other test runs inside a function called with no `this` and gets a `$262` without `global`, which it cannot tell apart, since it never reads either. A program that names `globalThis` keeps the whole runtime, every Node.js global module included, so each compile takes several times longer and writes an 11 MB executable; without it a test keeps only what it uses. About 1,000 of the 46,331 tests keep the wrapper, and the tests that name `globalThis` themselves still run with the whole runtime. A full run of every test both ways gave the same result line for each, for jsn and for node, before the change went in. The listing installs acorn into `tmp/node-tools` with `scripts/install-acorn.sh` when it isn't there.

A test node fails itself is listed but not counted, as in the other checklists, so the tests of a feature node v26 does not ship, such as `decorators`, `ShadowRealm` or `Math.sumPrecise`, count for nothing either way. Left out, each with its reason in `skipped.txt`:

- tests of code made at run time, which jsn bans: every test under `built-ins/eval` and `language/eval-code`; any test whose source calls `eval` directly (`eval(` not after `.` or a name character); any test that calls a `Function` constructor (`Function`, `AsyncFunction`, `GeneratorFunction` or `AsyncGeneratorFunction`, as `Function(`, `Function.call(` or `Function.apply(` not after `.` or a name character), or names one as the constructor of a function it writes and calls it (`var Generator = function*(){}.constructor;` and then `Generator(`), or calls each element of a list that holds `Function` it loops over (`for (const ctor of [Function, ...]) ctor(`), or imports a `_FIXTURE` module that calls one, or calls the harness's `getWellKnownIntrinsicObject`, which finds each intrinsic with `new Function`; any test jsn fails with an `EvalError` whose source names `eval` or a Function constructor, which reached one in a way the listing cannot see, such as `(0, eval)(...)`; and any test jsn fails with its `EvalError` "jsn cannot load a module at run time that it did not compile", which an `import()` of a computed specifier gives for a module no literal import brought into the program, as [front-end.md](../docs/front-end.md) explains;
- tests of legacy features, which jsn leaves out as [scope.md](../docs/scope.md#left-out-because-they-are-legacy) lists: the Test262 feature `caller`, V8's `Function.prototype.caller` and `arguments.caller`, and the tests of a legacy octal number or escape (a `legacy-octal`, `legacy-non-octal` or `non-octal-decimal` file) that expect it to work, not the negative tests that expect strict mode code to refuse it;
- tests that need a host hook a compiled program cannot provide: the features `cross-realm`, `IsHTMLDDA` and `host-gc-required`, and the `$262` hooks `createRealm`, `evalScript`, `agent`, `IsHTMLDDA`, `gc` and `AbstractModuleSource`.

Until December 2026 the check ran jsn alone, did not count toward the completion, and also skipped the tests that must fail to parse, the `noStrict` and `raw` tests and the tests of features past ECMAScript 2025 that jsn did not ship. Node now decides which of those count.

The harness file `fnGlobalObject.js` finds the global object with `Function("return this;")()`, so the check gives tests that include it `globalThis` in its place, which is the same object. The harness file `resizableArrayBufferUtils.js` makes its subclasses `MyUint8Array`, `MyFloat32Array` and `MyBigInt64Array` with `new Function`, inside a `try` that leaves them undefined when that throws, so its list of constructors held `undefined` and about 170 Array and TypedArray tests failed for that alone until December 2026. The check writes the three classes out in its place.

One known difference from a Test262 host remains: `wellKnownIntrinsicObjects.js` looks each intrinsic up with `new Function`, so every lookup gives undefined; it is included by 75 tests.

Each test becomes its own program, so it runs the tests in parallel with `xargs -P`, as many at once as there are CPUs. While the tests run, it prints how many have run each minute, so a run that a time limit cuts off shows how far it got. Every ten minutes and when they end, it prints where their time went, summed over the tests that ran: compiling with jsn, running the programs, node, and the script itself, read from bash's own clock (`EPOCHREALTIME`, bash 5 and later) into `timings.txt` in the result directory. On four processors on Linux on 29 December 2026, a share of 1,448 tests spent 95 s compiling, 31 s running the programs, 56 s in node and 23 s in the script. It caches each side's result in `<result-directory>/cache`: jsn's in a file named for the hash of the test's file and the files beside it (every file of a module test's folder, a script test's fixtures) and the hash of the compiler binary, which holds the runtime images, and node's in one named for the same test hash and node's version. A script test's fixtures are found with the shell's glob and every hash is one `sha1sum`, so a test whose results are cached starts three processes. A test that runs starts about twenty: jsn and node run one after the other in one working folder, made once, the run's commands run in that folder without a subshell, and the first lines of their output are read by the shell itself, not with `head`, `grep`, `tr` or `cut`. Each of those processes takes far longer to start on Windows, where with about forty a test every one of eight shares of the tests ran past its target time on 29 December 2026. A share of 2,896 tests gave the same results either way, and took 104 s on four processors on Linux, against 131 s before. A second run with the same build takes seconds, and a new compiler or runtime reruns jsn's side only. As it starts, it removes the results of every other compiler and node, which it never reads again, and any result left empty or unfinished: each compiler's results are about 46,000 small files, and over a day of commits they filled the disk during a run, which then wrote empty results that a later run would have read as failures.

It prints jsn's passes and failures among the counted tests, the tests node fails and the tests left out, for each folder under `language` and `built-ins`, such as `built-ins/Array`, with the total and the run time. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each test run, in the columns of the other checklists: a number for the folder, a number for the test, jsn's `PASS` or `FAIL`, node's `REF` (passed) or `FAIL`, the folder, the test's path under `test/`, then jsn's reason for a failure and node's. [write-compat-completion.sh](write-compat-completion.md) counts it. |
| `results.tsv.md` | The checklist, headed "JavaScript conformance": the counts, what runs and what is left out, and a table of the folders. It lists folders rather than tests, since tens of thousands of lines would not fit in a run summary. It is appended to `$GITHUB_STEP_SUMMARY` when that is set. |
| `failures.txt` | The counted failures grouped by the folder that holds them, with the reason of each. |
| `skipped.txt` | One line for each test left out, with the reason. |
| `directories.txt` | The counts of each folder. |
| `jobs.tsv` | The tests run, with the expected result and kind of each. |

Like the other compatibility checks, it exits with code 0 once the checklist is written, whatever the tests gave, and with code 1 only when it cannot run, such as when node is missing.

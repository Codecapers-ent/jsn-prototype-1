# check-test262.sh

Runs the run-time tests of [Test262](https://github.com/tc39/test262), the `test/language` and `test/built-ins` folders, through jsn and writes the results to a directory. It is for local runs, to measure how much of ECMAScript 2025, and of the later features that node v26 ships, the compiled programs get right. The parser has its own check, [check-test262-parser.sh](check-test262-parser.md).

```sh
git clone --depth 1 https://github.com/tc39/test262 /tmp/test262
zig build install
scripts/check-test262.sh zig-out/bin/jsn tmp/test262-runtime built-ins/Array language/statements/for-of
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and its `cache` folder is kept between runs. |
| `<directory>...` | No | Paths under Test262's `test/`, such as `built-ins/JSON`, that limit the run to the tests in them. The default is `language` and `built-ins`. |

| Variable | Default | What it does |
| --- | --- | --- |
| `TEST262_DIRECTORY` | `/tmp/test262` | The clone of Test262. |
| `TEST262_TIMEOUT` | `10` | The seconds each compile and each run of a test may take. A test that takes longer fails. |
| `TEST262_KEEP_MODULES` | `0` | `1` keeps the module written for each test in `<result-directory>/modules`, named as in `jobs.tsv`, so a failing test can be run again or run with node. |

For each test it writes one module: a `print` function and a `$262` object, the harness files `assert.js` and `sta.js`, `doneprintHandle.js` for an `async` test, the files the test's `includes:` lists, then the test. `$262` has `global` and `detachArrayBuffer`, which detaches the buffer by calling `ArrayBuffer.prototype.transfer` on it. It compiles the module with `<compiler> <module> <program>`, runs the program and classifies the result:

- A test passes when the program exits with code 0. An `async` test must also print `Test262:AsyncTestComplete`.
- A test with `negative:` and `phase: runtime` passes when the program fails and its error output names the expected error type. With `phase: resolution` it also passes when the compiler rejects the module.
- A test with `flags: [module]` is compiled from a copy of its folder, so the files it imports are beside it.

Every test runs as a module, so in strict mode. It skips:

- tests with `negative: phase: parse`, which the parser check covers;
- tests whose flags hold `noStrict` or `raw`, which run only as scripts, or `CanBlockIsFalse`;
- tests whose `features:` come after ECMAScript 2025 and that jsn does not ship (such as `decorators`, `ShadowRealm`, `Math.sumPrecise`, `joint-iteration`, `immutable-arraybuffer`, `await-dictionary`, `iterator-chunking`, `iterator-includes`, `Iterator.prototype.join`, `error-stack-accessor` and `regexp-buffer-boundaries`, none of which node v26 ships either) or need a second realm or host hooks (`cross-realm`, `IsHTMLDDA`, `host-gc-required`). A later feature that node v26 ships, and that the [standard library check](check-compat-stdlib.md) therefore counts, runs: `Temporal`, `explicit-resource-management`, `upsert`, `Error.isError`, `uint8array-base64`, `RegExp.escape`, `Array.fromAsync`, `iterator-sequencing`, `json-parse-with-source`, `Atomics.pause` and `Intl.Locale-info`. Until December 2026 these were skipped too, so the 4,636 Temporal tests never ran although the standard library check counted every Temporal member;
- tests whose source or harness files use a `$262` hook the module does not provide: `createRealm`, `evalScript`, `agent`, `IsHTMLDDA`, `gc` and `AbstractModuleSource`.
- tests of `eval`, which jsn does not support: every test under `built-ins/eval` and `language/eval-code`, and any other test whose source calls `eval` directly (`eval(` not after `.` or a name character), because a direct eval is a compile error in jsn. A test that reaches the global `eval` indirectly still runs, and fails if it needs `eval` to work, since the function throws an `EvalError`.
- tests that call a `Function` constructor (`Function`, `AsyncFunction`, `GeneratorFunction` or `AsyncGeneratorFunction`, as `Function(` not after `.` or a name character), which jsn does not support because they compile source text at run time. They throw an `EvalError` in jsn.

The harness file `fnGlobalObject.js` finds the global object with `Function("return this;")()`, so the check gives tests that include it `globalThis` in its place, which is the same object. The harness file `resizableArrayBufferUtils.js` makes its subclasses `MyUint8Array`, `MyFloat32Array` and `MyBigInt64Array` with `new Function`, inside a `try` that leaves them undefined when that throws, so its list of constructors held `undefined` and about 170 Array and TypedArray tests failed for that alone until December 2026. The check writes the three classes out in its place.

Every test is compiled as a module, whose top-level `this` is `undefined`, where a script test expects the global object, as `built-ins/Infinity/prop-desc.js` does. So the check runs a script test's harness files and source inside a function that it calls with `globalThis` as `this`; a test flagged `module` runs as it is. Top-level declarations then stay inside that function instead of becoming properties of the global object. One known difference from a Test262 host remains: `wellKnownIntrinsicObjects.js` looks each intrinsic up with `new Function`, so every lookup gives undefined; it is included by 75 tests.

Each test becomes its own program, so it runs the tests in parallel with `xargs -P`, as many at once as there are CPUs. It caches each result in `<result-directory>/cache` under a hash of the module, the files beside a module test, the compiler binary and the runtime library files in the `lib` folder beside the compiler's folder, so a second run with the same build takes seconds, and a new compiler or runtime reruns everything. Before December 2026 the runtime library files were not in the hash, so a change to the runtime alone gave the old results.

It prints the passed, failed and skipped counts of each folder under `language` and `built-ins`, such as `built-ins/Array`, with the total and the run time. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each test run: `PASS` or `FAIL`, the path and, for a failure, the reason, separated by tabs. |
| `failures.txt` | The failures grouped by the folder that holds them, with the reason of each. |
| `skipped.txt` | One line for each test left out, with the reason. |
| `jobs.tsv` | The tests run, with the expected result of each. |

It exits with code 0 and prints `PASS` when every test run gave the expected result, and exits with code 1 and prints `FAIL` with the number of failed tests otherwise. It needs `node`, which lists the tests and writes the modules, and `timeout`.

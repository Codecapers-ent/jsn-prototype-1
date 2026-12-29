# check-compat-esm.sh

Checks how much of ECMAScript, ES5 to ES2025 run as ES modules, jsn gives, and writes the result as a collapsible checklist. It is not a smoke test: most programs in the world use features beyond jsn's [scope](../docs/scope.md), so many checks are expected to fail, and a failed check never fails the script. Each Linux [test workflow](../docs/workflows/test-compiler.md) runs it, in the Compatibility job on Linux, and only there while it is off on Windows and the Macs for now ([test-compiler.md](../docs/workflows/test-compiler.md)), and shows the checklist on the run page.

```sh
zig build
scripts/install-acorn.sh
scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and the clone of the compatibility table in it is kept between runs. |

| Variable | Default | What it does |
| --- | --- | --- |
| `COMPAT_TABLE_COMMIT` | `0ad4479cc670fd98937044dc9273282d9ae94cfb` | The commit of the compatibility table to take the tests from. A newer commit can add or change tests, so it is pinned. |
| `COMPAT_TIMEOUT` | `10` | The seconds each compile and each run may take. A program that takes longer fails. |

The checks come from two places:

- **The ECMAScript compatibility table**, [compat-table/compat-table](https://github.com/compat-table/compat-table), the tests behind the kangax ES5, ES6 and ES2016+ tables. It takes every test of `data-es5.js`, `data-es6.js` and `data-es2016plus.js` up to the 2025 features, with the table's own categories, such as `ES2015 syntax` or `ES2022 features`. It fetches the table at `COMPAT_TABLE_COMMIT` into `<result-directory>/compat-table` and reads the data files with acorn, without running them. Each test becomes one program: the table's harness (`global`, `__createIterableObject` and `asyncTestPassed`), then the test's code in a function. The program prints `PASS` when the function returns `true` or the test calls `asyncTestPassed`. The ES6 %TypedArray% and Math methods, which the table builds with code, are built here the same way. A test that runs source text is left out, because jsn bans `eval` and the `Function` constructors ([scope](../docs/scope.md)): one that calls `eval`, calls or constructs `Function` with arguments, constructs a subclass of `Function`, calls the `constructor` of a function expression with arguments (`AsyncFunction` and the generator function constructors), or gives `Function` to `Reflect.construct`. acorn reads each test's code to tell. `Function()` with no arguments runs no source text, so a test that only uses it stays in.
- **The ES module checks** in [compat/esm](../compat/esm), one folder per check. Each folder's `main.js` is the entry, and its first line, a `//` comment, names the check. They cover what the table cannot test from a single function: every form of `import` and `export`, namespaces, live bindings, cycles, evaluation order, `import.meta`, `import()`, top-level `await` and JSON modules.

Each program runs under node v26 and is compiled with jsn and run, both from the program's folder, with a time limit. A test of the table passes when the program prints `PASS` and ends with exit code 0, or with node's exit code, so a program that prints `PASS` and then crashes fails. node runs it too, because some tests need what no ES module has, such as non-strict mode or `with`: a test that node fails is listed with the note "node v26 fails this too" and left out of the count. A module check passes when jsn's standard output and exit code are the same as node's.

It writes the checklist with [compat-lib.sh](compat-lib.md): a heading, how many checks jsn passes, where the checks come from, and one closed collapsible line that opens to a collapsible line per category, each with a ticked box for each check jsn passes and an empty box for each it fails. It prints each failed check with its reason first. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each check: the job, the check's place in the job, jsn's result, node's result (`REF` when node is the reference), the category, the name and the reason a check failed, separated by tabs. |
| `results.tsv.md` | The checklist, as Markdown. |
| `removed.tsv` | The feature whose tests were left out, `eval` and the `Function` constructors, and how many, separated by a tab. [write-compat-completion.sh](write-compat-completion.md) lists it under the project's completion. |
| `jobs.tsv` | The programs run, one per line. |
| `programs/` | The program written for each test of the table. |

It exits with code 0 once the checklist is written, whatever the checks give, and with code 1 when it cannot run them: node v26, `git` and `timeout` must be on the PATH, and acorn, which it installs with [install-acorn.sh](install-acorn.md) when `tmp/node-tools` does not have it.

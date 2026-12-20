# check-compat-typescript.sh

Checks how much of TypeScript jsn gives, and writes the result as a collapsible checklist. jsn compiles part of TypeScript with its TypeScript parser, so the checklist measures how far it has come and how far it has to go, and a failed check never fails the script. The [Test Compiler workflow](../docs/workflows/test-compiler.md) runs it in its Compatibility job, after [check-compat-node.sh](check-compat-node.md), and shows the checklist on the run page.

```sh
zig build
scripts/install-typescript.sh
scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and the TypeScript tests it fetches are kept in it between runs. |

| Variable | Default | What it does |
| --- | --- | --- |
| `TYPESCRIPT_COMMIT` | `050880ce59e30b356b686bd3144efe24f875ebc8` | The commit of [microsoft/TypeScript](https://github.com/microsoft/TypeScript) to take the conformance tests from, the `v6.0.3` tag. It matches the compiler [install-typescript.sh](install-typescript.md) installs, so the two are moved on together. |
| `COMPAT_TIMEOUT` | `10` | The seconds each compile and each run may take. A program that takes longer fails. |

The checks come from two places:

- **The TypeScript checks** in [compat/typescript](../compat/typescript), one folder per chapter of the [TypeScript Handbook](https://www.typescriptlang.org/docs/handbook/) and its Reference, such as `everyday-types`, `classes`, `enums` or `decorators`, listed in the Handbook's order as `Handbook: <chapter>`. Each file is one check, named by its first line, a `//` comment, and prints what the chapter's features do at run time.
- **TypeScript's own conformance tests**, `tests/cases/conformance` at `TYPESCRIPT_COMMIT`, listed as `Conformance: <area>` by their top folder, such as `classes`, `es6` or `types`, and named by the rest of their path. It fetches the commit's file tree without file contents, checks out only that folder into `<result-directory>/typescript`, and lists the names of the test baselines. It takes each test that is one TypeScript file the compiler accepts and that uses TypeScript's own syntax. It leaves out the tests that acorn parses as plain JavaScript, as a module or a script, since jsn would compile them as JavaScript and they would measure nothing of TypeScript, the tests that have an error baseline, which check that the compiler rejects a program, the tests of more than one file, those that test JavaScript files, helper libraries or output files, and those that set `@experimentalDecorators` or `@emitDecoratorMetadata` to true, which turn on TypeScript's legacy decorators that jsn leaves out, as the "Left out because they are legacy" table in [scope.md](../docs/scope.md) lists. It also leaves out the tests that call `Math.random`, whose output differs from one run to the next in node as in jsn, so it cannot be compared. The description says how many it left out of each kind. `additionOperatorWithAnyAndEveryType` prints a function's source text, which jsn bans from a compiled program, so it is taken out of the checklist and counted in `removed.tsv` in the result directory, which [write-compat-completion.sh](write-compat-completion.md) shows.

For each check, the TypeScript compiler's `transpileModule` makes the JavaScript, to ES2022 and ES modules, with the `// @name: value` options a test sets that change the JavaScript, such as `@useDefineForClassFields`. node v26 runs the JavaScript as the reference, and jsn compiles the TypeScript file itself and passes when its executable writes the same standard output and ends with the same exit code. A program node cannot run to the end with exit code 0, such as a conformance test that only declares the types of values that do not exist, is listed with the note "node v26 fails this too" and left out of the count.

It writes the checklist with [compat-lib.sh](compat-lib.md), with the same parts as the other checklists, and prints each failed check with its reason first. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each check: the job, the check's place in the job, jsn's result, node's result, the category, the name and the reason a check failed, separated by tabs. |
| `results.tsv.md` | The checklist, as Markdown. |
| `jobs.tsv` | The programs run, one per line. |
| `programs/` | A copy of each TypeScript file and the JavaScript the compiler made from it. |
| `baselines.txt` | The names of TypeScript's test baselines. |

It exits with code 0 once the checklist is written, whatever the checks give, and with code 1 when it cannot run them: node v26, `git` and `timeout` must be on the PATH, and TypeScript 6.0.3 and acorn, which it installs with [install-typescript.sh](install-typescript.md) and [install-acorn.sh](install-acorn.md) when `tmp/node-tools` does not have them.

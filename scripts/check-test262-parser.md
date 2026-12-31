# check-test262-parser.sh

Checks the parser against Test262 with `<compiler> --parse`, parsing every file as a module, and writes the results to a directory. It measures how much of the language the parser accepts and how often its tree matches acorn's. CI's Linux x86_64 workflow runs it after every push, in its Parser check job. Local runs, the pre-commit hook's included, leave it out, and `scripts/test-everything.sh --force --only parser-check` runs it by hand and installs what it needs.

It checks two sets of tests:

- The [test262-parser-tests](https://github.com/tc39/test262-parser-tests) package. Each `pass` and `pass-explicit` file that acorn accepts as a module must print acorn's exact tree, and each `fail` and `early` file that acorn rejects as a module must be rejected.
- The `test/language` and `test/built-ins` folders of [Test262](https://github.com/tc39/test262). A file whose frontmatter has `negative: phase: parse` must be rejected, and every other file must be accepted. A file whose flags hold `noStrict` or `raw` runs only as a script, and a file whose features come after ECMAScript 2025 tests syntax that jsn leaves out, so both are skipped. A file without the `module` flag is a script test, so it is skipped when acorn, parsing it as a module, disagrees with its expected result, such as a script that names a variable `await`.
- In both sets, a file that must be accepted and calls eval directly is a **banned test**, not a skipped one, because direct eval is banned in jsn ([CLAUDE.md](../CLAUDE.md), "No dynamically compiled code" and "Skipping tests is banned"). It counts as banned only when the one error jsn gives is its own refusal, word for word: `<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time`. Any other error, a second line of output, or an eval refusal in a file that must be rejected still fails. The banned tests are counted in their own column and listed in `banned.txt` with the reason "calls eval directly, which is banned in jsn".

```sh
mkdir -p /tmp/acorncheck && npm install --prefix /tmp/acorncheck acorn test262-parser-tests
git clone --depth 1 https://github.com/tc39/test262 /tmp/test262
zig build
scripts/check-test262-parser.sh zig-out/bin/jsn tmp/test262-parser
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist. |
| `<acorn-directory>` | No | The directory whose `node_modules` holds `acorn` and `test262-parser-tests`, with `tree.mjs`, which prints acorn's tree of a file in the format of `--parse`. The default is `/tmp/acorncheck`. |
| `<test262-directory>` | No | A clone of Test262. The default is `/tmp/test262`. |

It needs `node`. It lists the tests with one node process, writes acorn's tree of every file that must match it with one more (`tree.mjs --batch`), then checks the files in parallel with `xargs -P`, as many at once as there are CPUs or as the `PARALLEL_COUNT` environment variable says, 64 files to each shell, and gives each parse 20 s of processor time through the shell's `ulimit -t`, after which the system stops it. Starting a node process and a handful of other programs for each of about 50,000 files took most of the check's time, over its 600 s target inside the pre-commit hook; with one shell for many files and one node process for every tree it took about 140 s on four CPUs. On the debug compiler it took 259 s alone and 553 s beside the hook's other targets, because each file still started a `timeout` wrapper, an `rm` and, for a tree, a second one: each file now starts only the compiler, and `cmp` for a tree. The compiler writes into its shell's own tree and error files, which the next file overwrites, the shell reads the error's lines itself, and acorn's trees are removed together at the end, so the check takes about 110 s alone on four CPUs. A debug compile of a file still spends about 5 of its 6.5 ms reading the compiler's own unwind tables, which Zig's debug allocator reads for its first stack trace. Each file is named by its line in `numbered-jobs.tsv`. When a tree differs from acorn's, both trees stay in `<result-directory>/output`, named by that number, and the failure's line in `results.tsv` gives the `diff` command that compares them.

It prints the passed, failed and skipped count of each group, then the failure count of each area, the first three folders under `test/` for Test262 and the group for the parser tests. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each file checked: `PASS` or `FAIL`, the group, the path and, for a failure, the reason, separated by tabs. |
| `failures.txt` | The group, path and reason of each failed file, sorted by path. |
| `skipped.txt` | One line for each file left out, with the reason. |
| `banned.txt` | One line for each banned test, a file that calls eval directly, with the reason. |

It exits with code 0 and prints `PASS` when every file checked gave the expected result, and exits with code 1 and prints `FAIL` with the number of failed files otherwise.

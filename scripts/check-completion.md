# check-completion.sh

Prints the project's completion percentage. It is the one command to run on your own computer: it builds the compiler, runs the six compatibility checklists and adds them up.

```sh
scripts/check-completion.sh
```

It takes no arguments. The last line it prints is the percentage on this machine's platform, such as `On x86_64-linux, jsn is 99.7% complete.`, since jsn can behave differently on each platform, under a table with each checklist's own count and percentage.

## What it needs

It checks for every tool before it starts, and names each one that is missing with how to get it.

| Tool | How to get it |
| --- | --- |
| Zig, at the version `mise.toml` pins | `mise install` in the repository, with [mise](https://mise.jdx.dev), or [ziglang.org](https://ziglang.org/download). It uses the Zig mise installed even when mise has not put it on the PATH. |
| node v26 with `npm` | [nodejs.org](https://nodejs.org). CI runs v26.15.0. Another v26 release works too, with a note that the counts may differ a little from CI's. |
| `git`, `curl` and `tar` | The system's package manager. |
| `timeout`, `sha1sum`, `sha256sum` and `sha512sum` | They are part of GNU coreutils, which Linux has. On macOS, run `brew install coreutils`. |

It needs an internet connection the first time, to fetch the published tests the checklists come from, acorn and TypeScript, which it installs into `tmp/node-tools`, and Bun, which it puts in `tmp/bun`. Everything it writes goes into `tmp/`, which git ignores, apart from the compiler in `zig-out/` and Test262 in `/tmp/test262`. CI runs the checklists on Linux on x86_64, so a count on another system can differ where jsn or node does.

## What it does

Most of a first run is JavaScript conformance, whose results are kept, so a later run is quicker when `src/` has not changed. Conformance runs first and alone, since it uses every processor, and the other five checklists then run side by side, as the pre-commit hook runs them. It prints one line for each step, in this order, and, for a checklist, how many of its checks jsn passes:

| Step | What it runs | Results |
| --- | --- | --- |
| Building the compiler | `zig build` | `zig-out/` |
| JavaScript conformance | [check-conformance.sh](check-conformance.md) | `tmp/compat-conformance` |
| ECMAScript | [check-compat-esm.sh](check-compat-esm.md) | `tmp/compat-esm` |
| JavaScript standard library | [check-compat-stdlib.sh](check-compat-stdlib.md) | `tmp/compat-stdlib` |
| Node.js | [check-compat-node.sh](check-compat-node.md) | `tmp/compat-node` |
| Bun standard library | [check-compat-bun.sh](check-compat-bun.md) | `tmp/compat-bun` |
| TypeScript | [check-compat-typescript.sh](check-compat-typescript.md) | `tmp/compat-typescript` |

Then [write-compat-completion.sh](write-compat-completion.md) works out the completion from the six results. Each Linux [test workflow](../docs/workflows/test-compiler.md) does the same; Windows and the Macs will again once their checklists are back on. [compatibility.md](../docs/compatibility.md) explains what the percentage counts and what it leaves out.

Each step's full output goes to a log in `tmp/completion`, such as `tmp/completion/compat-node.log`, which lists each failed check with its reason, and `tmp/completion/completion.md` keeps the table. The failures of JavaScript conformance are in `tmp/compat-conformance/failures.txt`.

A check that jsn fails lowers the percentage and never fails the script. The script ends with code 1, and prints no percentage, when a tool is missing or a step cannot run, since a percentage without one of the checklists would be wrong. It then prints the end of that step's log. If a run is stopped while it fetches Test262, delete `/tmp/test262` before the next one, so it is fetched again.

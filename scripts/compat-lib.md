# compat-lib.sh

The steps that [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md) and [check-compat-typescript.sh](check-compat-typescript.md) share. A check sources it, writes a jobs file, then calls `compat_run_jobs` and `compat_write_checklist`. It is not run on its own.

| Function | What it does |
| --- | --- |
| `compat_require_tools` | Returns 1 with a `FAIL` line unless node v24 and `timeout` are on the PATH. |
| `compat_run_jobs <compiler> <jobs-file> <results-file> <work-directory>` | Runs every program in the jobs file, as many at once as the machine has processors, and writes the result of every check to the results file in the order of the jobs file. |
| `compat_write_checklist <title> <description> <results-file>` | Prints the failed checks with their reasons, then the checklist as Markdown, and appends the checklist to `$GITHUB_STEP_SUMMARY` when that is set. |
| `compat_repository_url <path>` | Prints the GitHub address of a path in the repository when it runs in GitHub Actions, and the path otherwise, for links in the checklist. |

Each line of a jobs file is one program, with five tab-separated fields: the mode, the category, the name, the absolute path of the entry module and, for the `typeof` mode, the file of node's results, or for the `transpiled` mode the JavaScript node runs. Each program runs from its own folder, with node v24 and with the executable jsn compiles from it, each with a time limit of `COMPAT_TIMEOUT` seconds, 10 by default.

| Mode | When a check passes |
| --- | --- |
| `marker` | When the program prints a line that is exactly `PASS`. node's result is kept too, and a check node fails is listed but not counted. |
| `compare` | When the executable writes the same standard output as node and ends with the same exit code. |
| `transpiled` | The entry is a TypeScript file and the fifth field the JavaScript TypeScript's compiler made from it, which node runs. It passes when jsn's executable, compiled from the TypeScript file, writes the same standard output as node and ends with the same exit code. A program node cannot run to the end with exit code 0 is listed but not counted. |
| `typeof` | The program prints one `<name>` tab `<result>` line for each item, and each item is its own check, which passes when jsn's line is the same as node's line in the results file. |

The checklist has a heading, a line with how many checks jsn passes and its percentage, the lines that say where the checks come from, then one closed collapsible line, "Checklist: N of M pass", that opens to one collapsible line per category in the order of the jobs file. A category is marked ✅ when jsn passes every check in it, 🟡 when it passes some, ❌ when it passes none and ⚪ when node fails all of them. Each opens to one `- [x]` or `- [ ]` line per check. Every block starts closed, since many checks are expected to fail.

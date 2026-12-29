# compat-lib.sh

The steps that [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md), [check-compat-bun.sh](check-compat-bun.md) and [check-compat-typescript.sh](check-compat-typescript.md) share. A check sources it, writes a jobs file, then calls `compat_run_jobs` and `compat_write_checklist`. It is not run on its own.

| Function | What it does |
| --- | --- |
| `compat_require_tools` | Returns 1 with a `FAIL` line unless node v26 and `timeout` are on the PATH. |
| `compat_run_jobs <compiler> <jobs-file> <results-file> <work-directory>` | Runs every program in the jobs file, as many at once as the machine has processors, and writes the result of every check to the results file in the order of the jobs file. |
| `compat_probe_stubs <programs-directory> <results-file> <result-directory>` | Runs the stub probe of each program, in its `probes/` folder, with jsn, never the reference, and fails each name that throws `ERR_NOT_IMPLEMENTED`. Each probe starts with [stub-probe.js](stub-probe.md). It writes `stubs.tsv` and `unprobed.tsv` and sets `compat_stub_count`. |
| `compat_write_checklist <title> <description> <results-file>` | Prints the failed checks with their reasons, then the checklist as Markdown, and appends the checklist to `$GITHUB_STEP_SUMMARY` when that is set. |
| `compat_repository_url <path>` | Prints the GitHub address of a path in the repository when it runs in GitHub Actions, and the path otherwise, for links in the checklist. |

Each line of a jobs file is one program, with five tab-separated fields: the mode, the category, the name, the absolute path of the entry module and, for the `typeof` mode, the file of node's results, or for the `transpiled` mode the JavaScript node runs. Each program runs from its own folder, with node v26 and with the executable jsn compiles from it, each with a time limit of `COMPAT_TIMEOUT` seconds, 10 by default. A check that sets `compat_reference` to another command, and `compat_reference_name` to its name, before it sources this file has that command run in node's place, as `check-compat-bun.sh` does with Bun.

| Mode | When a check passes |
| --- | --- |
| `marker` | When the program prints a line that is exactly `PASS` and ends with exit code 0 or with node's exit code, so a program that prints `PASS` and then crashes fails. node's result is kept too, and a check node fails is listed but not counted. |
| `compare` | When the executable writes the same standard output as node and ends with the same exit code. |
| `transpiled` | The entry is a TypeScript file and the fifth field the JavaScript TypeScript's compiler made from it, which node runs. It passes when jsn's executable, compiled from the TypeScript file, writes the same standard output as node and ends with the same exit code. A program node cannot load, because its JavaScript does not parse or link, or that node does not finish in time, is listed but not counted. A program node loads and that then throws is still counted: jsn passes it by throwing too, with the same output before the error and the same exit code. Node's stack trace tells the two apart, since only an error the program's own code throws has a frame in the program's file. |
| `typeof` | The program prints one `<name>` tab `<result>` line for each item, and each item is its own check, which passes when jsn's line is the same as node's line in the results file. |

The checklist has a heading, a line with how many checks jsn passes and its percentage, the lines that say where the checks come from, then one closed collapsible line, "Checklist: N of M pass", that opens to one collapsible line per category in the order of the jobs file. A category is marked ✅ when jsn passes every check in it, 🟡 when it passes some, ❌ when it passes none and ⚪ when node fails all of them. Each opens to one `- [x]` or `- [ ]` line per check. Every block starts closed, since many checks are expected to fail.

Each program's run starts as few processes as it can: the folders and file names come from the shell's own expansions (`compat_folder_of`), each run changes into its folder without a subshell, and a marker program's `PASS` line is found by the shell (`compat_has_line`), not by `grep`. That took a program from about 22 processes to about 10, which matters on Windows and macOS, where starting a process takes far longer: on 29 December 2026 the TypeScript checklist's 2,377 programs ran past its 720-second target on Windows. The standard library, Node.js and TypeScript checklists gave the same results before and after. `compat_run_jobs` prints how long the programs took, and the TypeScript checklist how long its listing took, so a slow machine shows which part is slow.

# check-compat-node.sh

Checks how much of Node.js v26, as an ES module program sees it, jsn gives, and writes the result as a collapsible checklist. It is not a smoke test: Node.js is far beyond jsn's [scope](../docs/scope.md), so most checks are expected to fail, and a failed check never fails the script. The [Test Compiler workflow](../docs/workflows/test-compiler.md) runs it in its Compatibility job, after [check-compat-stdlib.sh](check-compat-stdlib.md), and shows the checklist on the run page.

```sh
zig build
scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist, and the documentation it fetches is kept in it between runs. |

| Variable | Default | What it does |
| --- | --- | --- |
| `COMPAT_TIMEOUT` | `10` | The seconds each compile and each run may take. A program that takes longer fails, though the checks it printed before it stopped still count. |

The checks come from two places:

- **Node.js's API documentation**, the [all.json](https://nodejs.org/docs/latest-v26.x/api/all.json) of the node version on the PATH, which it fetches from nodejs.org into `<result-directory>/node-<version>-all.json` and reads as JSON. It takes every module, class, method and property the documentation names, such as `fs.readFile`, `Buffer.from`, `navigator.language` or `import.meta.dirname`, with the category of the page that documents it: `Globals`, `ECMAScript modules` or `node:<module>`. Each module category also has a check that `import "node:<module>"` loads. It writes one program per category that loads the module with `import()` and prints, for each name, its `typeof`, or for a member of a class whether the class's prototype has it. node runs each program first, and a name node itself does not give an ES module, such as `require` or `__dirname`, is left out and counted in the description. A module, class, method or property the documentation marks deprecated (stability 0), such as `node:punycode` or `util.isArray`, or that the documentation's list of deprecated APIs names as deprecated and not revoked, such as `util.types.isNativeError()`, is left out too, with everything under it, and counted in the description, because jsn leaves out what node deprecates, as [scope.md](../docs/scope.md) explains. A check passes when jsn's executable prints the same result as node for that name. The names of `node:vm`, `node:repl`, `WebAssembly`, `node:wasi` and `module.stripTypeScriptTypes` need code made while a program runs, which jsn bans, so they are taken out of the checklist: node still runs them to count the names it gives, and `removed.tsv` in the result directory holds each banned feature and that count, which [write-compat-completion.sh](write-compat-completion.md) shows.
- **The behaviour checks** in [compat/node](../compat/node), one file per check in a folder per module, `globals` for what needs no import. Each file's first line, a `//` comment, names the check. They cover what a name's existence cannot show: encodings, files, streams, timers, processes, sockets, HTTP, workers and more. A check passes when jsn's standard output and exit code are the same as node's.

Each program runs under node v26 and is compiled with jsn and run, both from the program's folder, with a time limit. It writes the checklist with [compat-lib.sh](compat-lib.md): a heading, how many checks jsn passes, where the checks come from, and one closed collapsible line that opens to a collapsible line per category, each with a ticked box for each check jsn passes and an empty box for each it fails. It prints each failed check with its reason first. It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each check: the job, the check's place in the job, jsn's result, `REF` for node as the reference, the category, the name and the reason a check failed, separated by tabs. |
| `results.tsv.md` | The checklist, as Markdown. |
| `jobs.tsv` | The programs run, one per line. |
| `programs/` | The program written for each category of the documentation, with node's output and the results jsn must match. |

It exits with code 0 once the checklist is written, whatever the checks give, and with code 1 when it cannot run them: node v26, `curl` and `timeout` must be on the PATH, and nodejs.org must be reachable unless the result directory already has the documentation.

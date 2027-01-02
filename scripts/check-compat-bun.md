# check-compat-bun.sh

Checks how much of Bun's standard library jsn gives, and writes the result as a collapsible checklist. Bun itself is the reference, at the release [install-bun.sh](install-bun.md) pins. Most checks are expected to fail until jsn has Bun's API, and a failed check never fails the script. [bun.md](../docs/bun.md) explains the goal and what is left out.

```sh
zig build
scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to check. |
| `<result-directory>` | Yes | The directory to write the results to. It is made if it does not exist. |

| Variable | Default | What it does |
| --- | --- | --- |
| `COMPAT_TIMEOUT` | `10` | The seconds each compile and each run may take. A program that takes longer fails, though the checks it printed before it stopped still count. |

The checks come from two places:

- **Bun's type definitions**, the `bun-types` package of the pinned release, from which [bun-api.mjs](bun-api.md) lists every function, constant, class and member and writes one program for each part of the API. Bun runs each program first. A name Bun does not give a running program, such as an optional field or a type that exists only in the definitions, is left out and listed in `absent.txt`. Names that can be node's too, those of the global object, `import.meta` and `process`, are then read by node v26 as well, and every one node gives is left out and listed in `shared.txt`, since the Node.js and JavaScript checklists are where node's names count. A check passes when jsn's executable prints the same result as Bun and the name is not a stub, as the stub probe of [compat-lib.sh](compat-lib.md) finds.
- **The behaviour checks** in [compat/bun](../compat/bun), one file per check. Each file's first line, a `//` comment, names the check. A check passes when jsn's standard output and exit code are the same as Bun's.

What the definitions mark `@deprecated` is left out. So is what jsn bans, `bun:ffi` and the two functions of `bun:sqlite` that load native libraries, `Bun.build`, `Bun.Transpiler` and `ShadowRealm`: Bun still runs those names to count them, and `removed.tsv` holds each banned feature and that count, which [write-compat-completion.sh](write-compat-completion.md) shows.

It writes these files to the result directory:

| File | What it holds |
| --- | --- |
| `results.tsv` | One line for each check: the job, the check's place in the job, jsn's result, `REF` for Bun as the reference, the category, the name and the reason a check failed, separated by tabs. |
| `results.tsv.md` | The checklist, as Markdown. |
| `removed.tsv` | Each banned feature and how many of its names Bun gives. |
| `absent.txt` and `shared.txt` | The names left out because Bun does not give them to a running program, and because node gives them too. |
| `postponed.tsv` | The checks of the features the maintainer postponed, each with its category. The checklist lists them at its end and doesn't count them. |
| `jobs.tsv` | The programs run, one per line. |
| `programs/` | The program of each category, with Bun's output and the results jsn must match, the stub probes in `probes/`, and `deprecated.txt` and `unreached.tsv`, which [bun-api.md](bun-api.md) explains. |
| `stubs.tsv` and `unprobed.tsv` | Each stub the probe found, and each function whose call ended its probe early. |

It needs node v26, `timeout`, `curl` and `tar` on the PATH, fetches Bun into `tmp/bun` and TypeScript into `tmp/node-tools` when they are missing, and takes under a minute apart from jsn's compiles. It exits with code 0 once the checklist is written, whatever the checks give, and with code 1 when it cannot run them, or when Bun stops before the end of a program, since names would then drop out of the list unseen.

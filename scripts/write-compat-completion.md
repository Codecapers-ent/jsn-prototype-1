# write-compat-completion.sh

Writes the project's completion, worked out from the compatibility checklists that [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md), [check-compat-bun.sh](check-compat-bun.md), [check-conformance.sh](check-conformance.md) (the JavaScript conformance checklist) and [check-compat-typescript.sh](check-compat-typescript.md) wrote. The [Linux x86_64 test workflow](../docs/workflows/test-compiler.md) runs it at the end of its Compatibility job, so the completion shows on the run page after the checklists. To get the completion on your own computer, run [check-completion.sh](check-completion.md), which runs the six checks and then this script.

```sh
scripts/write-compat-completion.sh tmp/compat-esm tmp/compat-stdlib tmp/compat-node tmp/compat-bun tmp/compat-conformance tmp/compat-typescript
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<result-directory>...` | Yes | One or more result directories of the compatibility checks. Each must hold the `results.tsv` and `results.tsv.md` its check wrote. |

It counts each `results.tsv` with the same rule as the checklist written from it: a check that node v26 fails itself is listed but not counted. It prints a heading, a line with how many of all the counted checks jsn passes and that share as the project's completion, with one decimal, then a table with each checklist's title, its count and its own percentage. Nothing is hard-coded: the numbers change with every run. When a result directory holds a `removed.tsv`, which [check-compat-esm.sh](check-compat-esm.md) writes, a "Features removed from the checklists" table follows, with the checklist, each feature banned in jsn whose checks were taken out, and how many checks that was. When `$GITHUB_STEP_SUMMARY` is set, it also appends the completion to that file.

A result directory without a checklist, such as when its check could not run, is named under the table and left out of the count. The script ends with code 1 only when none of the directories has a checklist.

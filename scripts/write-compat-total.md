# write-compat-total.sh

Writes the project's overall completion after the compatibility checklists: the checks jsn passes over every check the checklists count, as a percentage. It is derived from the results files each check writes, never stored, and, as in each checklist, a check node fails too is not counted. The [Test Compiler workflow](../docs/workflows/test-compiler.md) runs it last in its Compatibility job.

```sh
scripts/write-compat-total.sh tmp/compat-esm/results.tsv tmp/compat-stdlib/results.tsv \
  tmp/compat-node/results.tsv tmp/compat-typescript/results.tsv
```

It prints a "Project completion" heading and one line, such as "jsn passes **1505 of 4033** checks across 4 checklists: **37.3%** complete.", and appends them to `$GITHUB_STEP_SUMMARY` when that is set. It skips a results file that does not exist, and exits with code 2 when given none.

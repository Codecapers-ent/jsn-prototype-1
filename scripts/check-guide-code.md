# check-guide-code.mjs

Checks that a guide shows the code of example files as they are: each file must be one whole fenced code block of the guide. [test-getting-started.sh](test-getting-started.md) runs it for each getting started guide.

```sh
node scripts/check-guide-code.mjs docs/getting-started.md examples/getting-started/new-users/words.ts
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<guide.md>` | Yes | The Markdown file to look in. |
| `<file>...` | Yes | The files whose code it must show. |

It prints `FAIL` for each file that no code block matches and exits with code 1 when there is one. The hook doesn't run the smoke tests when only a `.md` file changed, so run this after changing a guide's code.

# install-acorn.sh

Installs acorn, the JavaScript parser that [test-syntax.sh](test-syntax.md) compares the jsn parser with, into a directory with npm. The version is pinned to 8.19.2, the one the syntax trees were checked with, so every run compares with the same parser.

```sh
scripts/install-acorn.sh
scripts/install-acorn.sh /tmp/acorn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<directory>` | No | The directory to install acorn in, under its `node_modules`. The default is `tmp/node-tools` in the repository, which git ignores and where `test-syntax.sh` looks for acorn. |

It needs npm, which comes with node, and fails with a message that says to install node when npm is missing. It runs `npm install --prefix <directory> acorn@8.19.2`, then prints the directory acorn is in. To make `test-syntax.sh` use acorn from another directory, set `ACORN_DIRECTORY` to that directory. It prints its usage and exits with code 2 when given more than one argument or `--help`.

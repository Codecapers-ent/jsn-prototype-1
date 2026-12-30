# install-guide-packages.sh

Installs the npm packages that the programs of the getting started guides use, [picocolors](https://www.npmjs.com/package/picocolors) and [Hono](https://hono.dev) with its Node.js server, into a directory. [test-getting-started.sh](test-getting-started.md) calls it before it compiles those programs, so there is no need to run it first.

```sh
scripts/install-guide-packages.sh
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<directory>` | No | The directory to install the packages in, under its `node_modules`. The default is `tmp/guide-packages` in the repository, which git ignores. |

The versions are pinned at the top of the script, so every run compiles the same code, and no install script of a package runs. It writes the versions it installed to `versions.txt` in the directory, and does nothing when that file already holds the pinned ones. It needs npm, which comes with node, and fails with a message that says to install node when npm is missing.

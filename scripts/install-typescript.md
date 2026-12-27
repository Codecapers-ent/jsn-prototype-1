# install-typescript.sh

Installs TypeScript, whose compiler [check-compat-typescript.sh](check-compat-typescript.md) uses to turn each TypeScript check into the JavaScript node runs as the reference, into a directory with npm. [bun-api.mjs](bun-api.md) reads Bun's type definitions with its parser. The version is pinned to 6.0.3: it is the last release with the compiler's JavaScript API, since TypeScript 7 is a native compiler that ships none yet, and its conformance tests are the ones the check takes, so every run makes the same JavaScript.

```sh
scripts/install-typescript.sh
scripts/install-typescript.sh /tmp/typescript
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<directory>` | No | The directory to install TypeScript in, under its `node_modules`. The default is `tmp/node-tools` in the repository, which git ignores and where `check-compat-typescript.sh` looks for TypeScript. |

It needs npm, which comes with node, and fails with a message that says to install node when npm is missing. It runs `npm install --prefix <directory> typescript@6.0.3`, then prints the directory TypeScript is in. It prints its usage and exits with code 2 when given more than one argument or `--help`.

# Getting started examples

The programs of the getting started guides, as a reader has them after following a guide. [scripts/test-getting-started.sh](../../scripts/test-getting-started.md) compiles each one with jsn and checks it behaves exactly like node running the same program, and that the guide still shows the same code.

| Folder | Guide | Program |
| --- | --- | --- |
| `new-users` | [Getting started](../../docs/getting-started.md) | `hello.ts`, and `words.ts`, which counts the words of the file it is given. |
| `nodejs` | [Node.js users](../../docs/getting-started-node.md) | `largest.js`, which lists the largest files in a folder, with `node:util`'s `parseArgs` and the package picocolors. |
| `bun` | [Bun users](../../docs/getting-started-bun.md) | `server.ts`, a notes server with `node:http` and `node:sqlite`. |
| `web/hono` | [Web developers](../../docs/getting-started-web.md) | `server.js`, a server with the package Hono. |
| `typescript` | [TypeScript developers](../../docs/getting-started-typescript.md) | `src/main.ts`, which adds up an invoice, with an enum and parameter properties. |

The guides also show code that needs a [planned feature](../../docs/future-features.md): data file and text imports, which the guest book of the web guide uses, and tests run by `jsn test`. That code joins these examples when its feature is built.

## Changing an example

Change the guide's code block and the example's file together: a file that a guide shows must be one whole code block of it, character for character. Don't add a comment to an example that the guide doesn't have. Packages are not in the folders. The smoke test installs them with [install-guide-packages.sh](../../scripts/install-guide-packages.md), so a new one goes there. To run one of these programs yourself, install its packages in its folder first with `npm install`.

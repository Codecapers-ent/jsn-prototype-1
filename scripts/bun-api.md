# bun-api.mjs

Lists the API of one Bun release from its own type definitions and writes the programs that [check-compat-bun.sh](check-compat-bun.md) runs. It reads the `.d.ts` files of the `bun-types` package with TypeScript's parser and runs nothing in them.

```sh
node scripts/bun-api.mjs tmp/node-tools/node_modules/typescript tmp/bun/bun-types tmp/programs
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<typescript-package>` | Yes | The folder of the TypeScript package, which [install-typescript.sh](install-typescript.md) installs. |
| `<bun-types-package>` | Yes | The folder of the `bun-types` package, which [install-bun.sh](install-bun.md) fetches. |
| `<programs-directory>` | Yes | The directory to write the programs to. |

What it lists:

- every function, constant, class and namespace the definitions declare in the `bun` module, as members of the `Bun` global, in each `bun:*` module and in the global object, with every member of a namespace, of an object's type and, one level deep, of a type that has itself as a member, such as `describe.only`;
- a class's static members, and its instance members, inherited ones included unless the class they come from has a list of its own;
- the members of types that are no class, such as `BunFile`, found on an instance. The `samples` table holds the expression that makes one of each. A type marked `null` there has no sample, because making one needs a server on the network or because it is only a type;
- `import "undici"` and `import "ws"`, the packages Bun has built in, which its definitions do not declare.

A name whose every declaration is marked `@deprecated` is left out with everything under it. The `banned` table names what CLAUDE.md bans, which goes into programs of its own.

It writes to the programs directory:

| File | What it holds |
| --- | --- |
| `<n>.js`, `<n>.category` and `<n>.count` | The program of one category, the category and how many names the program reads. The program prints `<name>`, a tab and the name's `typeof`, or `true` or `false` for a member of an instance or prototype, or `throws`. |
| `<n>.shared` | An empty file beside a program whose names can be node's too. |
| `probes/<n>.js` | The stub probe of the same names, which starts with [stub-probe.js](stub-probe.md). |
| `removed/<n>.js` and `<n>.feature` | The program of a banned feature's names, and the feature. |
| `deprecated.txt` | The names left out as deprecated. |
| `unreached.tsv` | Each type with methods that no item covers, and how many it has. Most are objects a program hands to Bun, such as a `SocketHandler`, or another name for a type that is covered. |

When a new Bun release adds a type whose instances only a call gives, it shows in `unreached.tsv`: add its expression to `samples`. The script fails when `samples` names a type the definitions no longer have.

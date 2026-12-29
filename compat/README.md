# Compatibility checks

Programs that the compatibility checks run to measure how much of a complete JavaScript, Node.js and Bun implementation jsn gives. They are not examples: no smoke test runs them, and a check that fails never fails CI. [scripts/check-compat-esm.sh](../scripts/check-compat-esm.md) runs the checks in `esm/`, [scripts/check-compat-node.sh](../scripts/check-compat-node.md) runs the checks in `node/`, [scripts/check-compat-bun.sh](../scripts/check-compat-bun.md) runs the checks in `bun/`, [scripts/check-compat-typescript.sh](../scripts/check-compat-typescript.md) runs the checks in `typescript/`, and the [Linux x86_64 test workflow](../docs/workflows/test-compiler.md) shows the result as a checklist on the run page.

## Layout

```
compat/
├── package.json           Sets "type": "module", so node runs every check as an ES module.
└── esm/
    └── <check>/           One folder per ES module check, such as live-bindings.
        ├── main.js        The entry module. Its first line, a // comment, names the check.
        └── <module>.js    The modules it imports.
└── node/
    └── <module>/          One folder per Node.js module, such as fs, or globals for globals.
        └── <check>.js     One behaviour check, such as sync-round-trip.js.
└── bun/
    └── <part>/            One folder per part of Bun's API: bun, bun-<module>, globals, import-meta or imports.
        └── <check>.js     One behaviour check, such as file-round-trip.js.
└── typescript/
    └── <chapter>/         One folder per chapter of the TypeScript Handbook, such as enums.
        └── <check>.ts     One TypeScript check, such as numeric-and-string-enums.ts, or .tsx.
```

## Writing a check

A check is checked against node live, as an example is: node v26 runs `main.js` from the check's folder, jsn compiles it and the executable runs from the same folder, and the check passes when the two write the same standard output and end with the same exit code. So a check prints the same output on every run and every platform, prints an error's constructor name rather than its message, and prints only the end of a path or URL. Its first line names the check as the checklist shows it, such as `// Live bindings`.

A Node.js behaviour check is one file in the folder of the module it uses, `globals` for what needs no import, and is checked against node the same way, from its folder. Its first line names the behaviour, such as `// Behaviour: writing, reading, listing and removing files synchronously`. It writes only to a temporary directory it makes with `mkdtemp` under `os.tmpdir()` and removes, listens only on `127.0.0.1` with port 0, and ends on its own, so it can run beside every other check.

A Bun behaviour check follows the same rules, with Bun as the reference, for what Bun has and node does not. It prints text and numbers, not objects, because Bun's `console.log` writes an object in a form of its own and jsn's writes node's. It needs no server outside the machine: a check of a client, such as `redis-client.js`, runs a small server of its own. The files it imports go in a `data` folder beside it.

A TypeScript check is one `.ts` or `.tsx` file in the folder of the [TypeScript Handbook](https://www.typescriptlang.org/docs/handbook/) chapter it tests, which must be one of the chapters `check-compat-typescript.sh` lists. TypeScript's compiler makes its JavaScript, which node runs as the reference, and jsn compiles the TypeScript file itself, so a check prints what its features do at run time, with the same rules as the other checks. Its first line names the check, such as `// Numeric, string and heterogeneous enums, with reverse mappings`. A `// @useDefineForClassFields: false` line, as in TypeScript's own tests, sets that compiler option. A check of a legacy feature, such as `@experimentalDecorators`, does not belong here, since jsn leaves those out, as [scope.md](../docs/scope.md) lists.

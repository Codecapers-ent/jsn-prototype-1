# Module format examples

Programs that mix ES modules, CommonJS modules and JSON, the way a Node.js program can. Each folder is one program, whose entry module is its `main.js`, `main.mjs`, `main.cjs` or `main.ts`, and whose other files are the modules it imports and requires. [scripts/test-module-formats.sh](../../scripts/test-module-formats.md) compiles each one with jsn and checks the executable behaves exactly like node running the same program. [docs/module-formats.md](../../docs/module-formats.md) explains how jsn compiles them.

| Folder | What it checks |
| --- | --- |
| `commonjs` | A CommonJS program (`"type": "commonjs"`): `require` of CommonJS, JSON, a folder's `index.js`, an ES module (`.mjs`) and a cycle, `module.exports`, `require.cache`, `require.main` and `module.children`. |
| `esm` | An ES module program (`"type": "module"`): named and default imports of CommonJS modules (`.cjs`), `createRequire`, `require` of an ES module, `isBuiltin` and `builtinModules`. |
| `detect` | A `.js` program with no `"type"`, whose files are ES modules or CommonJS by their syntax. |
| `named-exports` | Named imports of CommonJS modules in each form node finds without running them, a forwarded `require`, the output of TypeScript, Babel and a bundler, and a TypeScript module included. |
| `computed-packages` | `import()` with specifiers worked out as the program runs that name packages, through `"exports"`, `"imports"` and `"main"`, and node's errors for the ones it refuses, and `import.meta.resolve` of each. |
| `computed-requires` | `require` and `require.resolve` with names worked out as the program runs, through `"exports"`, `"imports"` and `"main"`, the `paths` option, and node's errors. |
| `packages` | Packages in `node_modules`: `"exports"` with conditions and subpath patterns, `"imports"`, `"main"`, scoped packages, a package with no `package.json`, and a package that names itself. |
| `errors` | `require` of a missing module, of a module that throws, and of one that throws again, with `require.resolve`. |
| `mjs-entry` | An `.mjs` entry module in a CommonJS folder. |
| `cjs-entry` | A `.cjs` entry module with a `#!` line in an ES module folder. |
| `non-strict` | A CommonJS module's non-strict code: reserved words of strict mode as names, `this` in a plain call, an implicit global, ignored writes, `delete` results, `arguments.callee`, repeated parameter names, mapped arguments objects, `await` and `let` as names, how `arguments` and a function named like a parameter bind, the `with` statement, and the strict mode of a `"use strict"` function and a class. |
| `typescript-commonjs` | A CommonJS program in TypeScript (`"type": "commonjs"`): types in a `.ts`, a `.cts` and an `.mts` module, imports and exports of types, and a `.ts` module with no `"type"` that is CommonJS by its syntax. |

## Adding an example

Add a folder with a `package.json` and a `main.js`, `main.mjs`, `main.cjs` or `main.ts`. The program must print the same on every platform the smoke tests run on, so it prints only the end of a path that depends on where it runs. Every module it requires must be named by a string literal somewhere in the program, because jsn compiles only the files it can see.

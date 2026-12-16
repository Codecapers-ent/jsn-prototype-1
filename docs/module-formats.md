# Module formats: ES modules, CommonJS and JSON

A Node.js program can mix ES modules, CommonJS modules and JSON files, and node decides each file's format and finds each file a specifier names by its own rules. jsn follows the same rules, but at compile time: the compiler reads every file the program can reach, decides its format, and compiles each one to machine code, so the executable holds no source text and runs no loader that reads files. This doc explains how a file's format is decided, how a specifier is resolved, how a CommonJS module is compiled, how `require` works at run time, and what jsn cannot do that node can.

The examples in [examples/module-formats](../examples/module-formats) check every part of this against node v26, with [test-module-formats.sh](../scripts/test-module-formats.md).

## What jsn handles

| Feature | How jsn handles it |
| --- | --- |
| ES modules | `import`, `export`, `import()` and `import.meta`, as [language.md](language.md) gives. |
| CommonJS modules | `require`, `module`, `exports`, `__filename` and `__dirname`, `module.exports` replaced or added to, `require.resolve`, `require.cache`, `require.main` and `module.children`. What node deprecates, such as `module.parent`, is left out. |
| JSON | `import data from "./data.json" with { type: "json" }` in an ES module, and `require("./data.json")`. |
| ES modules and CommonJS together | `import` of a CommonJS module gives `module.exports` as the default export and the names the compiler finds as named exports, as node's cjs-module-lexer finds them. `require` of an ES module gives its namespace, with `__esModule` added when it has a default export, as node does. |
| `createRequire` | `import { createRequire } from "node:module"` makes a `require` in an ES module. |
| File extensions | `.mjs` is an ES module, `.cjs` is CommonJS, `.json` is JSON, and `.js` follows the `"type"` of the nearest `package.json`. A `.js` file with no `"type"` above it is detected from its syntax. |
| Packages | `node_modules` folders, `"main"`, `"exports"` with conditions and subpath patterns, `"imports"` (`#name`), a package that names itself, scoped packages, and the extensions and `index` files `require` tries. |
| Built-in modules | `node:path`, `path` and the rest of [node-modules.md](node-modules.md), from `import` and `require`. |

## Deciding a file's format

`format_of_extension` and `package_type` in `src/lib/module-resolver.zig` decide a file's format, and `__compile_lower_detected` in `src/lib/compiler.zig` detects the format of a `.js` file with no `"type"`.

```mermaid
flowchart TD
    file[/"a file the program reaches"/] --> extension{"its extension"}
    extension -->|".mjs"| esm["ES module"]
    extension -->|".cjs"| cjs["CommonJS module"]
    extension -->|".json"| json["JSON"]
    extension -->|".js or none"| scope{"the nearest package.json's type"}
    scope -->|"module"| esm
    scope -->|"commonjs"| cjs
    scope -->|"none, or no package.json"| detect{"parses as an ES module with<br>import, export or import.meta?"}
    detect -->|"yes"| esm
    detect -->|"no, and valid CommonJS"| cjs
    detect -->|"valid as neither"| error["the ES module's syntax error"]
```

The `.js` files of `examples/` are ES modules because `examples/package.json` says `"type": "module"`.

## Resolving a specifier

`resolve` in `src/lib/module-resolver.zig` finds the file a specifier names, the way node's resolver does, through a `FileSystem` the compiler gives it, so the unit tests can serve files from memory. How a module asks for another decides the conditions a package's `"exports"` and `"imports"` are read with: `import`, `export ... from` and `import()` use `node`, `import`, `module-sync` and `default`; `require` uses `node`, `require`, `module-sync` and `default`.

```mermaid
flowchart LR
    specifier[/"specifier"/] --> builtin{"a built-in module?"}
    builtin -->|"yes"| node["node:name"]
    builtin -->|"no"| kind{"its form"}
    kind -->|"./, ../ or /"| relative["the file, then for require<br>.js, .json, index.js, index.json<br>and a folder's main"]
    kind -->|"#name"| imports["the package's imports"]
    kind -->|"a bare name"| packages["node_modules folders up to the root:<br>exports with conditions,<br>else main, else index"]
    relative --> file[/"an absolute file path"/]
    imports --> file
    packages --> file
```

- **Absolute paths.** `jsn` gives the compiler the absolute path of the current directory, so a module's path is absolute, as `import.meta.url`, `import.meta.filename`, `__filename` and `require.resolve` show in node. On Windows a path starts with its drive, such as `C:/app/main.js`, and `import_meta_of` in `src/runtime/module-records.zig` gives `import.meta.filename` and `import.meta.dirname` with `\` between folders, `C:\app\main.js` and `C:\app`, as node gives them there. Without it, as in the unit tests, paths stay relative to the entry module's folder.
- **An `import` and a `require` of one file are one module.** The compiler loads each file once, whichever way it is asked for.
- **A specifier that resolves to nothing** fails to compile when an `import` names it, as node fails to link. A `require` of it compiles, and throws node's `MODULE_NOT_FOUND` error when it runs, so a program can catch it.

## Compiling a CommonJS module

A CommonJS module is not an ES module, so the compiler writes an ES module around its source and compiles that, with `__write_wrapper` in `src/lib/commonjs.zig`. The compiler first parses the source inside node's function, `(function (exports, require, module, __filename, __dirname) { ... })`, so a top-level `return` is allowed and a syntax error points at its own line and column. `analyse_tree` then reads the tree for:

- **Requires.** Every `require("...")` with a string literal. The compiler resolves each one at compile time and loads its file, so it is part of the program.
- **Exports.** The names a module assigns to `exports.name`, `module.exports.name` or `module.exports = { ... }`, and `Object.defineProperty(exports, "name", ...)`, the forms node's cjs-module-lexer finds. These become the named exports an ES module can import.
- **`import.meta`**, which is a syntax error in a CommonJS module, as in node.

### Reading the file from disk

The compiler never holds a whole CommonJS module in memory, so a large module compiles in the same small memory as a large ES module. `FramedReader` in `src/lib/framed-reader.zig` is a reader that gives the text before the module (`check_prefix`, or `wrapper_head`), then the module's file as it reads it through a small buffer, with a `#!` line at its start turned into a `//` comment, then the text after it (`check_suffix`, or `wrapper_tail`). The tokenizer reads through it as it reads any file. A CommonJS module's file is read twice: once to check it and find its requires and exports, and once to compile what the compiler writes around it. A `.js` file with no `"type"` is read a third time, first as an ES module to detect its format. An ES module that makes requires with `createRequire` is read again with `esm_require_head` before it.

```mermaid
sequenceDiagram
    participant Compiler
    participant Framed as FramedReader
    participant File as the module's file
    Compiler->>Framed: read
    Framed-->>Compiler: wrapper_head
    loop each buffer of the file
        Framed->>File: read
        File-->>Framed: the next bytes
        Framed-->>Compiler: the bytes, a #! line as //
    end
    Framed-->>Compiler: wrapper_tail, then the end
```

The module the compiler writes looks like this, with the module's own source on the first line, so line numbers in errors stay the module's own:

```js
import __jsn_loader from "node:internal/commonjs";
const __jsn_module = __jsn_loader(import.meta, (__jsn_specifier) => {
  switch (__jsn_specifier) { case "./a.js": return import.require("./a.js"); }
  return -2;
}, function (exports, require, module, __filename, __dirname) { /* the module's source */
});
const __jsn_exports = __jsn_loader.finish(__jsn_module);
export { __jsn_exports as default, __jsn_exports as "module.exports" };
const __jsn_export_0 = __jsn_loader.named(__jsn_exports, "x"); export { __jsn_export_0 as "x" };
```

- **The require table** maps each specifier the compiler found to the index of the module it resolved to. `import.require("...")` is syntax only the compiler can write: it makes a request of the `require` kind, which the linker links like any other, and lowers to `jsn_module_index_number`, the module's index in the program, or -1 when the specifier names no file. It loads nothing and runs nothing.
- **The module's code is a function** the loader runs with `this` undefined: node binds `this` to the module's exports, which it deprecates (DEP0092), and jsn leaves out what node deprecates, as [scope.md](scope.md) lists with the other deprecated parts of `require`, such as `module.parent` and `require.extensions`. The loader keeps the function, so a module whose code threw runs again the next time it is required, as in node.
- **The ES module's own imports** are only the loader, so a CommonJS module's requires run when its code reaches them, in the order node runs them, and not before the module as an ES module's imports would.

## require at run time

`src/node/internal/commonjs.js` is the loader. It is a built-in module only the compiler's own source can import, because its path is `node:internal/commonjs`, which no program can name.

```mermaid
sequenceDiagram
    participant Code as the module's code
    participant Loader as node:internal/commonjs
    participant Native as import.meta.jsn
    participant Runtime as the runtime's module records
    Code->>Loader: require("./b.js")
    Loader->>Loader: the require table gives b's index
    alt b is in the cache
        Loader-->>Code: b's module.exports
    else b is CommonJS
        Loader->>Native: evaluateModule(index)
        Native->>Runtime: evaluate b's ES module now
        Runtime->>Loader: b's wrapper calls the loader, which runs b's code
        Loader-->>Code: b's module.exports
    else b is an ES module or JSON
        Loader->>Native: evaluateModule(index), then requireFacade(index)
        Loader-->>Code: b's namespace, or the JSON value
    end
```

- **`evaluateModule`** evaluates a module that has not run yet, there and then, with the module graph's own evaluation, and gives its namespace. A module that is still running, as in a cycle, gives what it has so far, as node gives the unfinished `module.exports`. An ES module that waits on a top-level `await` throws node's `ERR_REQUIRE_ASYNC_MODULE` error.
- **The cache.** The loader keeps a `Module` for every module `require` has given, by index and in `require.cache` by file name. A module whose code threw is taken out of the cache and out of its parent's `children`, so the next `require` runs it again.
- **A specifier the compiler could not see**, such as `require(name)` with a computed name, is looked for among the modules compiled into the program, the way node looks for a file. It finds a module only when the program also requires or imports it with a literal, because only those files are compiled in.

`moduleCount`, `moduleIndexOf`, `moduleIndexOfPath`, `modulePath`, `evaluateModule` and `requireFacade` are the native functions the loader uses, in `src/runtime/builtins/node-native.zig`, which [node-modules.md](node-modules.md) lists.

### require of an ES module

Node gives a program that requires an ES module its namespace object. When the module has a default export and does not export `__esModule` itself, node adds `__esModule: true`, so code compiled from TypeScript or Babel reads its default export. `create_require_facade` in `src/runtime/module-namespace.zig` makes that object: a namespace object with one more name, `__esModule`, in its place among the names in code unit order, whose value is `true`. An ES module that exports the name `"module.exports"` gives that value instead, as node does.

### createRequire in an ES module

An ES module makes a `require` with `createRequire(import.meta.url)` from `node:module`. The compiler cannot know which call is that `require`, so in an ES module of a program under Node.js rules it looks for every call `require("...")` with a string literal (`required_specifiers` in `src/lib/commonjs.zig`). When it finds one, it puts a require table before the module's source, on its first line, with `esm_require_source`:

```js
import { registerRequires as __jsn_register_requires } from "node:internal/commonjs"; __jsn_register_requires(import.meta, (__jsn_specifier) => { switch (__jsn_specifier) { case "./a.cjs": return import.require("./a.cjs"); } return -2; }); /* the module's source */
```

`createRequire` finds the table by the module's path, so its `require` finds those modules. The compiler writes every module's path with `/` between its folders on every platform, so on Windows the loader turns a `file:///C:/...` URL into `C:/...` and the `\` of a path that `node:path` builds into `/` before it looks a path up. The table is only a map of names to modules, so it changes nothing when a call named `require` is something else.

## What jsn cannot do

[design-flaws.md](design-flaws.md) and [scope.md](scope.md) list these too.

- **Only files the compiler can see are in the program.** A `require` whose specifier is computed at run time finds a module only when another literal specifier brought it in. Node reads such a file from disk when the program runs.
- **No dynamic compilation.** `require` never compiles source text, so a `.js` file written or changed after compiling is not seen, and `module._compile`, `vm` and `eval` are not there.
- **CommonJS code runs in strict mode**, because it is compiled as part of an ES module. Code that relies on sloppy mode, such as a `with` statement or assigning to an undeclared name, fails to compile or throws.
- **Named exports of a CommonJS module** are the names the compiler finds in the forms above. A module that builds its exports another way, such as in a loop, gives only its default export to `import`, as with node's lexer, though node finds a few more forms, such as re-exports through `module.exports = require(...)`.
- **Windows paths** are relative to the entry module's folder, because the compiler does not yet give it the absolute path of the current directory there.

# How imported files work: files, `node_modules` packages and built-in modules

jsn compiles a JavaScript program ahead of time, from its entry file. Every file the program imports or requires — a file beside it, a package in a `node_modules` folder, a JSON file, a TypeScript file, one of jsn's built-in Node.js modules — is found, read and compiled to machine code when the program is compiled, and the generated executable holds that machine code. The executable holds no module source text, no compiler code and no loader that reads files when the program runs, so a program runs the same with its source files and `node_modules` folders absent. This doc explains how a specifier finds a file, how each file's format is decided, which files are compiled in, how `import`, `require` and `import()` meet, and what jsn cannot do that node can.

The examples in [examples/module-formats](../examples/module-formats) check the file, package and format rules against node v26, with [test-module-formats.sh](../scripts/test-module-formats.md), and [examples/node/module](../examples/node/module) checks `node:module` and the other native built-in modules, with [test-node-module.sh](../scripts/test-node-module.md). [node-modules.md](node-modules.md) lists the built-in modules jsn gives and explains how each one is implemented, and [language.md](language.md) gives the grammar of ES modules and TypeScript.

## Two kinds of bare name

A specifier with no `./`, `../` or `/` at its start is a bare specifier, and it names one of two different things. Keeping them apart matters, because only one of them is a file in the program's folders:

| Bare specifier | What it names | Where it comes from |
| --- | --- | --- |
| `conditions`, `@scope/tool`, `patterns/features/alpha.js` | A package: files in a `node_modules` folder, read from disk when the program is compiled. | The program's own folders, as an `npm install` leaves them. |
| `node:path`, `path`, `node:util/types` | A built-in Node.js module: part of jsn's standard library, with no file in the program's folders. | jsn itself, linked into the executable as machine code. [node-modules.md](node-modules.md) lists the ones jsn gives. |

A bare name that jsn gives as a built-in module, such as `path`, always names the built-in module, never a package of that name in `node_modules`, as in node. A bare name jsn gives no built-in module for, such as `conditions`, is looked for as a package. The `node:` form names a built-in module only: `node:no-such-module` names no package and is not found. `isBuiltin` and `builtinModules` from `node:module` list node's built-in names, including ones jsn does not give, such as `fs`; importing or requiring one of those fails, as [What jsn cannot do](#what-jsn-cannot-do) gives.

## How a specifier finds a file

Resolution happens at compile time, in `resolve` in `src/lib/module-resolver.zig`, for every specifier the compiler can see: a static `import` or `export ... from`, an `import("...")` with a string literal, a `require("...")` with a string literal in a CommonJS module, and a `require("...")` with a string literal in an ES module, which is how a `require` made with `createRequire` finds its modules. The form of the request decides two things: the conditions a package's `"exports"` and `"imports"` are read with — `import`, `export ... from` and `import()` use `node`, `import`, `module-sync` and `default`, and `require` uses `node`, `require`, `module-sync` and `default` — and whether the resolver tries other file names when the one named is absent, which only `require` does.

```mermaid
flowchart TD
    specifier[/"a specifier the compiler can see"/] --> builtin{"a built-in module<br>jsn gives, as node:name<br>or the bare name?"}
    builtin -->|"yes"| built["the built-in module,<br>identity node:name"]
    builtin -->|"no"| form{"its form"}
    form -->|"./, ../, /, . or .."| path["a path from the importing<br>file's folder, or absolute"]
    form -->|"#name"| imports["the nearest package.json's<br>imports map"]
    form -->|"a bare name"| self{"the nearest package.json<br>has that name and exports?"}
    self -->|"yes"| exports["its exports map"]
    self -->|"no"| modules["node_modules folders,<br>the importing file's folder<br>then each folder above it"]
    modules --> package["the package folder:<br>exports map, else main,<br>else index, else the file named"]
    path --> trials{"asked for with require?"}
    imports --> file[/"one file, by its resolved path"/]
    exports --> file
    package --> file
    trials -->|"no: import or import()"| exact["the file exactly as named"]
    trials -->|"yes"| tried["the file, then .js and .json<br>added, then a folder's<br>main and index files"]
    exact --> file
    tried --> file
    built --> compile["compiled to machine code<br>once, when reachable"]
    file --> format["its format decided,<br>then compiled to machine code once"]
    compile --> binary[/"the generated executable:<br>each module's machine code,<br>the standard library and runtime<br>library linked in, no source text,<br>no compiler code"/]
    format --> binary
```

| Specifier form | `import`, `export ... from`, `import("...")` | `require("...")` |
| --- | --- | --- |
| `./helper.js`, `../lib/helper.js` | The file exactly as named, from the importing file's folder. The extension is part of the name: `./helper` does not find `helper.js`, and `./shapes` does not find `shapes/index.js`. | The file as named, then with `.js` and `.json` added, then as a folder: its `package.json` `"main"`, then `index.js`, then `index.json`. So `require("./counter")` and `require("./shapes")` work. |
| `/app/lib/helper.js` | That absolute file, exactly as named. | That absolute path, with the same trials as a relative path. |
| `#internal`, `#features/featured` | Through the `"imports"` map of the nearest `package.json`, as the next section gives. | The same map, read with the `require` conditions. |
| `conditions`, `@scope/tool` | A package in `node_modules`, or the program's own package naming itself, as the next section gives. | The same, read with the `require` conditions, and with the file trials above where no `"exports"` map applies. |
| `conditions/extra`, `patterns/features/alpha.js` | A subpath of a package: through its `"exports"` map when it has one, and otherwise the file of that name in the package folder, exactly as named. | The same, with the file trials where no `"exports"` map applies. |
| `node:path`, `path` | The built-in module, when jsn gives one of that name. | The same built-in module. |
| `node:no-such-module` | Not found: the compile fails. | Not found: `require` throws an error with the code `ERR_UNKNOWN_BUILTIN_MODULE` when it runs. |
| `file:///app/helper.js` | The file of the URL. | Not found, as in node: `require` takes no URL. |
| `data:text/javascript,...`, `data:application/json,...` | The module the URL holds, as [URL specifiers](#url-specifiers) gives. | Not found. |
| `https://example.com/a.js` | Not found: node loads no such URL, and gives the code `ERR_UNSUPPORTED_ESM_URL_SCHEME`. | Not found. |

A specifier that resolves to no file is handled by how it was asked for. A static `import` or `export ... from` of a missing file fails the compile, at the specifier, as node fails to link. A literal `require` or `import()` of a missing file compiles, and fails when it runs — `require` throws node's `MODULE_NOT_FOUND` error, with its require stack, and `import()` gives a promise that rejects with the error of node's loader, such as `ERR_MODULE_NOT_FOUND` — so a program can catch either. A file that is found but has a syntax error, or imports a name its target does not export, fails the compile however it was asked for, including when only `require` or `import()` names it, because every compiled module is linked when the program is compiled.

Paths in the executable are the absolute paths of the files as they were when the program was compiled, when the compiler knows the folder it compiles in, as `import.meta.url`, `import.meta.filename`, `import.meta.dirname`, `__filename`, `__dirname` and `require.resolve` show. The program holds a module path with `/` between its folders on every platform. On Windows the path starts with its drive, such as `C:/app/main.js`, or its server and share, such as `//server/share/main.js` (`root_length`, `dirname` and `resolve_path` in `module-resolver.zig`), and `import.meta.filename`, `import.meta.dirname`, `__filename` and `__dirname` give it with `\`, `C:\app\main.js` and `C:\app`, as node gives them there (`file_name_value` in `module-records.zig`). The entry file's path may be typed with either.

### URL specifiers

An `import` reads a specifier as node does, as a URL: one that starts with `/`, `./` or `../` is a URL relative to the importing module's, so `./%68elper.js` names `helper.js`, and one that parses as a URL alone is that URL. `__resolve_url` in `module-resolver.zig` does this with the runtime's own URL parser, `node-url-parser.zig`, which the compiler gets through `src/runtime/url-syntax.zig`, and turns a `file:` URL into its path (`file_url_path`) as node's `fileURLToPath` does.

A query and a fragment are no part of the file's name, and make a module of their own, as in node's loader, which keeps a module for each URL: `./a.js`, `./a.js?1` and `./a.js#b` run `a.js` three times, each with its own `import.meta.url` and exports. The compiler compiles the file once for each. The key of a module (`__compile_module_key` in `compiler.zig`) is its path, then a zero byte and the query and fragment, when it has either, then another zero byte and the `type` import attribute, for a TypeScript file with one. The linker writes what follows the path into the module's record, where `url_suffix_of` and `import_type_of` in `program-info.zig` read it, and `index_of_url` in `module-records.zig` finds the module of a URL worked out as the program runs. A CommonJS file runs once, as in node, whose CommonJS loader knows only files: each query and fragment gives a namespace of its own around the one `module.exports` (`__compile_lower_alias`). `require` reads no query. [queries.js](../examples/modules/url-specifiers/queries.js) checks this against node.

A `data:` URL holds a module's text, in percent escapes or base64. The module's path is the URL as it stands, so two imports of one URL give one module, and `import.meta.url` is the URL. `src/runtime/data-url.zig`, which the compiler and the runtime share, reads the type and the text as `lib/internal/modules/esm/load.js` and `get_format.js` do: `text/javascript` is an ES module, `application/json` is JSON, which needs `with { type: "json" }`, and any other type is refused with `ERR_UNKNOWN_MODULE_FORMAT`. A module in a `data:` URL can import built-in modules and other URLs with a scheme; a relative path or a package name has nothing to start from there, and is refused with `ERR_UNSUPPORTED_RESOLVE_REQUEST`. [examples/modules/url-specifiers](../examples/modules/url-specifiers) checks both against node, and `scripts/test-modules-symbolic-links.sh` a `file:` URL written out in the program.

## Packages in `node_modules`

`jsn install` puts packages there, as [package-manager.md](package-manager.md) explains, and so do npm and other package managers. This section explains how the compiler finds what is in them.

A bare specifier's first part is the package name — `conditions`, or `@scope/tool` for a scoped package, whose name is the scope and the part after it — and the rest is a subpath, `.` for the package itself or `./extra` for `conditions/extra`. The compiler looks for the package in the `node_modules` folder of the importing file's folder, then in the `node_modules` folder of each folder above it, up to the root, and takes the nearest package folder, so a package's own dependencies in its own `node_modules` folder win over the program's, as in node. A nearest package whose `"exports"` or `"main"` gives no file for the subpath ends the search: a package of the same name further up is not read. A folder named `node_modules` is passed over as a place to look inside for another `node_modules` folder. Only the files of a package that the program reaches are compiled in; the rest of the package folder is not read into the executable.

What a package gives for a subpath depends on its `package.json`:

- **`"exports"`.** When the package has an `"exports"` field, it decides every subpath, and a subpath it does not export is not found, even when a file of that name is in the folder. The field is a string for the package itself, an object keyed by conditions, or an object keyed by subpaths such as `"."` and `"./extra"`, whose values are strings, condition objects, arrays of those, or `null`, which blocks the subpath. A key with a `*`, such as `"./features/*.js"`, is a pattern: the part of the subpath the `*` stands for is put in the `*` of the target, and of the patterns that match, the one with the longest part before its `*` wins. A condition object is read in the order its keys are written, and the first key that is one of the request's conditions gives the target, so `{"import": "./dist/index.mjs", "require": "./dist/index.cjs"}` gives an ES module to `import` and a CommonJS module to `require`, and the two are two modules of the program. A target is a path in the package starting with `./`.
- **`"main"` and `index`.** With no `"exports"`, the package itself is the file its `"main"` names — tried as a file, with `.js` and `.json` added, then as a folder's index file — or, with no `"main"`, its `index.js` or `index.json`. A package folder with no `package.json` at all gives its index file the same way. A `"main"` that names no file gives no file: node falls back to the index file there, which it deprecates (DEP0128), and jsn leaves out what node deprecates, as [scope.md](scope.md) lists. A subpath with no `"exports"` is a file in the package folder, with `require`'s trials when required.
- **A package that names itself.** When the nearest `package.json` above the importing file has a `"name"` and an `"exports"` field, a bare specifier of that name resolves through its own `"exports"`, so a program or package imports its own files by its package name, as `app/lib` does in the examples. Without `"exports"`, its own name is looked for in `node_modules` like any other.
- **`"imports"`.** A specifier starting with `#` resolves through the `"imports"` field of the nearest `package.json` above the importing file, with the same condition objects, patterns, arrays and `null` blocking as `"exports"`. Its target is a path in the package starting with `./`, or a bare specifier, which then resolves as a package or a built-in module, so `"#conditions": "conditions"` gives the `conditions` package. A `#` name the map does not give is not found.

The conditions are fixed: `node`, `import` or `require`, `module-sync` and `default`. There is no way to add a condition of the program's own, such as `development` or `types`, and a `package.json` field other than `"name"`, `"type"`, `"main"`, `"exports"` and `"imports"` takes no part in resolution, so `"module"`, `"browser"` and `"types"` are ignored. A `package.json` that is not valid JSON is read as a package with no fields. `tsconfig.json` paths take no part either: a TypeScript program names each file by a specifier that resolves by the rules above.

## Deciding a file's format

Every file the program reaches is an ES module, a CommonJS module or a JSON file, decided by `format_of_extension` and `package_type` in `src/lib/module-resolver.zig` and, where the syntax decides, by `__compile_lower_detected` in `src/lib/compiler.zig`. The entry file is decided by the same rules. A built-in module is an ES module.

```mermaid
flowchart TD
    file[/"a file the program reaches"/] --> extension{"its extension"}
    extension -->|".mjs, .mts"| esm["ES module"]
    extension -->|".cjs, .cts"| cjs["CommonJS module"]
    extension -->|".json"| json["JSON"]
    extension -->|".js, .ts, .tsx,<br>another extension, or none"| scope{"the nearest package.json's type"}
    scope -->|"module"| esm
    scope -->|"commonjs"| cjs
    scope -->|"none, or no package.json"| detect{"parses as an ES module with<br>import, export or import.meta?"}
    detect -->|"yes"| esm
    detect -->|"no, and valid CommonJS"| cjs
    detect -->|"not valid CommonJS,<br>valid as an ES module"| esm
    detect -->|"valid as neither"| error["the ES module's syntax error"]
```

- **`.mjs`, `.cjs` and `.json`** decide the format whatever the nearest `package.json` holds, so an `.mjs` entry in a CommonJS folder is an ES module and a `.cjs` entry in an ES module folder is CommonJS. `.mts` and `.cts` decide it the same way for TypeScript. A module may start with a `#!` line in either format.
- **`.js`** follows the `"type"` of the nearest `package.json` above it: `"module"` for an ES module, `"commonjs"` for CommonJS. The search stops at a `node_modules` folder, so a package's own `package.json` decides its files. The `.js` files of `examples/` are ES modules because `examples/package.json` holds `"type": "module"`.
- **Syntax detection.** A `.js` file whose nearest `package.json` has no `"type"`, or with no `package.json` above it, is read from its syntax, as node reads it: an ES module when it parses as one and holds an `import` or `export` declaration or `import.meta`, CommonJS when it is valid CommonJS, and an ES module when it is valid only as one, as a file with a top-level `await` is. A file that is valid as neither fails to compile with the ES module reading's syntax error. A `require` call or an `import()` alone does not make a file an ES module.
- **JSON.** A `.json` file's value is its module's one export, the default export, written `import data from "./data.json" with { type: "json" }` in an ES module and `require("./data.json")` in CommonJS, with no attribute. Every import and require of the file gives the same value, and a change to it is seen by each of them, as in node.
- **Other data files.** A `.yaml`, `.toml`, `.csv` or other data file gives its value the same way, as [data-imports.md](data-imports.md) explains.
- **TypeScript.** A file ending in `.ts`, `.mts`, `.cts` or `.tsx` is read by the TypeScript parser and its types are erased, as [language.md](language.md#the-typescript-grammar) gives. An `.mts` file is an ES module, a `.cts` file is CommonJS, and the format of a `.ts` or `.tsx` file is decided as a `.js` file's is. A TypeScript file decided as CommonJS is wrapped like a CommonJS module, its types are erased in the check and in the wrapped module alike, and it may hold `import type`, `export type`, `export interface` and `export declare` at its top level, as in node, since nothing is left of them. A `.ts` file with those and no other import or export is CommonJS when no `"type"` says otherwise. A specifier names a TypeScript file by its real extension, such as `./helper.ts`: `./helper.js` does not find `helper.ts`, and no extension is rewritten. An `import type`, and an import whose named bindings are all marked `type`, is erased and its specifier is never resolved, so the file it names is not loaded or compiled in; an import whose bindings are used only as types but not marked `type` is kept and its file is compiled in and runs, as in node.
- **Other extensions.** node's ES module loader knows no format for another extension, such as `.txt`, so an `import` of such a file is refused, with a compile error for a static one and node's `ERR_UNKNOWN_FILE_EXTENSION` for an `import()` when it runs (`unknown_extension` in `src/runtime/data-url.zig`, which the compiler and the runtime share). `.jsx` and `.tsx`, which node does not load, count as known. `require`, and a program's entry file, take a file with any extension, and one with no extension or an unknown one is decided as a `.js` file is. There is no loader for a native addon: a `.node` file is read as JavaScript or TypeScript text and fails to compile.

## Which files are compiled in

The compiler loads the entry file, then every file it reaches, directly or through other files, in parallel, and compiles each one once. A file is reached when a module the program already holds names it with a specifier the compiler can see:

- a static `import` or `export ... from`;
- an `import("...")` with a string literal, in any module;
- a `require("...")` with a string literal in a CommonJS module;
- a `require("...")` with a string literal in an ES module, which a `require` made with `createRequire` then finds;
- a built-in module's own dependencies, and the built-in modules that define the globals a module's code names, such as `Buffer` or `process`.

A literal specifier counts wherever it stands, in dead code or a nested function, and a `require("...")` call counts by its name, whether or not `require` there is the module's own. A specifier computed at run time, such as `require(name)` or `` import(`./${name}.js`) ``, brings no file in, and neither does a literal in `require.resolve("...")` or `import.meta.resolve("...")`, which give the path or the URL of a file whether the program holds it or not. So a file that only a computed specifier names, a file in a package that no reached module names, and a file beside the entry that no module names are absent from the executable, and changing or deleting them after compiling changes no run of the program.

Each reached file is compiled once, by its resolved path, and each specifier that resolves to that path names the one module: an `import`, a `require`, an `import()` and a `createRequire` require of one file give the one module, with one evaluation and the values each form gives for it, as the next section gives. Two spellings of a path that normalize to the same path, such as `./lib/../helper.js` and `./helper.js`, are the one module. A module's path is that of its real file, as in node: the compiler follows the symbolic links in each path it loads (`real_path` of the `FileOpener`, `__run_real_path_callback` in `main.zig`) before it looks for a `package.json`, and a specifier worked out as the program runs is followed in the same way when no module has the path it gives (`index_of_path` in `module-records.zig`). On Windows `follow_links` in `main.zig` goes through the path part by part, as node's `fs.realpathSync` does, because the system's own call would also change the drive, the short names and the case that node keeps. It asks the system about each folder once (`PlainFolders`), as node's cache of real paths does. An absolute path in a program whose paths are relative becomes relative too (`__compile_real_path`), so a file named both ways is one module. So a file reached through a link and through its own path is one module, and `import.meta.url`, `__filename` and `require.resolve` name the real file. `scripts/test-modules-symbolic-links.sh` checks this against node.

Each module is lowered and turned into machine code by the backends, as [how-it-works.md](how-it-works.md) explains, and the linker places every module's machine code in the executable with a table of the modules, their paths, their exports and the modules each one imports statically. The standard library and runtime are compiled on their own into a library image for each processor, `jsn-runtime-x86_64` and `jsn-runtime-aarch64`, and both images are built into the compiler. When jsn compiles a program it takes the image for the target processor from its own file, and the linker links that one library into the generated executable, so the executable holds the program's compiled modules alongside the runtime that gives them their values, memory, built-ins and event loop. No parser, lowering, code generation, linker or command-line code is in the executable, and no module's source text is: what remains of a module is its machine code, its data, its path and its export names.

## How `import`, `require` and `import()` meet

|  | An ES module | A CommonJS module | A JSON file | A built-in module |
| --- | --- | --- | --- | --- |
| `import` | Its bindings, live: an importer reads the exporter's current value, and a read of a `let`, `const` or `class` binding before its declaration runs throws a `ReferenceError`. A missing or ambiguous export fails the compile. | The default export is `module.exports`. The namespace holds `default`, `"module.exports"` with the same value, and each named export the compiler finds in the module's source, as below. Importing a name the compiler did not find fails the compile. | The default export is the JSON value, and the namespace holds only `default`. | Its bindings, as an ES module's. `node:path` and `path` are the one module. |
| `require` | Its namespace object. When the module has a default export and does not export `__esModule` itself, the object holds `__esModule: true` as well, so code compiled from TypeScript or Babel reads its default export. A module that exports `"module.exports"` gives that value instead. | `module.exports`, the same object an `import` gives as its default export. | The JSON value, the same value an `import` gives. | Its default export, the same value an `import` gives as its default. |
| `import()` | A promise for its namespace, the same namespace object a static `import * as` gives. | A promise for its namespace, with `default` and `"module.exports"` holding `module.exports`. | A promise for a namespace holding only `default`, the JSON value. | A promise for its namespace. |

### `import` of a CommonJS module

The compiler finds a CommonJS module's named exports in its source with a port of the lexer node v26 uses, merve, the C++ form of cjs-module-lexer, in `src/lib/cjs-lexer.zig`. It reads the text of the module, not its syntax tree, through a window of at most 256 KiB (`Text`), so its memory does not grow with the module, and finds just what node finds: `exports.name = ...`, `module.exports.name = ...`, `exports["name"] = ...`, `Object.defineProperty(exports, "name", ...)` with a `value` or one of the getters it knows, the names at the start of an object literal in `module.exports = { ... }`, up to the first property it cannot read, and the forms in which TypeScript and Babel write `export * from`. A module that gives another module's exports, with `module.exports = require("./other.js")`, `...require("./other.js")` or one of those `export *` forms, has that module's names too, found by reading it in turn, as node's `cjsPreparseModuleExports` does (`__compile_find_export_names` in `compiler.zig`). In a TypeScript module the lexer reads the text with the types blanked out, as node's type stripping leaves it: the TypeScript parser notes the range of each part it erases (`erased_ranges` in `commonjs.zig`). Each named export's value is read from `module.exports` once, when the module finishes evaluating, so a later change to `module.exports.name` is seen through the default export and not through the named import. A module that builds its exports another way, such as in a loop, gives only its default export and `"module.exports"` to `import`, and importing a name from it fails to compile, as it fails to link in node. [examples/module-formats/named-exports](../examples/module-formats/named-exports) checks the forms against node.

### `require` of an ES module

`require` evaluates the ES module and the modules it imports statically, there and then, and gives its namespace, with `__esModule` added as the table gives. `create_require_facade` in `src/runtime/module-namespace.zig` makes that object: a namespace object with one more name, `__esModule`, in its place among the names in code unit order, whose value is `true`. An ES module whose graph waits on a top-level `await` cannot be required: `require` throws an `Error` with node's message for that case, `require() cannot be used on an ESM graph with top-level await`. An ES module that is still evaluating, as in a cycle that comes back through `require`, gives its namespace as it stands.

### `createRequire` in an ES module

An ES module makes a `require` with `createRequire(import.meta.url)` from `node:module`. The compiler cannot tell which call is that `require`, so it records every `require("...")` call with a string literal in the module and compiles in the file each one names, resolved as a `require` resolves. When the module evaluates, it registers that table of specifiers to modules, and `createRequire` for the module's own file finds it, so its `require` gives those modules, with the identity the table above gives. A `createRequire` for another file, and a specifier the table does not hold, is looked for among the compiled modules at run time, as a computed specifier is. The made `require` holds `resolve`, `cache` and `main` as a CommonJS module's does; `require.main` is the entry module when the entry is CommonJS, and `undefined` when it is an ES module.

### `import()` and computed specifiers

An `import("...")` with a string literal names a module compiled into the program by its index. It evaluates the module when the `import()` runs, not before, and gives a promise for its namespace; a module that throws, or whose top-level `await` rejects, gives a promise that rejects with the same value each time, and a module that cannot be loaded or linked, or a specifier that names no file, gives one that rejects with a new error each time. A second `import()` of one module gives the same namespace object, and the module evaluates once.

A computed specifier finds a module only among the modules compiled into the program:

- **`require(name)`.** The name is resolved as node's CommonJS loader resolves it (`resolve_at_run_time` in `node-commonjs.zig`, and `find_required` in `module-resolution.zig`, which runs the port of `Module._resolveFilename` in `node-cjs-resolve.zig`): a built-in name gives that built-in module; a path is tried as it stands, with `.js`, `.json` and `.node` added, and as a folder, with the `"main"` of its `package.json` and its index files; a bare name goes through the package's own name, `"exports"` and `"main"` in each `node_modules` folder above, and a `#` name through `"imports"`. A name that names no file throws node's error, `MODULE_NOT_FOUND` with the require stack or that of the `package.json` field, and `ERR_UNKNOWN_BUILTIN_MODULE` for a `node:` name. One that names a file the program does not hold throws an `EvalError`. `require.resolve` gives the file's path whether the program holds it or not, and looks in the folders of its `paths` option when it is given. [examples/module-formats/computed-requires](../examples/module-formats/computed-requires) checks this against node.
- **`import(name)`.** The name is resolved as node resolves it, a URL, a package's `"exports"`, `"imports"` and `"main"` included, with the `package.json` files as they are when the program runs, and it finds the compiled module at the path or URL that gives. A name that resolves to nothing rejects with node's error, with node's hint where it has one, and a name of a file the program does not hold rejects with an `EvalError`. [examples/module-formats/computed-packages](../examples/module-formats/computed-packages) checks this against node, and [runtime-abi.md](runtime-abi.md#import) explains the code.

The resolver is in a program only when its code may need it: `resolves_names` in `commonjs.zig` reads each module's syntax tree for a computed specifier, `import.meta.resolve`, `createRequire`, `findPackageJSON`, and any use of `require`, `module` or `import.meta` that could reach one of them, and `linker.zig` then keeps the resolver (`module_resolution_symbol`). Such a program also holds the `package.json` files of its modules, as JSON modules (`__compile_queue_package_files` in `compiler.zig`): the nearest one to each file, and for a file in a package each one up to its `node_modules` folder. The resolver reads those first, and looks on the disk for any other file, so a program copied to a computer without its source finds its modules all the same.

Node reads a file from disk for either form when the program runs; jsn reads no module's text then, so a computed specifier works only for a module a literal specifier also brought in.

### Evaluation order and cycles

Static imports evaluate depth first, in the order each module declares them, before the module that imports them, and each module evaluates once. A cycle of ES modules gives each module the others' bindings as they stand: hoisted functions are there, and a `let`, `const` or `class` binding read before its declaration runs throws a `ReferenceError`. A module with a top-level `await` evaluates asynchronously, and the modules that import it wait for it, as [async.md](async.md) explains.

A CommonJS module's requires are not static imports. Its code runs when it is first required, or, when an ES module imports it, as part of that import's evaluation, before the importing module's code; each `require` inside it evaluates its target when the call runs, in the order the code reaches them. In a cycle of requires, a module that is still running gives its `module.exports` as it stands at that point, the same object, so properties added later are seen by the module that holds it, and a later `module.exports = ...` replacement is not. A module whose code throws is taken out of the cache and out of its parent's `children`, and the next `require` of it runs its code again. An ES module or JSON file whose evaluation throws keeps its error: a later `import()` rejects with it and a later `require` throws it.

## Compiling a CommonJS module

A CommonJS module is compiled as an ES module the compiler writes around its source, with `__write_wrapper` in `src/lib/commonjs.zig`. The compiler first parses the source inside node's function, `(function (exports, require, module, __filename, __dirname) { ... })`, so a top-level `return` is allowed and a syntax error points at its own line and column. `analyse_tree` then reads the tree for the literal `require` specifiers and `import.meta`, which is a syntax error in a CommonJS module, as in node, and `cjs-lexer.zig` reads the text for the exported names, as [above](#import-of-a-commonjs-module).

The compiler never holds a whole CommonJS module in memory. `FramedReader` in `src/lib/framed-reader.zig` gives the text before the module, then the module's file as it reads it through a small buffer, with a `#!` line at its start turned into a `//` comment, then the text after it, and the tokenizer reads through it as it reads any file. A CommonJS module's file is read twice: once to check it and find its requires and exports, and once to compile what the compiler writes around it. A file whose format its syntax decides is read first as an ES module as well, and an ES module with literal `require` calls is read again with its require table before it.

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

- **The require table** maps each specifier the compiler found to the index of the module it resolved to. `import.require("...")` is syntax only the compiler can write: it makes a request of the `require` kind, which the linker links like any other, and lowers to the module's index in the program, or -1 when the specifier names no file. It loads and runs no module.
- **The module's code is a function** the loader runs with `this` undefined: node binds `this` to the module's exports, which it deprecates (DEP0092), and jsn leaves out what node deprecates, as [scope.md](scope.md) lists with the other deprecated parts of `require`, such as `module.parent` and `require.extensions`. The loader keeps the function, so a module whose code threw runs again the next time it is required.
- **The written module's own imports** are only the loader, so a CommonJS module's requires run when its code reaches them, and not before the module as an ES module's imports would.
- **The loader** is the internal built-in module `node:internal/commonjs`, which only the source the compiler writes and jsn's own built-in modules can import; a program that names it does not compile, and `require` of it throws `ERR_UNKNOWN_BUILTIN_MODULE`. It holds the `Module` objects, the cache and the making of each module's `require`, and it evaluates a required module through the runtime's module records, by index. [node-modules.md](node-modules.md) explains the built-in modules around it.

A CommonJS module holds `require`, `module`, `exports`, `__filename` and `__dirname`, with `module.exports` replaced or added to, `module.id`, `module.filename`, `module.path`, `module.paths`, `module.loaded` and `module.children`, and `require.resolve`, `require.resolve.paths`, `require.cache` and `require.main`. `require.cache` holds a `Module` for each CommonJS module that has run and for each ES module or JSON file `require` has given, by file name; a built-in module is not in it. `require.resolve` gives the file name a specifier resolves to, or the specifier itself for a built-in module, and throws `MODULE_NOT_FOUND` for a specifier that names no file. CommonJS code is non-strict code unless it says "use strict", as in node, though it is compiled as part of an ES module: the parser reads the body of the function the module is wrapped in as non-strict code, as [strict-mode.md](strict-mode.md) explains, with what is not done yet, such as the `with` statement.

## What jsn cannot do

[design-flaws.md](design-flaws.md) and [scope.md](scope.md) list these too.

- **Only files the compiler can see are in the program.** A computed `require` or `import()` finds a module only in the forms [above](#import-and-computed-specifiers), and only when a literal specifier brought it in. Node reads such a file from disk when the program runs, through `node_modules` and `package.json` files as they stand then.
- **No module is read when the program runs.** A `.js` file written or changed after compiling is not seen, `require` compiles no source text, and `module._compile`, `vm` and `eval` are absent. There is no loader to extend: `require.extensions` and `Module._extensions` are absent, and a `.node` native addon is not loaded.
- **A syntax or link error in any reached file fails the compile**, including a file only `require` or `import()` names, where node reports it when the file is loaded. A missing file named only by `require` or `import()` is the exception: it fails when the call runs.
- **Built-in modules jsn does not give are absent**, such as `node:tls`, though `builtinModules` lists node's names and `isBuiltin` gives `true` for them. Importing one fails to compile, `require("node:tls")` throws `ERR_UNKNOWN_BUILTIN_MODULE`, and `require("tls")` throws `MODULE_NOT_FOUND` unless a package of that name is compiled in. [node-modules.md](node-modules.md) lists the ones jsn gives.
- **TypeScript files are found only by their real names.** `./helper.js` does not find `helper.ts`, and `tsconfig.json` paths and conditions such as `types` take no part in resolution.
- **A query, a fragment or a `type` worked out as the program runs names only a module the program holds.** Node runs an ES module again for each new URL and, in TypeScript, for each new `type`. `import("./a.js?" + number)` of a file the program holds under another URL gives an `EvalError` in jsn.
- **node's global folders are not looked in**: the folders of `NODE_PATH`, `~/.node_modules`, `~/.node_libraries` and `lib/node` beside node's own `bin`, where node's `require` looks last.
- **A custom condition is absent**: no option gives a program conditions of its own, as node's `--conditions` does.

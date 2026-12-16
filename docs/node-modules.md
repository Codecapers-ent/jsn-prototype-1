# Built-in Node.js modules

jsn gives some of node's built-in modules, such as `node:path`, to a program that imports them. Each one is a JavaScript module in `src/node`, which jsn compiles into the program ahead of time like any other module of the program. The executable holds only the built-in modules the program imports, as machine code, and no source text. This doc explains how a specifier reaches one of these modules, how a module calls into the runtime for what JavaScript cannot do, and what a person adding a module must know.

| Module | Source | What it gives |
| --- | --- | --- |
| `node:module` | `src/node/module.js` | `createRequire`, `isBuiltin`, `builtinModules` and `Module`, from the CommonJS loader, as [module-formats.md](module-formats.md) explains. |
| `node:path` | `src/node/path.js` | Every function of node's `path`, for POSIX and Windows paths, with `path.posix` and `path.win32`. |
| `node:path/posix` | `src/node/path-posix.js` | `path.posix` as a module. |
| `node:path/win32` | `src/node/path-win32.js` | `path.win32` as a module. |
| `node:punycode` | `src/node/punycode.js` | `encode`, `decode`, `toASCII`, `toUnicode`, `ucs2` and `version`. |
| `node:querystring` | `src/node/querystring.js` | `parse`, `stringify`, `escape`, `unescape`, `unescapeBuffer`, and `decode` and `encode` as other names for `parse` and `stringify`. |

## From a specifier to a module

```mermaid
flowchart LR
    specifier[/"import ... from 'node:path'<br>or 'path'"/] --> resolve["__compile_resolve_specifier<br>in compiler.zig"]
    resolve -->|"a built-in name"| builtin["module path node:path"]
    resolve -->|"anything else"| file["a file path,<br>with ./ kept before node:"]
    builtin --> open["open_module<br>reads the embedded source"]
    file --> disk["the file opener<br>reads the disk"]
    open --> pipeline["tokenizer, parser,<br>lowering, backend"]
    disk --> pipeline
```

- **The table.** `src/lib/node-modules.zig` lists every built-in module by name, such as `path` or `path/posix`, with its source, which `@embedFile` builds into the compiler. So the compiler carries the modules, and a program needs no files beside it.
- **Resolving.** `__compile_resolve_specifier` in `compiler.zig` resolves every specifier of every `import`, `export ... from` and `import()` with a string literal. A specifier that names a built-in module, as `node:<name>` or as the bare `<name>` as node allows, resolves to the module path `node:<name>`, whatever module imports it. So every import of `node:path` or `path` in a program is the same module, loaded once. A specifier with the `node:` scheme and a name jsn has no module for resolves as a file path and fails as a missing file, as does a bare name jsn has no module for.
- **Files named like a module.** A file path that resolves to something starting with `node:`, such as `./node:path`, keeps its leading `./`, so a file is never read as a built-in module.
- **Opening.** `open_module` and `close_module` in `compiler.zig` stand in front of the file opener: for a `node:` path they hand the tokenizer a fixed reader over the embedded source, and for any other path they call the file opener as before. From there a built-in module goes through the same stages as the program's own modules, in a load worker, as [how-it-works.md](how-it-works.md) explains.
- **Imports between built-in modules.** A built-in module imports another by its `node:` specifier, such as `node:path/posix` importing `node:path`.

A built-in module is an ordinary module of the program from then on: it has a place in the load order, its own functions and environment, and the module linker links its imports and exports like any other. Its path, `node:path`, is what an error message or a stack would name.

## Native functions: import.meta.jsn

Most of a module such as `node:path` is plain JavaScript. What JavaScript cannot do, such as reading the current directory, comes from native functions in the runtime. A built-in module reaches them as `import.meta.jsn`:

- `import_meta_of` in `src/runtime/module-records.zig` makes a module's `import.meta` object the first time the module reads it. When the module's path starts with `node:`, it adds a `jsn` property, an object that `create_native_object` in `src/runtime/builtins/node-native.zig` makes.
- The program's own modules have no such property, because their paths never start with `node:`. A program can import a built-in module, but the module never hands `import.meta.jsn` on.

The native object has a null prototype and these members:

| Member | What it gives |
| --- | --- |
| `cwd()` | The absolute path of the current directory, as `process.cwd()` gives it, from `current_directory` in the platform layer: `getcwd` on Linux and macOS, `GetCurrentDirectoryW` on Windows, converted to WTF-8. When the system cannot give it, it throws node's `ENOENT: no such file or directory, uv_cwd` error. |
| `platform` | The operating system as `process.platform` names it: `linux`, `darwin` or `win32`. |
| `moduleCount()` | How many modules the program has. |
| `moduleIndexOf(meta)` | The index of the module whose `import.meta` object `meta` is, or -1. |
| `moduleIndexOfPath(path)` | The index of the module at `path`, such as `/app/a.js` or `node:path`, or -1. |
| `modulePath(index)` | The path of module `index`. It throws a `TypeError` for an index that names no module, as the next two do. |
| `evaluateModule(index)` | Evaluates module `index` now if it has not run, and gives its namespace, or throws what its evaluation threw. It throws node's `ERR_REQUIRE_ASYNC_MODULE` error for a module that waits on a top-level `await`. |
| `requireFacade(index)` | What `require` gives for ES module `index`: its namespace, with `__esModule` added when it has a default export. |

The module functions are for the CommonJS loader, [module-formats.md](module-formats.md) explains how it uses them.

## Internal modules

`src/lib/node-modules.zig` marks some modules internal, such as `node:internal/commonjs`, the CommonJS loader. Only source the compiler writes itself, the wrapper around a CommonJS module and the require table of an ES module, can import one, so a program that names `node:internal/commonjs` gets a missing module, as in node. Built-in modules can import them too.

None of these compile or run code from text, so the rule against dynamic compilation in [scope.md](scope.md) holds for the built-in modules as for the rest of jsn.

## node:path

`src/node/path.js` is node's own `lib/path.js` from v26.15.0, kept with its copyright notice, so every function gives node's result, also for empty strings, repeated separators, `..` above the root, drive letters, UNC shares and Windows device names such as `CON`. Node's code calls JavaScript's built-ins through `primordials`, copies of them that a program cannot change, such as `StringPrototypeSlice(path, 0, 2)`. jsn's copy writes those as ordinary method calls, `path.slice(0, 2)`, reads `process.cwd()` and `process.platform` through `import.meta.jsn`, and has its own small versions of node's internal helpers, such as the check that throws `ERR_INVALID_ARG_TYPE`. `path.posix` and `path.win32` are two objects of functions, each with `posix` and `win32` properties pointing at both, and the module's default export and named exports are the one for the platform the program runs on.

- `path.resolve` reads the current directory with `import.meta.jsn.cwd()` when its arguments leave the path relative. On Windows, node reads a drive's own current directory from the hidden `=C:` environment variable for a path such as `C:file`; jsn cannot read the environment yet, so it uses the root of that drive unless the current directory is on it.
- `path.matchesGlob` matches with a small glob matcher of its own, which turns the pattern into a regular expression: `*` and `?` stay within one segment, `**` spans segments, and `[...]` and `{a,b}` work. Node uses a fuller glob library, so rare patterns such as extglobs can differ.

## node:querystring

`src/node/querystring.js` is node's own `lib/querystring.js` and `lib/internal/querystring.js` from v26.15.0, with the primordials written as method calls as in `node:path`. Repeated keys become arrays, `+` reads as a space, the result of `parse` has no prototype, and a malformed escape such as `%zz` is kept as it is. Two parts differ because jsn has no `Buffer` yet:

- `unescapeBuffer` returns a `Uint8Array` of the bytes, where node returns a `Buffer` of the same bytes.
- When `decodeURIComponent` fails, `unescape` decodes those bytes as UTF-8 with `decodeUtf8`, which gives U+FFFD for each byte that starts no valid sequence, as node's `Buffer.toString()` does.

## node:punycode

`src/node/punycode.js` is node's own `lib/punycode.js` from v26.15.0, which is Punycode.js by Mathias Bynens under the MIT license. Node prints a `DEP0040` deprecation warning to standard error the first time a program loads it, naming the process id; jsn prints none, because it has no `process.emitWarning` yet. For that reason `node:punycode` has no smoke test: node's warning holds its process id, so no executable could print the same standard error.

## Adding a module

1. Write the module as `src/node/<name>.js`, an ES module, with a comment at the top saying what it gives. A name with a slash, such as `path/posix`, is written as `path-posix.js`.
2. Add it to `modules` in `src/lib/node-modules.zig`.
3. If it needs something JavaScript cannot do, add a native function to `create_native_object` in `node-native.zig`, with its unit test, and list it in the table above. A function that needs the operating system goes through `platform.zig`, as [executables.md](executables.md) explains.
4. Add examples in `examples/node/<name>/` with a smoke test script, as [examples/node/README.md](../examples/node/README.md) explains, and list the module in the table at the top of this doc and in [scope.md](scope.md).

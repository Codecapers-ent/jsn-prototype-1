# Module examples

JavaScript programs made of several modules that prove jsn compiles ECMAScript modules: every form of import and export, live bindings, cycles, the order modules run in, `import()`, `import.meta`, modules named by URLs, namespace objects, JSON modules and top-level await. Each program prints what it does with `console.log`, and the compiled executable must behave exactly like node running the same program.

## Layout

```
examples/modules/
└── <feature>/                 One folder per feature, such as live-bindings or dynamic-import.
    ├── <example>.js           The entry module of a program, which the compiler is given.
    └── lib/                   The modules the entry module imports, in folders of any depth.
```

Every `.js` file in a feature folder, searched recursively, is an example, and its smoke test checks each one against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. A module that another example imports is checked as an entry too, since node runs it as one.

## Writing an example

Every module is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language and its built-in objects, and prints the same output on every run and every platform, so that node's output on any machine is the output the executable must match. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines. A program prints only the last parts of a path or URL, since the folder the examples are in differs between machines.

Each `import()` names its module with a string literal, so the compiler knows every module the program can load.

An example is just its `.js` file and the modules it imports. To check one against node, build jsn and give the example to [test-smoke.sh](../../scripts/test-smoke.md):

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn examples/modules/<feature>/<example>.js
```

Run the example with node too, to check the program prints what it should.

## Testing

Each feature folder has a smoke test, `scripts/test-modules-<feature>.sh`, which checks every example in the folder against node live, as [Layout](#layout) describes. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-modules-live-bindings.sh zig-out/bin/jsn
```

`scripts/test-smoke.sh zig-out/bin/jsn` runs every smoke test, these included, and `scripts/test-smoke.sh zig-out/bin/jsn examples/modules/<feature>` checks one folder.

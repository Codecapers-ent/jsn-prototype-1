# Module examples

JavaScript programs made of several modules that prove jsn compiles ECMAScript modules: every form of import and export, live bindings, cycles, the order modules run in, `import()`, `import.meta`, namespace objects, JSON modules and top-level await. Each program prints what it does with `console.log`, and node's output for the same program is the exact output the compiled executable must print.

## Layout

```
examples/modules/
└── <feature>/                 One folder per feature, such as live-bindings or dynamic-import.
    ├── <example>.js           The entry module of a program, which the compiler is given.
    ├── <example>.out          The exact standard output node prints for the program.
    └── lib/                   The modules the entry module imports, in folders of any depth.
```

An example is a `.js` file with a `.out` file of the same name beside it. A `.js` file without a `.out` file is a module that an example imports. An example without a `.exit-code` file must exit with code 0.

## Writing an example

Every module is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language and its built-in objects, and prints the same output on every run and every platform, so that one `.out` file holds for every target. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines. A program prints only the last parts of a path or URL, since the folder the examples are in differs between machines.

Each `import()` names its module with a string literal, so the compiler knows every module the program can load.

To make an example's `.out` file, run it with node as a module from a copy outside the repository, where a `package.json` makes node treat `.js` files as modules:

```sh
mkdir -p /tmp/module-example
cp -r examples/modules/<feature> /tmp/module-example/
echo '{"type":"module"}' > /tmp/module-example/package.json
(cd /tmp/module-example/<feature> && node <example>.js) > examples/modules/<feature>/<example>.out
echo $?
```

When node exits with a code other than 0, write that code to `<example>.exit-code`. Read the `.out` file before adding it, to check the program printed what it should.

## Testing

Each feature folder has a smoke test, `scripts/test-modules-<feature>.sh`, which compiles every example in the folder, runs it, and compares its standard output with the `.out` file byte for byte and its exit code with the expected one. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-modules-live-bindings.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs every smoke test, these included.

# Core language examples

Small JavaScript programs that prove jsn compiles each feature of the core language. Each program prints what it computes with `console.log`, and the compiled executable must behave exactly like node running the same program.

## Layout

```
examples/language/
├── <feature>/                 One folder per feature of the language, such as closures or generators.
│   ├── <example>.js           A program that uses the feature and prints what it computes.
│   └── <example>/             A program made of several modules, for the modules folder.
│       ├── main.js            The entry module, which the compiler is given.
│       └── <module>.js        A module the entry module imports.
└── programs/                  Larger programs that combine many features.
```

Every `.js` file in a feature folder, searched recursively, is an example, and its smoke test checks each one against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. A module that another example imports is checked as an entry too, since node runs it as one.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language and its built-in objects, and prints the same output on every run and every platform, so that node's output on any machine is the output the executable must match. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

An example is just its `.js` file, or a folder of modules for a module example. To check one against node, build jsn and give the example to [test-smoke.sh](../../scripts/test-smoke.md):

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn examples/language/<feature>/<example>.js
```

Run the example with node too, to check the program prints what it should.

## Testing

Each feature folder has a smoke test, `scripts/test-language-<feature>.sh`, which checks every example in the folder against node live, as [Layout](#layout) describes. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-language-closures.sh zig-out/bin/jsn
```

`scripts/test-smoke.sh zig-out/bin/jsn` runs every smoke test, these included, and `scripts/test-smoke.sh zig-out/bin/jsn examples/language/<feature>` checks one folder.

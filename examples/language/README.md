# Core language examples

Small JavaScript programs that prove jsn compiles each feature of the core language. Each program prints what it computes with `console.log`, and node's output for the same program is the exact output the compiled executable must print.

## Layout

```
examples/language/
├── <feature>/                 One folder per feature of the language, such as closures or generators.
│   ├── <example>.js           A program that uses the feature and prints what it computes.
│   ├── <example>.out          The exact standard output node prints for the program.
│   ├── <example>.exit-code    The exit code of a program that ends with an uncaught exception.
│   └── <example>/             A program made of several modules, for the modules folder.
│       ├── main.js            The entry module, which the compiler is given.
│       ├── main.out           The exact standard output node prints for the program.
│       └── <module>.js        A module the entry module imports.
└── programs/                  Larger programs that combine many features.
```

An example is a `.js` file with a `.out` file of the same name beside it. A `.js` file without a `.out` file is a module that an example imports. An example without a `.exit-code` file must exit with code 0.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language and its built-in objects, and prints the same output on every run and every platform, so that one `.out` file holds for every target. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

To make an example's `.out` file, run it with node as a module from a copy outside the repository, where a `package.json` makes node treat `.js` files as modules:

```sh
mkdir -p /tmp/language-example
cp -r examples/language/<feature> /tmp/language-example/
echo '{"type":"module"}' > /tmp/language-example/package.json
(cd /tmp/language-example/<feature> && node <example>.js) > examples/language/<feature>/<example>.out
echo $?
```

When node exits with a code other than 0, the program ended with an uncaught exception: write that code to `<example>.exit-code`. For a module example, run `main.js` inside its folder and write `main.out` beside it. Read the `.out` file before adding it, to check the program printed what it should.

## Testing

Each feature folder has a smoke test, `scripts/test-language-<feature>.sh`, which compiles every example in the folder, runs it, and compares its standard output with the `.out` file byte for byte and its exit code with the expected one. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-language-closures.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs every smoke test, these included.

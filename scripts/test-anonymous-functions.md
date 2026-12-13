# test-anonymous-functions.sh

A smoke test of anonymous functions. It runs each `.js` file in `examples/anonymous-functions` and its subfolders with node v22, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover function expressions and arrow functions passed as callbacks, immediately invoked functions, every form of arrow function, closures over `let` and `var` loop variables, anonymous class expressions, functions kept in arrays, objects and maps, currying and composition, the `name` an anonymous function takes from where it is defined (the default export of a module among them), `this` in arrow functions and in function expressions, recursion through the name of a named function expression, anonymous generators, and functions that return functions.

```sh
zig build
scripts/test-anonymous-functions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v22 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. With no argument it prints its usage and exits with code 2. [examples/anonymous-functions/README.md](../examples/anonymous-functions/README.md) covers adding an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.

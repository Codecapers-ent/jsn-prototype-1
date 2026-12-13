# test-errors-function-constructor-not-supported.sh

A smoke test that jsn does not support the `Function` constructors. It compiles `examples/errors/function-constructor-not-supported/function-constructors.js` with the given compiler, runs the executable from the example's folder, and checks that it prints exactly `function-constructors.expected` and exits with 0. `Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` each throw an `EvalError` with the message `<name> is not supported: jsn compiles programs ahead of time`, and `new Function()` with no arguments still makes an empty function.

The expected output is jsn's own, not node's, because node compiles source text at run time.

```
scripts/test-errors-function-constructor-not-supported.sh zig-out/bin/jsn
```

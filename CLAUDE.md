# CLAUDE.md

## No dynamically compiled code

jsn compiles every program ahead of time, and it must never compile or run code from a string at run time. That rules out `eval`, `Function` and `new Function` with code strings, the `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors, and any other way to turn text into code while a program runs. Each of these must stay an error: a compile error where jsn can see it, otherwise an `EvalError` when it runs. `Function()` with no arguments compiles nothing and may keep working. Don't add an interpreter, a JIT or anything else that would make these work, and leave their compatibility checks out instead of fixing them (see `docs/scope.md`).

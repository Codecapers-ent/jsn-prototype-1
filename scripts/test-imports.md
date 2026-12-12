# test-imports.sh

A smoke test. It compiles `examples/imports/main.js` with the given compiler, runs the executable and checks that it prints these lines and exits with code 0:

```
Hello from greetings.js
:)
Goodbye from parting/farewells.js
Hello from greetings.js
:)
Signing off
```

That shows an entry module calling functions it imports, an imported module calling a function of its own that it does not export, an imported module importing another with a `../` path, and two modules importing the same file. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-imports.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.

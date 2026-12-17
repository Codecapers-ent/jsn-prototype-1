# test-generated-binary.sh

A smoke test of what a generated binary and the compiler hold. It compiles a small program with the given compiler, runs the generated binary, and checks fixed marker strings: the generated binary must not contain the compiler's usage text or its parser and linker messages, and the compiler must not contain a runtime-only message. It then copies the compiler alone into a `bin` folder with no `lib` folder beside it and checks that a compile stops with exit code 1 and an error naming the runtime library file it looked for, writing no executable. Last it copies the runtime library files into the `lib` folder beside the copied compiler and checks that the same compile, run from a working directory away from both, writes a program that runs. [CLAUDE.md](../CLAUDE.md) states both rules: no compiler code in a generated binary, and the standard library is its own library file, linked into the generated binary and not included in the compiler. [executables.md](../docs/executables.md) explains how a generated binary is laid out and where the compiler reads its runtime library from.

```sh
zig build
bash scripts/test-generated-binary.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It exits with code 0 and prints `PASS` when the generated binary runs, no marker is found, the compiler without its library files refuses to compile naming the missing file, and the copied compiler with its library files compiles a program that runs. It exits with code 1 and prints `FAIL` with what was found otherwise. The smoke runners run it with every other smoke test, through `bash`, so its executable bit does not matter.

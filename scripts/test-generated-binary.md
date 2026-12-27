# test-generated-binary.sh

A smoke test of what a generated binary holds. It compiles a small program with the given compiler, runs the generated binary, and checks fixed marker strings: the generated binary must not contain the compiler's usage text or its parser and linker messages. [CLAUDE.md](../CLAUDE.md) states the rule: no compiler code in a generated binary. [executables.md](../docs/executables.md) explains how a generated binary is laid out. That the compiler is one self-contained file is [test-self-contained-compiler.sh](test-self-contained-compiler.md)'s check.

```sh
zig build
bash scripts/test-generated-binary.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It exits with code 0 and prints `PASS` when the generated binary runs and no marker is found. It exits with code 1 and prints `FAIL` with what was found otherwise. The smoke runners run it with every other smoke test, through `bash`, so its executable bit does not matter.

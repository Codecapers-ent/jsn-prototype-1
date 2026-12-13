# test-targets.sh

A smoke test of `--target`. It compiles `examples/hello.js` with the given compiler once for every target jsn supports, from the machine it runs on, and checks the headers of each executable:

| Target | What the test checks |
| --- | --- |
| `x86_64-linux` | The file starts with the ELF magic number and its machine is x86_64 (`0x3e`). |
| `aarch64-linux` | The file starts with the ELF magic number and its machine is aarch64 (`0xb7`). |
| `x86_64-macos` | The file starts with the 64-bit Mach-O magic number and its CPU type is x86_64 (`0x01000007`). |
| `aarch64-macos` | The file starts with the 64-bit Mach-O magic number and its CPU type is arm64 (`0x0100000c`). |
| `x86_64-windows` | The file starts with `MZ`, the PE header the DOS header points at starts with `PE` and two zero bytes, and its machine is x86_64 (`0x8664`). |
| `aarch64-windows` | The same as `x86_64-windows`, with the machine arm64 (`0xaa64`). |

It also checks that the compiler refuses a target it does not know with exit code 2. The smoke tests of the examples run the executables for the platform the test runs on, so together they cover every target on every platform.

Run it by hand before pushing. The workflows pass `test-targets` to [test-examples.sh](test-examples.md) to leave it out, so they never write an executable for another platform: each workflow job builds and tests jsn only for the platform its runner is.

```sh
zig build
scripts/test-targets.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

The script works in its own temporary directory under `tmp/` and removes it when it ends, so several runs can go at once. It reads the headers with `od`, which every platform's shell has. It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.

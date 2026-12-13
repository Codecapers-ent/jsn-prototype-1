# test-hello-world.sh

The smoke test. It compiles `examples/hello.js` with the given compiler, runs the executable and checks that it prints `Hello, world!` and a line feed and exits with code 0. It then checks that the executable exits with code 1 when a write to standard output fails, through the failure check in [smoke-test-lib.sh](smoke-test-lib.md).

```sh
zig build
scripts/test-hello-world.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

The script works in its own temporary directory under `tmp/` and removes it when it ends, so several runs can go at once. It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.

# test-node-net.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/net` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `node:net`: a TCP echo server and socket, server and socket options, a unix socket, a `BoundSocket` a server adopts, half-open sockets, the idle timeout, the `isIP` family, `SocketAddress`, `BlockList` and the `autoSelectFamily` defaults, a server that listens again after it closes, and the listen, connect and close errors. Each example prints addresses, families and error codes in forms that stay the same on Linux, macOS and Windows, and listens on port 0 so no fixed port is needed.

```sh
zig build
scripts/test-node-net.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.

# test-node-http2.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/http2` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `node:http2` over plain-text (h2c) sessions: the module's surface, packing and unpacking SETTINGS and the argument errors; a request with a 200 KB body and its response; the compatibility API's Http2ServerRequest and Http2ServerResponse with headers and trailers; a session's SETTINGS, PING, state and GOAWAY; and response trailers, a 103 informational header block, a server push and a stream the client resets. Every server listens on `127.0.0.1` on an ephemeral port, so they need no network.

```sh
zig build
scripts/test-node-http2.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.

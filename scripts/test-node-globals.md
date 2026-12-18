# test-node-globals.sh

A smoke test of the Node.js globals jsn writes in JavaScript. It runs each `.js` file in `examples/node/globals` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover the globals jsn writes in JavaScript, as [node-modules.md](../docs/node-modules.md#globals-written-in-javascript) explains: `EventTarget`, `Event` and `CustomEvent` with listener order, `once`, `handleEvent` objects, passive listeners and a removing signal; `AbortController` and `AbortSignal` with `onabort`, `AbortSignal.abort`, `any` and `timeout`; `DOMException` and its codes; `TextEncoder`, `TextDecoder` in its encodings, streamed and fatal, `atob` and `btoa`; `structuredClone` with cycles, buffers, errors, a transfer and the `DataCloneError`; `performance` with marks, measures, the entry lists and their errors, and `nodeTiming` and `eventLoopUtilization` before and inside the event loop, and `PerformanceObserver` with its entry lists, buffered entries and errors; `timerify` with calls, constructions and promises; `createHistogram` with its statistics, percentiles, moving averages and errors; and the errors node gives for wrong arguments.

```sh
zig build
scripts/test-node-globals.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.

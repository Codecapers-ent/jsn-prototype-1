# test-node-v8.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/v8` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `node:v8`: the bytes of V8's wire format that `serialize` writes and what `deserialize` reads back, the `Serializer` and `Deserializer` classes and their errors, the order of `promiseHooks`' hooks, the shape of a `GCProfiler`'s profile, the startup snapshot namespace, heap snapshots written to a file and streamed, the CPU and heap profiles and their errors, the keys of `getHeapStatistics`, `getHeapSpaceStatistics`, `getHeapCodeStatistics` and `getCppHeapStatistics` in node's order and how their figures relate, which hold for V8's heap and for jsn's own, `queryObjects` on objects a program keeps alive, `cachedDataVersionTag`, `setFlagsFromString` and `isStringOneByteRepresentation`, with the checks of their arguments. The figures themselves differ from engine to engine and from run to run, so the examples print what they share, as [v8.md](../docs/v8.md) explains.

```sh
zig build
scripts/test-node-v8.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.

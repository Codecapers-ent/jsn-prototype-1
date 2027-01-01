# perf-gc-flat-heap.sh

A performance test of the garbage collector. It compiles each long program in `scripts/perf-gc-programs` with the given compiler, runs it for 20 rounds and for 80, and checks that both runs print what node v26 prints for 20 rounds, that the 80-round run's peak memory is at most 8 MiB above the 20-round run's, and that the 80-round run takes at most 4 s (times 20 in CI). Each round makes values that nothing keeps once it ends: objects, closures, strings, Maps and Sets in `objects.js`, promises, async functions and generators in `async.js`, ArrayBuffers, typed arrays and Buffers in `buffers.js`, weak containers' keys and targets in `weak.js`, whose rounds each end with an `await` so that the registry's callbacks run, and JSON, regular expressions and errors in `text.js`. A value the collector never frees, or memory outside the heap that never goes with its object, grows the peak with the rounds.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-gc-flat-heap.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, with `measure` beside it. |

It uses the shared steps in [perf-test-lib.sh](perf-test-lib.md) and prints `MET` or `MISSED` for each target and `PASS` or `FAIL` at the end. [test-performance.sh](test-performance.md) runs it with the other performance tests. [garbage-collection.md](../docs/garbage-collection.md#testing-the-collector) explains the collector's tests.

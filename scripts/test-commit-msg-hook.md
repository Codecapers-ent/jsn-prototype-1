# test-commit-msg-hook.sh

Smoke test of the [commit-msg hook](../.githooks/commit-msg), which refuses a commit that changes `src/runtime/graph.zon` unless its message has a `Graph: <part>: <what changed and why>` line for each part it changes ([docs/runtime-graph.md](../docs/runtime-graph.md)).

```sh
scripts/test-commit-msg-hook.sh zig-out/bin/jsn
```

It makes a scratch git repository in a new temporary folder, never this repository, commits a small graph there, and runs the hook on the commit that adds the graph, with and without its `Graph: all:` line, on a message with nothing staged, on a change to one part's entry with no Graph: line and with a line for another part, which it must refuse, and with the right line, which it must take. The compiler argument is the one every smoke test takes; it is not used. `scripts/test-examples.sh` runs it with the other smoke tests.

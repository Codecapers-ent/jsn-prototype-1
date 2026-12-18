# scripts/test-node-readline.sh

Smoke test for the examples in `examples/node/readline`: each example runs under node v26 and
as a jsn-compiled executable, and the two must give the same standard output, standard
error, line order and exit codes, including when writes to standard output fail.

Run it with the compiler path:

```bash
bash scripts/test-node-readline.sh zig-out/bin/jsn
```

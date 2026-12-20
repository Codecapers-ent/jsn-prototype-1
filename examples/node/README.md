# Node.js module examples

Small programs that each use one of the built-in Node.js modules jsn gives, such as `node:path`, and print what they found with `console.log`. Each one is compiled by jsn to a native executable, and its smoke test checks that the executable behaves exactly like node running the same program. [docs/node-modules.md](../../docs/node-modules.md) explains how jsn builds these modules into a program.

## Layout

```
examples/node/
├── <module>/               One folder per module, such as path.
├── globals/                The globals jsn writes in JavaScript, such as EventTarget.
│   └── <name>.js           An example: an ES module that is the entry of one program.
└── README.md               This file.
```

Each module has a smoke test, `scripts/test-node-<module>.sh`, which checks every `.js` file in the folder, searched recursively, against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails.

## Running the tests

```sh
zig build
scripts/test-node-assert.sh zig-out/bin/jsn
scripts/test-node-async-hooks.sh zig-out/bin/jsn
scripts/test-node-buffer.sh zig-out/bin/jsn
scripts/test-node-child-process.sh zig-out/bin/jsn
scripts/test-node-cluster.sh zig-out/bin/jsn
scripts/test-node-console.sh zig-out/bin/jsn
scripts/test-node-crypto.sh zig-out/bin/jsn
scripts/test-node-dgram.sh zig-out/bin/jsn
scripts/test-node-http2.sh zig-out/bin/jsn
scripts/test-node-diagnostics-channel.sh zig-out/bin/jsn
scripts/test-node-dns.sh zig-out/bin/jsn
scripts/test-node-events.sh zig-out/bin/jsn
scripts/test-node-fs.sh zig-out/bin/jsn
scripts/test-node-globals.sh zig-out/bin/jsn
scripts/test-node-http.sh zig-out/bin/jsn
scripts/test-node-https.sh zig-out/bin/jsn
scripts/test-node-module.sh zig-out/bin/jsn
scripts/test-node-net.sh zig-out/bin/jsn
scripts/test-node-os.sh zig-out/bin/jsn
scripts/test-node-path.sh zig-out/bin/jsn
scripts/test-node-perf-hooks.sh zig-out/bin/jsn
scripts/test-node-process.sh zig-out/bin/jsn
scripts/test-node-querystring.sh zig-out/bin/jsn
scripts/test-node-readline.sh zig-out/bin/jsn
scripts/test-node-sea.sh zig-out/bin/jsn
scripts/test-node-sqlite.sh zig-out/bin/jsn
scripts/test-node-stream.sh zig-out/bin/jsn
scripts/test-node-string-decoder.sh zig-out/bin/jsn
scripts/test-node-test.sh zig-out/bin/jsn
scripts/test-node-trace-events.sh zig-out/bin/jsn
scripts/test-node-timers.sh zig-out/bin/jsn
scripts/test-node-tty.sh zig-out/bin/jsn
scripts/test-node-url.sh zig-out/bin/jsn
scripts/test-node-util.sh zig-out/bin/jsn
scripts/test-node-v8.sh zig-out/bin/jsn
scripts/test-node-worker-threads.sh zig-out/bin/jsn
scripts/test-node-zlib.sh zig-out/bin/jsn
scripts/test-smoke.sh zig-out/bin/jsn examples/node/path/posix.js
```

## Adding an example

An example is just its `.js` file. It must print the same on every platform the smoke tests run on, so it prints only the end of a path that depends on where it runs, and uses `path.posix` or `path.win32` rather than `path` where the two differ. Node writes some warnings with its process id, which differs from run to run, so an example avoids them, such as an EventEmitter with more listeners than its limit or a function from `util.deprecate`. Node runs a `setTimeout` of 0 and a `setImmediate` made at the top of a module in either order, so an example makes them inside a timer, where their order is fixed. Examples use nothing node deprecates, since jsn leaves it out, as [docs/scope.md](../../docs/scope.md) lists. A new module's folder needs its own smoke test script with its `.md` file, copied from `scripts/test-node-path.sh` and its `.md` file.

# node:test

`node:test` is implemented in Zig in `src/runtime/builtins/node-test.zig`, following `lib/test.js` and `lib/internal/test_runner/` from Node.js v26.15.0. [node-modules.md](node-modules.md) explains how built-in modules work in general, and [test-runner.md](test-runner.md) explains `jsn test`, which finds a project's test files and runs them, `node:test`'s among them. This doc is about a program that uses the module by itself.

## How it runs

Registering a test with `test`, `it`, `describe` or `suite` adds a record to the current suite. The current suite and the running test's context are tracked with an `AsyncLocalStorage`, as node's harness tracks them, so a test registered after an `await` still belongs to its suite, and `getTestContext` gives the running test's context or `undefined` outside one. A suite's function runs at registration, so the tests it registers belong to it; a skipped suite's function does not run. The first registration schedules the run on a microtask, so the program's own code runs first. A `before` hook on the root suite runs at registration, and the run waits for it. Records then execute in registration order, or as many at once as the parent's `concurrency` option allows: a suite runs its `before` hooks, its children and its `after` hooks; a test runs the `beforeEach` hooks of its enclosing suites from the outermost in, its function with a `TestContext`, any subtests it registered, and the `afterEach` hooks from the innermost out. A hook or test function that returns a promise is awaited, and a test function taking a second argument is given a done callback. `skip` records do not run; `todo` records run and settle as todo; `expectFailure` inverts the result; a record marked `only`, or a parent whose `runOnly` was called, filters the rest out. The `timeout` option and an aborted `signal` cancel a record, and a failure sets `process.exitCode` to 1. The summary prints when the event loop drains, after the root `after` hooks, and tests registered late, from a timer, still run and count.

```mermaid
flowchart TD
    A[register test or suite] --> B[first registration schedules run]
    B --> C[execute children in order]
    C --> D[hooks and test function]
    D --> E[settle status and print]
    E --> F[summary and exit code]
```

## The context and assertions

Each test receives a `TestContext` with `signal`, `name`, `filePath`, `fullName`, `error`, `passed`, `attempt`, `tags`, `workerId`, `diagnostic`, `log`, `plan`, `assert`, `mock`, `runOnly`, `skip`, `todo`, `test` for subtests, the hook registrars and `waitFor`. A suite's hooks receive a `SuiteContext` with `signal`, `name`, `filePath`, `fullName`, `passed`, `attempt`, `diagnostic` and `log`. The assert object holds the strict assert methods, counting each call toward `plan`, plus `called`, `callCount`, `lastCalledWith`, `nthCalledWith`, `snapshot`, `fileSnapshot` and `ok`. `assert.register` adds an assertion to every context, including ones already made.

## Mock and snapshot

`mock.fn`, `mock.method`, `mock.getter`, `mock.setter` and `mock.property` record calls and restore what they replaced; a context's mock restores when its test finishes, and `mock.restoreAll` and `mock.reset` restore the tracker's mocks. A mock function is a `Proxy` holding its `MockFunctionContext` behind the `mock` property, as node's is, and each call is recorded with its arguments, `this`, target, result or error and a stack `Error`. The `times` option limits how many calls are mocked before the original takes over. `mock.timers` fakes `setTimeout`, `setInterval`, `setImmediate`, their `clear` functions and `Date`, driven by `tick`, `runAll` and `setTime`; the other names node cannot fake, such as `performance` and `nextTick`, throw node's `ERR_INVALID_ARG_VALUE`, as node throws it. Snapshot assertions serialise with the registered serializers or as JSON, and compare with `exports[\`key\`] = \`text\`;` entries in the snapshot file beside the entry file, or where `snapshot.setResolveSnapshotPath` sends them. Setting `NODE_TEST_UPDATE_SNAPSHOTS` in the environment writes snapshots, replacing node's `--test-update-snapshots` flag, which a compiled program cannot receive.

## Reporters and run

The spec reporter is the default. Setting `NODE_TEST_REPORTER` to `tap`, `dot` or `junit` selects those reporters, replacing node's `--test-reporter` flag. Reporter lines print as records finish, lagging execution as node's reporter stream does, and the summary counts tests, suites, pass, fail, cancelled, skipped and todo. `run(options)` validates its options as node does and gives a `TestsStream`, a readable stream of test events.

## Departures from node

- A compiled program holds no source file or line for a registration, so `t.filePath` is `process.argv[1]` when the program was given one and otherwise `undefined`, reporter output names no file or line for a failing test, and the stack frames in tap output are the error's own, without node's internal frames.
- `run()` cannot run test files: the generated binary holds no compiler and runs no code from a string. Each file it is given is reported as failed with that reason, rather than passed silently. With no files it reports an empty, successful run, as node does, and it does not search the working directory for test files as node does when no files are named.
- The reporter and snapshot update switches are environment variables, `NODE_TEST_REPORTER` and `NODE_TEST_UPDATE_SNAPSHOTS`, because a compiled program cannot receive node's command line flags.
- A test's `attempt` is always 0: the `retry` option is not read, as node does not retry a test registered in the same process either.

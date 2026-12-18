# node:async_hooks

`node:async_hooks` gives a program `AsyncLocalStorage`, `AsyncResource`,
`createHook`, `executionAsyncId`, `triggerAsyncId`, `executionAsyncResource`
and `asyncWrapProviders`, following `lib/async_hooks.js`,
`lib/internal/async_hooks.js` and
`lib/internal/async_local_storage/async_context_frame.js` from Node v26.15.0.
The module is native Zig in `src/runtime/builtins/node-async-hooks.zig`; the
context machinery it exposes is in `src/runtime/async-context.zig`.
[node-modules.md](node-modules.md) explains how native modules work.
`EventEmitterAsyncResource` in `node:events` sits over an `AsyncResource`, as
node's does.

## The context

The async context running now is a `Map` from `AsyncLocalStorage` instances
to their stores, held in the `Runtime` beside the async id, trigger id and
resource running now. The empty context is `undefined`, so a program that
never uses a storage carries no map.

`enterWith` clones the map, sets the storage's store in the clone and
installs the clone. `run` reads the previous store with `getStore`, installs
its store with `enterWith`, calls the callback and restores the previous
store with `enterWith`, as node's does, so `exit` is `run` with an
`undefined` store and `getStore` gives `undefined` there rather than the
default value. `withScope` makes a `RunScope` that records the previous
store and installs its own; `dispose`, and `Symbol.dispose`, restore the
previous store once. `disable` deletes the storage's entry from the context
running now in place, so work queued in that context and snapshots of it give
the default value too, while a context the `disable` does not run in keeps
its store.

Work captures the context where it is queued and restores it where it runs:

```mermaid
flowchart LR
    queue["setTimeout, setImmediate,<br>nextTick, queueMicrotask,<br>promise then, await"] --> capture["capture context,<br>async id, trigger id"]
    capture --> wait["timer slot, immediate,<br>tick object, job,<br>promise reaction"]
    wait --> run["restore frame,<br>run callback,<br>restore previous"]
```

- Timers and immediates keep the frame in their slot in `event-loop.zig`.
- `process.nextTick` keeps it in its tick object, under node's
  `Symbol(kAsyncContextFrame)`, `Symbol(async_id_symbol)` and
  `Symbol(trigger_async_id_symbol)`.
- `queueMicrotask` and promise reactions keep it in their job. A reaction
  captures where `then` was called, as node's does, so a handler runs in the
  context that registered it, and an `await` resumes in the context that
  awaited. An `await` makes a derived promise, as node's does, and the
  resumed coroutine runs as that promise.
- Work other modules queue through timers, ticks, microtasks or promises,
  such as file callbacks and stream tasks, carries the context that queued
  it the same way.
- An `EventEmitter` listener runs in the context that emits, as node's does,
  so emit needs no capture of its own. `EventEmitterAsyncResource.emit` runs
  its listeners in its resource's scope instead.

`AsyncLocalStorage.bind` and `AsyncLocalStorage.snapshot` make an
`AsyncResource` capturing the context and return a function that calls its
target in that resource's scope, as node's do. The resource type is the
function's name, or `bound-anonymous-fn` for an unnamed function and for a
snapshot.

## Async ids and hooks

Every timer, immediate, tick, microtask, promise and `AsyncResource` gets the
next async id, starting after the main script's 1, with the execution that
created it as its trigger. A derived promise is triggered by its source
promise. `executionAsyncId` inside a promise reaction is 0 while no hook is
enabled and the derived promise's id while one is, and inside a microtask
it is 0 until a hook is enabled or `enterWith` has run, then the
microtask resource's id, as node's is;
inside a timer, immediate or tick it is the resource's id either way. The
trigger id inside a promise reaction is the source promise's id when a hook
with an `init` callback was enabled where `then` was called, and 0
otherwise, as node's is.

`createHook` makes an `AsyncHook` whose callbacks sit on the instance under
node's symbols. `async-context.zig` calls `init` when a resource is made,
`before` and `after` around its callback, `promiseResolve` when a promise
settles, and `destroy` from a queue the event loop drains once a turn, after the
timers and after the immediates, as node calls destroy hooks. The
resource types are `Timeout`, `Immediate`, `TickObject`, `Microtask`,
`PROMISE` and the type an `AsyncResource` was made with. A timer's or
immediate's destroy hooks run after it fires or is cleared, a tick's and a
microtask's after they run, and an `AsyncResource`'s when `emitDestroy` is
called, on every call, as node's do.

## Differences from node

- A hook callback that throws is dropped and the rest of that notification
  is skipped. Node ends the program with the throw, but jsn's allocation
  sites cannot throw, and leaving the exception pending would corrupt the
  next operation.
- `AsyncResource.prototype.runInAsyncScope` on a value that is not a
  resource throws `ERR_INVALID_THIS`. Node ends the program with a corrupted
  async stack error there.
- Resources other modules make, such as file and socket handles, do not get
  async ids or hook notifications yet, so a hook sees only the resource types
  listed above. Their callbacks still run in the context that queued them
  where they queue through timers, ticks, microtasks or promises.
- A resource or promise that is never destroyed explicitly does not get
  destroy hooks when it is collected, and a `FinalizationRegistry` cleanup
  callback and a signal listener run in the empty context rather than the
  context that registered them.
- Async ids count only the resources jsn makes, so their values differ from
  node's for the same program, as they do between node runs that load
  different modules.
- A hook callback replaced through the instance's symbols while the hook is
  enabled takes effect at the next `enable`, not at once.

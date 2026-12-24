# node:events

`node:events`, in `src/runtime/builtins/node-events.zig`, is node v26.15.0's `lib/events.js` in Zig, with `addAbortListener` from `lib/internal/events/abort_listener.js`, which events.js re-exports. Every function is translated from that source, keeping node's branches, reads, calls and errors in node's order, so a change here starts from node's JavaScript.

## How the JavaScript maps to Zig

- **Module bindings.** events.js's top-level `let` and `const` bindings (the symbols, `defaultMaxListeners`, the lazily made `EventEmitterAsyncResource`) live in the module state, which every function the module makes holds in its first slot. `make_module_state` makes the symbols in node's order; `kRejection` and `kWatermarkData` are registered symbols, `SymbolFor('nodejs.rejection')` and `SymbolFor('nodejs.watermarkData')`.
- **Closures.** A closure's variables (`_onceWrap`'s `fired`, `on`'s queues and flags, `once`'s resolver and listeners, `addAbortListener`'s `disposed`) are a state object of their own, held in the closure's first slot. An arrow function or a method is made with `make_closure`, which gives it no prototype and makes it not constructible, as JavaScript does.
- **Primordials.** `ReflectApply`, `ArrayPrototypeSlice`, `PromiseResolve`, `PromiseReject`, `ReflectOwnKeys`, `String` and the rest are the realm's intrinsics, called directly, never read from the global object.
- **Lazy requires.** events.js requires `internal/event_target` lazily. node:internal/globals/event-target hands its state over through `register_event_target` when it runs, and every program that holds node:events holds it through the `global_modules` mask of the module's entry in `src/lib/node-modules.zig`. `internal/fixed_queue` and `async_hooks` are dependencies: node:events' dependencies are node:internal/errors, node:async_hooks and node:internal/fixed_queue, in that order.
- **ESM exports.** The module's default export is `EventEmitter`, and its named exports are EventEmitter's own properties read when it runs, as node's ESM facade of a built-in reads them. Reading `EventEmitterAsyncResource` there runs its getter, so the class is made when the module runs, as in node; `defaultMaxListeners` keeps the value it had then until `module.syncBuiltinESMExports()`.

## EventEmitter's own properties

The constructor's properties are set in events.js's order: `addAbortListener`, `once`, `on`, `getEventListeners`, `getMaxListeners`, `listenerCount`, `EventEmitter`, `usingDomains`, `captureRejectionSymbol`, the `captureRejections` accessor (enumerable, not configurable, its functions named `get` and `set`, reading and writing `EventEmitter.prototype[kCapture]`), the `EventEmitterAsyncResource` accessor (its getter `lazyEventEmitterAsyncResource`), `errorMonitor`, the `defaultMaxListeners` accessor, the non-enumerable `kMaxEventTargetListeners` and `kMaxEventTargetListenersWarned`, then `setMaxListeners` and `init`, which are anonymous function expressions, so named `""`. `EventEmitter.prototype[kCapture]` is `false`, writable and neither enumerable nor configurable.

## on

`on(emitter, event, options)` gives the async iterator of node v26: `next`, `return` and `throw`, `[Symbol.asyncIterator]` and `[kWatermarkData]` with the enumerable, configurable getters `size`, `low`, `high` and `isPaused`, its prototype `AsyncIteratorPrototype`. The unread events and the waiting promises are two `FixedQueue`s of node:internal/fixed_queue (`node-internal-fixed-queue.zig`, node's `lib/internal/fixed_queue.js`), counted by `size`. Past `highWaterMark` the emitter is paused, and below `lowWaterMark` it resumes. `listenersController` records each listener `on` adds, the event's (with `options[kFirstEventParam]` the first argument alone, as node's readline asks), `'error'` for an emitter and each of `options.close`, and `removeAll` takes them off last first. The abort listener goes on through `addAbortListener`, and `closeHandler` disposes of it; reading `abortListenerDisposable` before `on` set it throws the ReferenceError of its temporal dead zone, as node's would.

## once and addAbortListener

`once` is an async function: its body's errors reject its promise, and its promise follows the `Promise` its body returns. The emitter's resolver and the signal's abort listener each get their own `{ __proto__: null, once: true, [kResistStopPropagation]: true }`, and `eventTargetAgnosticAddListener` and `eventTargetAgnosticRemoveListener` choose `once`/`on`/`removeListener` or `addEventListener`/`removeEventListener`. `addAbortListener` queues a microtask for a signal that has aborted, through the realm's `queueMicrotask`, that calls the listener with a trusted `Event('abort')` whose `[kTarget]` is the signal and `[kIsBeingDispatched]` true while the listener runs, unless the returned disposable's `[Symbol.dispose]` ran first.

## EventEmitterAsyncResource

`lazyEventEmitterAsyncResource` makes `EventEmitterReferencingAsyncResource`, an `AsyncResource` of node:async_hooks holding its emitter in `#eventEmitter`, and `EventEmitterAsyncResource`, an `EventEmitter` holding its resource in `#asyncResource`, the first time it is asked for. Each private field is a WeakMap in the state, and a getter on another object throws V8's private member TypeError. A string option is the name; otherwise `options.name` is checked as a string only when `new.target` is the class itself, and falls back to `new.target.name`. `emit` runs `super.emit`, read from the class prototype's own prototype as `super` reads it, in the resource's scope.

## Emitting

```mermaid
flowchart TD
  emit["emit(type, ...args)"] --> error{"type is 'error'?"}
  error -- "and errorMonitor listeners" --> monitor["this.emit(kErrorMonitor, ...args)"]
  error -- "and no 'error' listener" --> unhandled["throw getUnhandledErrorException(this, args)"]
  error -- "no" --> handler["handler = events[type]"]
  handler -- "a function" --> one["ReflectApply(handler, this, args)"]
  handler -- "an array" --> count["handler[kEmitting]++, run handler[i] live, finally handler[kEmitting]--"]
```

- **kEmitting.** Two or more listeners of a type are an array that carries `[kEmitting]`, the number of emits running over it, set to 0 when `_addListener` makes the array. `emit` raises it around its loop, reads `handler.length` and `handler[i]` live, and lowers it in a `finally`, so a listener that throws leaves it as it was (`emit_method` and `emit_each`).
- **Changes during an emit.** `_addListener` and `removeListener` call `ensureMutableListenerArray` before they change an array: while `[kEmitting]` is above 0 it puts `cloneEventListenerArray`'s copy, counted 0 and keeping `warned`, in `events[type]` and changes the copy, so the emit in progress runs the listeners it started with. `arrayClone` writes out arrays of two to six listeners and slices the rest, as node's does.
- **removeListener** follows node v26: in shape mode (an emitter whose `init` ran over existing `_events`) a lone listener's key is left undefined, and `'removeListener'` is emitted after any of the three ways a lone listener goes; a listener taken out of an array goes with `spliceOne`, `lib/internal/util.js`'s loop, and the event names `listener.listener || listener`.
- **once.** `_onceWrap` makes the function `wrapper`, length 0, whose closure variables (`fired`, the target, the type, the listener, the wrapper) are in its state. Its first call sets `fired` before it takes itself off and calls the listener on the target.
- **Unhandled errors.** `getUnhandledErrorException` gives an `Error` (tested against the realm's own `Error`, as a primordial) the property `[kEnhanceStackBeforeInspector]` of `node:internal/errors`: `enhanceStackTrace` bound to the emitter, the error and an object `Error.captureStackTrace` gave a stack, non-enumerable, non-writable and configurable. A failure to define it, as on a frozen error, is ignored. Anything else is wrapped in `ERR_UNHANDLED_ERROR` of its inspected form, with the value as `context`. `enhanceStackTrace` adds `Emitted 'error' event on <constructor> instance at:` and the captured frames; node destructures `{ len, offset }` from `identicalSequenceRange`'s array result, so frames shared with the error's are never folded, and that is kept. `identicalSequenceRange` is `inspect.zig`'s `identical_sequence_range`, from `lib/internal/util/inspect.js`.
- **_getMaxListeners** reads `that._maxListeners` and, when it is undefined, `EventEmitter.defaultMaxListeners` through its accessor, as node's does.

node calls the `[kEnhanceStackBeforeInspector]` function from `fatalExceptionStackEnhancers.beforeInspector` when it prints a fatal exception. jsn's fatal exception report (`report_uncaught` in `src/runtime/runtime.zig`) prints `Uncaught` and the inspected value instead, an item of its own in [faithful-port-audit.md](faithful-port-audit.md).

## Tests

`src/runtime/builtins/node-events.test.zig` tests the module against the real modules a runtime evaluates, through node-modules.test.zig's `NativeModules`, and `examples/node/events/*.js`, `emitting.js`, `surface.js` and `iterators.js` among them, compare a compiled program with node.

# AbortController and AbortSignal

`node:internal/globals/abort`, in `src/runtime/builtins/node-abort.zig`, is node v26.15.0's `lib/internal/abort_controller.js` translated to Zig function by function. It puts `AbortController` and `AbortSignal` on the global object and exports them with `ClonedAbortSignal`, `abortSignal`, `aborted`, `transferableAbortSignal` and `transferableAbortController`, in node's `module.exports` order. `node:util` takes `aborted` and the two transferable helpers from it, as node's `util.js` takes them from `internal/abort_controller`.

```mermaid
flowchart LR
  dom["node:internal/globals/dom-exception"] --> abort["node:internal/globals/abort"]
  target["node:internal/globals/event-target"] --> abort
  errors["node:internal/errors"] --> abort
  events["node:events"] --> abort
  abort --> util["node:util"]
  abort --> streams["web streams, readline, timers, child_process"]
```

## How the JavaScript maps to Zig

- **Fields.** node keys a signal's state by symbols: `kAborted`, `kReason`, `kComposite`, `kTimeout`, `kFollowing`, `kSourceSignals`, `kDependantSignals`, `kWeakRef` and the rest. `fill_state` makes them once, with node's descriptions, and the code sets and reads them as properties through `sget`, `sget_optional` and `sput`, as node's `this[kAborted]` does.
- **Private fields.** `AbortSignal`'s `#brand` is the `brands` WeakMap, which `converters.AbortSignal` checks (`#brand in value`), and `AbortController`'s `#signal` is the `controllerSignals` WeakMap. Reading `#signal` on an object that is not a controller throws V8's `Cannot read private member #signal from an object whose class did not declare it`.
- **Primordials.** `SafeSet`, `SafeWeakRef` and `SafeFinalizationRegistry` are the intrinsic classes, and their methods are called directly through `call_primordial` (`set_add`, `set_delete`, `set_has`, `set_size`, `set_values` and the set iterator's `next`, `weak_ref_deref`, `registry_register`), never looked up on the object. `SetWalk` walks a set live, as `for...of` does: an entry deleted before the walk reaches it is skipped.
- **Listener hooks.** `AbortSignal.prototype[kNewListener]` and `[kRemoveListener]` call `EventTarget.prototype`'s own hooks, read when the module runs, then follow a composite signal at its first abort listener and keep a timeout or composite signal in `gcPersistentSignals` while it has a strong abort listener.
- **Timers.** `AbortSignal.timeout` uses `timer.zig`'s `setTimeout` and `clearTimeout` directly and unrefs the timer, so it never keeps a program running. The timer's callback holds the signal through a `WeakRef`, and `clearTimeoutRegistry` clears the timer if the signal is collected first.
- **Composite signals.** `AbortSignal.any` checks its argument with `webidl.sequence` and each element with `webidl.interface` (`node-internal-webidl.zig`), flattens composite sources to their own sources, and registers the result and its sources with `dependantSignalsCleanupRegistry` and `sourceSignalsCleanupRegistry`, whose cleanups take collected signals out of the sets.
- **The default reason.** `createDefaultAbortReason` sets `Error.stackTraceLimit` to 0 around `new DOMException('This operation was aborted', 'AbortError')` when `isErrorStackTraceLimitWritable()` says it can, so the reason's stack is its first line alone. The runtime's errors follow `Error.stackTraceLimit` as V8's do, as [values-and-objects.md](values-and-objects.md) explains.
- **aborted.** `util.aborted` is an async function, made with `node_shared.make_async_function`. Its body takes `PromiseWithResolvers()`'s promise and resolve, and adds the resolve as an abort listener that is weak on the resource, once, and resists `stopImmediatePropagation`.

## Departure

node's `lib/internal/worker/js_transferable.js` lets `structuredClone` and `postMessage` transfer an `AbortSignal`: `markTransferMode` marks a transferable signal, and the signal's `[kTransfer]`, `[kTransferList]` and `[kDeserialize]` methods and `ClonedAbortSignal.prototype[kDeserialize]` move it across a `MessagePort`. jsn's `structuredClone` does not transfer JavaScript objects yet, which is `node-clone.zig`'s item in [faithful-port-audit.md](faithful-port-audit.md), so those are left out until `js_transferable.js` is translated. So `transferableAbortSignal` and `transferableAbortController` give an ordinary signal and controller, after node's checks.

## Tests

`src/runtime/builtins/node-abort.test.zig` tests each function against the evaluated modules, and `make_abort_state` there builds the module's state without the module table for the tests of modules built on it, such as readline's. `examples/node/globals/abort.js` and `abort-composite.js` compare a compiled program with node.

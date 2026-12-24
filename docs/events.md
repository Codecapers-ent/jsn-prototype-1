# node:events

`node:events`, in `src/runtime/builtins/node-events.zig`, is node v26.15.0's `lib/events.js` in Zig. The functions [faithful-port-audit.md](faithful-port-audit.md) ticks under node:events are translated function by function from that file, keeping node's branches, reads and calls in node's order; the rest are being brought into line item by item.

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

`src/runtime/builtins/node-events.test.zig` tests the module with stand-ins for its dependencies, and `examples/node/events/*.js`, `emitting.js` among them, compare a compiled program with node.

# Event and EventTarget

`node:internal/globals/event-target` is node's `lib/internal/event_target.js` (v26.15.0) translated function by function into Zig, in `src/runtime/builtins/node-event-target.zig`. It gives the `Event`, `EventTarget` and `CustomEvent` globals, node's `NodeEventTarget`, `defineEventHandler`, `initEventTarget`, `initNodeEventTarget`, `isEventTarget` and the symbols the rest of node keys its event fields by. Every function keeps node's order of checks, conversions, errors, warnings and results, so a change here starts from node's JavaScript, not from what the code does now.

## How the JavaScript maps to Zig

- **Symbols.** The symbols `event_target.js` makes (`kType`, `kTarget`, `kIsBeingDispatched`, `kEvents`, `kHandlers`, `kStop`, `kWeakHandler`, `kResistStopPropagation` and the rest) are made once in the module state and set and read as properties, so `Object.getOwnPropertySymbols` shows what node shows. `kIsEventTarget` and `kHybridDispatch` are `Symbol.for` keys, as node's are.
- **Private fields.** An `Event`'s `#cancelable`, `#bubbles`, `#composed`, `#defaultPrevented`, `#timestamp`, `#propagationStopped` and `#isTrusted` live in a record in the state's `privates` WeakMap. `#isTrusted in this` is whether the WeakMap holds the object, and a read or write on an object without the record throws V8's "Cannot read private member" TypeError.
- **Primordials.** `SafeMap`, `SafeSet`, `SafeWeakMap`, `SafeWeakRef` and `SafeFinalizationRegistry` are the intrinsic classes, and their methods are called directly (`node_shared.call_map`, `call_weak_map`, `call_primordial`), never looked up, as primordials are.
- **Listeners.** A target's listeners are node's linked list: `target[kEvents]` is a Map from type to a root `{ size, next, resistStopPropagation }`, and each `Listener` object holds `next`, `previous`, `listener`, `flags` and `callback`, with the `once`, `capture`, `passive`, `isNodeStyleListener`, `weak`, `resistStopPropagation` and `removed` accessors and the `same` and `remove` methods on `Listener.prototype`. Dispatch reads them through those accessors, as node's does.
- **Weak listeners.** A listener added with `[kWeakHandler]` keeps a `WeakRef` callback, registers with the lazily made `FinalizationRegistry`, whose cleanup calls the target's `[kRemoveWeakListenerHelper]`, and is kept alive by its retainer through the `WeakMap` of `Set`s, as node's is. `AbortSignal` uses this for the abort listener `addEventListener` adds for `options.signal`.
- **Errors.** Thrown errors come from `node:internal/errors`' `codes` (`ERR_EVENT_RECURSION`, `ERR_INVALID_ARG_TYPE`, `ERR_INVALID_THIS`, `ERR_MISSING_ARGS`), and the checks use its `validateObject`, `validateAbortSignal`, `validateString` and `validateThisInternalField`. The type of `addEventListener` and `removeEventListener` goes through `converters.DOMString` of node's `lib/internal/webidl.js`, translated in `node-internal-webidl.zig`.
- **Warnings and uncaught errors.** `MaxListenersExceededWarning` and `AddEventListenerArgumentTypeWarning` go through `process.emitWarning`, and an error a listener throws, or the rejection of a promise it returns (`addCatch`), is thrown again from `process.nextTick`, as node's `emitUncaughtException` does. `process` is the default export of `node:internal/globals/process`, a dependency.
- **timeStamp.** An event's `#timestamp` is `now()` of node's `internal/perf/utils`, the milliseconds since the time origin that `node-performance.zig`'s `now_milliseconds` gives.

## node:events and the module cycle

`event_target.js` requires `events` at its top for `EventEmitter.defaultMaxListeners`, `EventEmitter.setMaxListeners` and the `kMaxEventTargetListeners` and `kMaxEventTargetListenersWarned` symbols, and `events.js` requires `internal/event_target` lazily, for `isEventTarget`, `kEvents` and `kResistStopPropagation`. jsn keeps the same direction:

```mermaid
flowchart LR
    errors["node:internal/errors"]
    events["node:events"]
    process["node:internal/globals/process"]
    target["node:internal/globals/event-target"]
    errors --> target
    events --> target
    process --> target
    target -- "register_event_target:<br>isEventTarget, kEvents,<br>kResistStopPropagation" --> events
    events -. "global_modules mask<br>links event-target into<br>every program with events" .-> target
```

- `node:internal/globals/event-target` depends on `node:internal/errors`, `node:events` and `node:internal/globals/process`, in that order, and reads `EventEmitter` and its two symbols when it runs.
- `node:events` does not depend on it. When event-target runs it calls `node_events.register_event_target`, which keeps the three values in the state of `EventEmitter` (its first slot), standing in for the lazy `require`.
- The `events` entry of `src/lib/node-modules.zig` has `.global_modules = global_module_mask("EventTarget")`, so every program that holds `node:events` also links event-target, which runs before the entry module. `getEventListeners`, `listenerCount` and `setMaxListeners` can therefore always ask `isEventTarget`.

## Who builds on it

- `node-abort.zig` extends `EventTarget` for `AbortSignal` and makes its abort events with `abort_controller.js`'s `kTrustedEventInit`, `ObjectFreeze({ [kTrustEvent]: true })`.
- `node-messaging.zig` takes `NodeEventTarget`, `initNodeEventTarget`, `defineEventHandler`, `kCreateEvent`, `kNewListener` and `kRemoveListener`, as node's `lib/internal/worker/io.js` does.
- `node-perf-hooks.zig` and `node-performance.zig` extend `EventTarget` for `Performance`.
- Tests of those modules build an event-target state without the module table through `make_event_target_state` in `node-event-target.test.zig`.

## ErrorEvent, MessageEvent and CloseEvent

These three are undici's `lib/web/websocket/events.js` (undici 8.14.1, as node v26 bundles it), not `event_target.js`, so they live in `src/runtime/builtins/node-undici-websocket-events.zig`. `create_classes` here calls that file's `create_classes` with this module's state once `Event` is made, and the classes, with `createFastMessageEvent` and undici's `kConstruct`, land in the state under their names; this module puts the three on the global object and exports them with `createFastMessageEvent`.

- **#eventInit.** Each class keeps its converted dictionary in a WeakMap of its own in the state (`messageEventInits`, `closeEventInits`, `errorEventInits`), so a getter's brand check is `#eventInit in arg` for that class alone and throws undici's `Illegal invocation` TypeError, code `ERR_INVALID_THIS`, on anything else.
- **The dictionaries.** `message_event_init`, `close_event_init` and `error_event_init` are undici's `dictionaryConverter`s with their members written out in the sorted order the converter visits them, each with its default and converter from `node-webidl.zig`, undici's webidl. `CloseEventInit` and `ErrorEventInit` are called with no prefix or argument, so their messages start `undefined:`, as node's do. `ErrorEvent` calls `super` with the arguments as given before it converts them, as undici does.
- **MessagePort.** A `source` or a port must pass `webidl.is.MessagePort`, OrdinaryHasInstance of the `MessagePort` global, which the file reads when it converts one, since `node:worker_threads`' `MessagePort` may be evaluated after this module.
- **createFastMessageEvent** makes a `MessageEvent` through the `kConstruct` path and keeps the init object itself, filling `data`, `origin`, `lastEventId`, `source` and `ports` with `??=`. `node-messaging.zig`'s `lazy_message_event` uses it for a port's `'message'` and `'messageerror'` events, as io.js's `lazyMessageEvent` does.
- `initMessageEvent` is left out as a legacy feature, which [scope.md](scope.md#left-out-because-they-are-legacy) lists.

`src/runtime/builtins/node-undici-websocket-events.test.zig` tests them against the evaluated modules.

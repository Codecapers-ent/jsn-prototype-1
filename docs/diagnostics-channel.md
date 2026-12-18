# node:diagnostics_channel

`node:diagnostics_channel`, in `src/runtime/builtins/node-diagnostics-channel.zig`, is node's `lib/diagnostics_channel.js` from v26.15.0 written in Zig, function by function. It gives `channel`, `hasSubscribers`, `subscribe`, `unsubscribe`, `boundedChannel`, `tracingChannel`, `Channel` and `BoundedChannel`, in node's export order, with the same values in the default export object. The `TracingChannel` class is not exported, as in node; `tracingChannel` constructs it.

## Channels

A channel starts inactive, with `Channel.prototype`, `_subscribers` and `_stores` undefined and `hasSubscribers` false. The first subscriber or bound store switches it to the `ActiveChannel` prototype with a subscriber list and a store map, and removing the last one switches it back, as node's `markActive` and `maybeMarkInactive` do. `Channel`'s `Symbol.hasInstance` accepts both prototypes. Publishing sends the data and the channel's name to each subscriber; a subscriber that throws has its error queued as an uncaught exception on the next tick and the remaining subscribers still run, as in node. Channel names are strings or symbols; any other type throws `ERR_INVALID_ARG_TYPE` with node's message. `hasSubscribers` takes a name of any type and returns false for a name no channel is registered under.

Bound stores enter through the store's `withScope(context)`, with the optional transform applied to the published data first. `runStores` and `withStoreScope` publish inside the entered scopes and dispose them afterwards, aggregating disposal errors as node does. A transform that throws queues its error as uncaught and that store is skipped.

## Bounded and tracing channels

`BoundedChannel` holds `start` and `end` channels, named `tracing:<name>:start` and `tracing:<name>:end` for a string name, or taken from an object of channels after checking each is a `Channel`. Its `run` and `withScope` publish `start` on entry and `end` on disposal, and do neither when there are no subscribers. A tracing channel holds a call window for `start` and `end`, a continuation window for `asyncStart` and `asyncEnd`, and an `error` channel. `traceSync`, `tracePromise` and `traceCallback` follow node's order: with no subscribers the function applies directly, and `traceCallback` does not validate its callback; with subscribers the context gains `result` or `error`, the error channel publishes on failure, and the continuation window wraps the promise continuation or the callback. `tracePromise` warns through `process.emitWarning` when the function returns a non-thenable, gives a new promise for a native promise, and returns another thenable as it came, as node does.

```mermaid
flowchart LR
    publish["channel.publish(data)"] --> subscribers["each subscriber<br>(data, name)"]
    trace["traceSync / tracePromise / traceCallback"] --> start["start"]
    start --> call["the function"]
    call --> end["end, with context.result"]
    call --> error["error, with context.error"]
    call --> async["asyncStart and asyncEnd<br>around the continuation"]
```

## Where it departs from node

Node keeps its channels in a `WeakRefMap`, so a channel with no subscriber and no other reference can be collected and a later `channel(name)` makes a new one. jsn's map holds channels strongly, so the same channel object comes back for a name for the life of the program. Node also notifies a native binding when a channel becomes active, so native code can publish to it; jsn has no native publishers, so no notification exists and `_index` stays undefined. A subscriber error reaches the program as an uncaught exception thrown from a `process.nextTick` callback rather than through node's `triggerUncaughtException`; an `uncaughtException` listener receives it either way.

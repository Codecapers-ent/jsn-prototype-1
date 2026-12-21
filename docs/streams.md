# Streams

`node:stream`, `node:stream/promises` and `node:stream/consumers` are native Zig in `src/runtime/builtins/node-stream.zig`, following node's `lib/internal/streams` modules from v26.15.0. The Web Streams API, `node:stream/web`, and the `Blob` and `File` globals are native Zig in `src/runtime/builtins/node-web-streams.zig`, following the WHATWG Streams and File API standards as node gives them. [node-modules.md](node-modules.md) explains how a built-in module reaches a program. This doc explains how the stream classes work and what a person about to change them needs to know.

```mermaid
flowchart LR
    program["Program: new Transform, pipeline, for await"] --> module["node:stream<br/>node-stream.zig"]
    module --> events["node:events<br/>EventEmitter"]
    module --> errors["node:internal/errors<br/>validators and coded errors"]
    module --> buffer["node:buffer<br/>chunk conversion"]
    module --> decoder["node:string_decoder<br/>setEncoding"]
    module --> process["node:internal/globals/process<br/>the tick queue"]
    program --> web["Web Streams globals, node:stream/web, Blob, File<br/>node-web-streams.zig"]
    module --> web
    web --> encoding["node:internal/globals/encoding<br/>TextEncoder and TextDecoder"]
    web --> abort["node:internal/globals/abort<br/>the writable controller signal"]
```

## The classes

`Stream` is the default export and the base class, an `EventEmitter` with `pipe` and `eventNames`. `Readable` extends it, `Writable` extends it, `Duplex` extends `Readable` and carries the writable methods and accessors on its own prototype, `Transform` extends `Duplex`, and `PassThrough` extends `Transform`. A subclass written as a class or as a function works: the constructors are plain functions, so `Readable.call(this, options)` sets a subclass instance up, and a subclass that defines `_read`, `_write`, `_transform`, `_flush`, `_final`, `_destroy` or `_construct` has it called through the instance, as node calls it. The implementation functions an options object gives (`read`, `write`, `writev`, `final`, `transform`, `flush`, `destroy`, `construct`) become own properties `_read`, `_write` and the rest, in node's own-property order, and `_events` starts with node's event names for the sides the stream has.

Each stream's working state is a record in a `WeakMap` keyed by the stream, which only this module reaches. `_readableState` and `_writableState` are the objects node exposes, with node's fields, and the module writes the buffer, length, corked count and highWaterMark into them as they change. The state accessors on the prototypes (`readableLength`, `writableNeedDrain`, `destroyed`, `errored` and the rest) read the record. `readableFlowing`, `destroyed` and `writable` have setters, as node's do.

## The readable side

The readable record holds the buffered chunks in an array, their counted length, the highWaterMark (65536 bytes, or 16 in object mode, from the defaults `setDefaultHighWaterMark` writes), whether flow was decided (`readableFlowing` is null until a `data` listener, `resume`, `pause` or a `readable` listener decides it), and the ended, reading and disturbed flags.

- `push` converts a string or view chunk to a `Buffer` unless the stream is in object mode, queues it, and gives whether the buffer is below its highWaterMark. A null chunk ends the stream. A chunk the stream cannot hold, and a push after the end of data before it is read, destroy the stream with node's coded error, emitted as `'error'` on the tick queue. An empty chunk queues no data and gives whether more is wanted.
- `read(size)` gives up to `size` bytes, joining and splitting buffered `Buffer`s, the whole buffer when no size is given, and one chunk in object mode. It gives null when fewer than `size` bytes are buffered and the stream has not ended, and calls `_read` when the buffer is below its highWaterMark. Reading the last of an ended stream queues `'end'`, and the queued task emits it only when the stream has not errored or closed and no data came back since, as node's `endReadableNT` checks. A readable stream with no `_read` from its options or its class is destroyed with `ERR_METHOD_NOT_IMPLEMENTED` when data is asked for.
- A flowing stream is queued on the tick queue to flow: it reads chunks and emits `'data'` until the buffer empties, it pauses or it ends. `resume` and `pause` emit their events. The listener rules are node's `Readable.prototype.on`, `removeListener` and `updateReadableListening`: a `data` listener resumes the stream unless it was paused, and `resume` lets it flow only while no `readable` listener is there (the record's `readableListening`); a `readable` listener sets flowing to false and asks `_read` for data; removing a `readable` listener, or every listener, queues `updateReadableListening` on the tick queue, which lets a stream with a pending resume flow, resumes one that still has `data` listeners, or clears its flowing state when nobody listens. Removing a `data` listener does not pause the stream. `pause` and `resume` set the `hasPaused` and `paused` flags those rules read.
- `'readable'` is emitted on the tick queue when data or the end of data waits and a listener asked for it, once until the next read.
- `setEncoding` decodes chunks through a `StringDecoder`, so a character split across chunks arrives whole. The constructor's `encoding` option does the same.
- `unshift` puts a chunk back at the front. A null chunk and an unshift after `'end'` give false and change no state.
- `pipe` writes each chunk to the destination, pauses the source when a write fills the destination, resumes it on the destination's `'drain'`, ends the destination when the source ends unless the options say not to, and emits `'pipe'` on the destination at once. `unpipe` takes the pipe listeners off, emits `'unpipe'` on the destination, and pauses the source when no pipe and no `data` listener remains.
- `Readable.from` makes an object mode readable with a highWaterMark of one from an iterable or async iterable, one chunk from a string or `Buffer`, and closes the iterator when the stream is destroyed early. A null value from the iterator destroys the stream with `ERR_STREAM_NULL_VALUES`.
- Async iteration reads through `read`, waits on `'readable'`, `'end'`, `'error'` and `'close'`, and destroys the stream with an `AbortError` when the iterator returns early, unless `destroyOnReturn` is false. The iterator helpers `map`, `filter`, `flatMap`, `take` and `drop` give a derived object mode readable that pulls the source iterator one value at a time, in order, and `every`, `some`, `find`, `forEach`, `reduce` and `toArray` give promises. The function a helper takes is called with the value and an object holding a `signal`. A `concurrency` option is validated; values are still applied one at a time, in order, where node may run the function for several values at once and keep the output order.

## The writable side

The writable record holds the queued writes, each with its chunk, encoding and callback, their counted length, the corked count, and the ending, ended, finished and need-drain flags.

- `write` converts a string chunk to a `Buffer` when `decodeStrings` allows, which it does by default, and otherwise keeps the string with its encoding. A view chunk becomes a `Buffer` over its bytes. Object mode keeps the chunk as itself. A null chunk and a chunk of the wrong kind throw node's coded errors at once, as an unknown encoding does. `write` gives whether the queued length is below the highWaterMark, and sets the need-drain flag when it is not.
- Queued writes run one at a time through `_write`, or together through `_writev` when the stream gives one and more than one write waits, which is how corked writes arrive. A `_write` or `_writev` that throws throws out of `write`, as node's does, and a writable stream with no `_write` throws `ERR_METHOD_NOT_IMPLEMENTED` from `write`. Write callbacks run on the tick queue with the error the write completed with. When the queue empties after a write filled the stream, `'drain'` is emitted on the tick queue.
- `cork` holds queued writes and `uncork` releases them when the count reaches zero. `end` writes a last chunk when one is given, then `_final` runs, `'prefinish'` is emitted, the end callback runs, and `'finish'` is emitted, in that order. A write after `end` fails its callback with `ERR_STREAM_WRITE_AFTER_END` and destroys the stream with that error, unless the stream already finished and closed, when the callback alone gets the error.
- An error from `_write` destroys the stream with it. Writes still queued fail their callbacks with the stream's error, or `ERR_STREAM_DESTROYED` when it was destroyed with none.

## Duplex and transform streams

A duplex carries both records and `allowHalfOpen`, which defaults to true. With `allowHalfOpen: false`, the readable side ending ends the writable side. The writable side finishing leaves the readable side open, as node's plain duplex does. `readableObjectMode`, `writableObjectMode`, `readableHighWaterMark` and `writableHighWaterMark` set each side apart from the shared `objectMode` and `highWaterMark`.

A transform's `_write` calls `_transform` and pushes what its callback gives to the readable side, holding the write callback while the readable side is full until `_read` releases it. Its `_final` calls `_flush`, pushes what it gives, ends the readable side, and completes the finish, so `'end'` comes before `'finish'`. A transform with no `_transform` throws `ERR_METHOD_NOT_IMPLEMENTED` from `write`. `PassThrough` passes each chunk through unchanged.

`duplexPair` makes two duplexes wired to each other: a write to one pushes to the other's readable side, ending one ends the other's readable side, and destroying one destroys the other with no error of its own.

## Destroy, construct and abort signals

`destroy(error, callback)` marks the stream destroyed and closed at once, keeps the error as `errored`, clears the readable buffer, and calls `_destroy` with the error and a callback. The destroy callback runs with the error `_destroy` completes with, and `'error'` and `'close'` follow on the tick queue in that order, `'error'` only when `_destroy` completed with an error, as node's `onDestroy` goes by it, and `'close'` only when `emitClose` allows. So a `_destroy` that calls back with no error, as `IncomingMessage`'s does when nobody listens for `'error'`, ends the destroy with `'close'` alone. Destroying a destroyed stream calls its callback on the tick queue with no argument and keeps the first error. `_undestroy` clears the destroyed, closed and errored state and the end and finish flags. With `autoDestroy`, which defaults to true, a stream destroys itself when every side it has is done: `'end'` emitted, `'finish'` emitted, or both.

A `_construct` function, from the `construct` option or a subclass, holds reads and writes until its callback runs. An error from the callback, or a destroy that waited for construction, destroys the stream then.

The `signal` option and `addAbortSignal` destroy the stream with an `AbortError` whose code is `ABORT_ERR` when the signal aborts, and on the tick queue when it already has. The signal's own reason is left out of account, as node leaves it. The listener is taken off the signal when the stream closes.

## pipeline, finished and compose

`pipeline` converts each member to a stream (a function or async iterable becomes a duplex driven by it, a sync iterable a readable), pipes them through each other, and watches each with `finished`. An error destroys the streams before the one that errored with no error of their own and the streams after it with the error, and the callback runs once every stream has finished or been destroyed. The destination is given back. `stream.promises.pipeline` and `stream.promises.finished` are the same functions `node:stream/promises` exports, giving promises.

`finished` watches `'end'`, `'finish'`, `'error'` and `'close'`, counts the sides its options name, and calls its callback once: cleanly when the counted sides are done, with the stream's error when it errored, and with `ERR_STREAM_PREMATURE_CLOSE` when it closes first. A stream that already reached an outcome queues the callback with it. The cleanup function it gives takes its listeners off and suppresses the callback. A stream-like object with listener methods and readable or writable state, such as `process.stdout`, is watched the same way. A web `ReadableStream` or `WritableStream` goes to node's `eosWeb`: the callback runs on the tick after the stream's closed promise settles (`is_closed_promise` in `node-web-streams.zig`, node's `kIsClosedPromise`), with the stream's error when it errored, or with an `AbortError` when `options.signal` aborts first.

`compose` pipes its members through each other inside one duplex: writes go to the first, reads come from the last, ending the composed stream ends the first, and an error in any member destroys the composed stream with it. One function member gives a duplex driven by that function, as a pipeline member does. `readable.compose` composes the readable stream with the members given.

## Consumers

`node:stream/consumers` gathers a stream through its async iterator into buffers, then gives the whole of it as text, parsed JSON, a `Buffer`, an `ArrayBuffer`, a `Uint8Array` of bytes, or a `Blob`. A web `ReadableStream` is async iterable, so the consumers read one as they read a node stream. A value that is not async iterable rejects with a `TypeError` whose message is `stream is not async iterable`, and an error from the stream rejects with that error.

## The state checks

`isReadable` and `isWritable` give true or false for a stream and null for a value that is no stream at all, as node gives them. `isDestroyed` gives the same null for a non-stream, and `isErrored` and `isDisturbed` give false. A readable stream is disturbed once it has been read from, ended or destroyed; adding a `data` listener alone leaves it undisturbed. `getDefaultHighWaterMark` and `setDefaultHighWaterMark` read and write the defaults new streams take, 65536 for byte streams and 16 for object mode streams.

## Web streams

`ReadableStream`, `WritableStream` and `TransformStream`, their readers, writers and controllers, the queuing strategies and `TextEncoderStream` and `TextDecoderStream` are globals, and `node:stream/web` exports the same classes. Each instance keeps its working state in a record in a `WeakMap` keyed by the instance. A readable stream queues chunks with their strategy sizes, pulls its source when a read waits or the desired size is above zero, and hands a queued chunk to a waiting read. A byte stream queues bytes, fills BYOB reads from the queue in order, and exposes the first waiting BYOB read as the controller's `byobRequest`, whose `respond` and `respondWithNewView` fulfil it. A writable stream works its write queue one entry at a time, holds the writer's `ready` promise pending while the desired size is at or below zero, and aborts its controller's signal when it errors. A transform stream wires a readable and a writable side to the transformer: a write settles when the transform is done and the readable side wants more, and closing the writable side runs the flush and closes the readable side. `tee` reads the original stream once and enqueues each chunk on both branches. `pipeTo` and `pipeThrough` move chunks through a reader and a writer, honouring `preventClose`, `preventAbort`, `preventCancel` and an abort signal. `values` and `Symbol.asyncIterator` iterate the chunks, cancelling the stream on an early return unless `preventCancel` is set, and `ReadableStream.from` makes a stream over an iterable or async iterable.

`Readable.fromWeb` and `Writable.fromWeb` make node streams over a web stream's reader and writer, cancelling or aborting the web stream when the node stream is destroyed. `Readable.toWeb` and `Writable.toWeb` make web streams over a node stream, through its async iterator and its write callback. `Duplex.fromWeb` and `Duplex.toWeb` do both sides.

`Blob` gathers its parts into bytes: strings as UTF-8, with line endings converted when the endings option is `"native"`, a `Blob`'s bytes, and a copy of a buffer or view's bytes. Its type is lowercased when every character is printable ASCII and empty otherwise. `slice`, `arrayBuffer`, `text`, `bytes`, `stream` and `textStream` read the bytes back. `File` extends `Blob` with a name and a last modified time. `URL.createObjectURL` registers a `Blob` under a `blob:` URL in a registry this module keeps, `URL.revokeObjectURL` drops it, and `buffer.resolveObjectURL` gives a fresh `Blob` over the registered bytes, as node gives. `node:buffer` exports `Blob`, `File` and `resolveObjectURL`, the same classes as the globals.

## What is not here yet

- `CompressionStream` and `DecompressionStream` are globals and `node:stream/web` exports them, over the compression cores [zlib.md](zlib.md) explains.
- A byte stream's enqueue copies the view's bytes rather than transferring its buffer, so the view stays usable after enqueue where node detaches it. A BYOB read that fills from the queue gives a copy of the filled bytes rather than the view itself.
- `process.stdout`, `process.stderr` and `process.stdin` are still the `EventEmitter` streams [node-modules.md](node-modules.md#the-process-global) explains, not `node:stream` streams. Making them writable and readable streams of these classes, with the platform reads and writes behind `_write` and `_read`, is the next step for the process streams.
- The iterator helpers apply their function one value at a time, in order. A `concurrency` option is validated, and node may run the function for several values at once while keeping the output order, where jsn does not.
- A few event orders differ from node where the tick queue and promise jobs interleave: a `readable` event at the end of data and the `end` event after it can arrive a turn later than node's, and the `close` events of a pipeline or a duplex pair can order differently around `finish`.
- A stream's own symbols are `EventEmitter`'s. Node also marks its streams with `Symbol(shapeMode)` set true, where jsn's hold the value `EventEmitter` set.

## What fetch relies on

undici's fetch code, which [fetch.md](fetch.md) explains, reads web streams through node's own functions, so these behave as node's do: `stream.isDisturbed` and `stream.isErrored` read a web stream's disturbed flag and state through `web_stream_flags` in `node-web-streams.zig`, as node's read the `kIsDisturbed` and `kIsErrored` getters; `node:stream/web`'s `ReadableStreamTee(stream, cloneForBranch2)` is a function of the stream, whose second branch gets a copy of each `ArrayBufferView` chunk when `cloneForBranch2` is set, and a tee of a byte stream reads it through the byte path; closing a byte stream fulfils a default reader's waiting read with done, and `byobRequest` is null for such a read; erroring a byte stream rejects every waiting read, default or BYOB, which the record keeps among its pending pull-intos, with the error, as ReadableStreamError rejects the read requests; and `Blob`, `File` and `ReadableStream` have node's `util.inspect` views. A default stream's tee does not structuredClone a chunk that is not a view, as node's would with `cloneForBranch2`, because the web streams module does not depend on `node:internal/globals/clone`.

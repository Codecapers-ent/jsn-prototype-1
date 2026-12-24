// events.on and events.once: the iterator's methods and water marks, pausing and resuming
// the emitter, close events, an error event, throw, return, an abort, the first-argument
// option node's readline uses, and once with a signal and on an EventTarget, plus
// addAbortListener on a signal that has already aborted.

import { EventEmitter, on, once, addAbortListener } from "node:events";

const emitter = new EventEmitter();
emitter.pause = () => console.log("pause");
emitter.resume = () => console.log("resume");
const iterator = on(emitter, "data", { highWaterMark: 2, lowWaterMark: 2, close: ["end"] });
const marks = iterator[Symbol.for("nodejs.watermarkData")];
console.log(Object.getOwnPropertyNames(iterator), iterator[Symbol.asyncIterator]() === iterator, iterator.next.name, iterator.throw.length);
console.log(typeof Object.getPrototypeOf(iterator)[Symbol.asyncIterator], Object.getPrototypeOf(iterator) !== Object.prototype);
emitter.emit("data", 1);
emitter.emit("data", 2, "two");
emitter.emit("data", 3);
console.log(marks.size, marks.high, marks.low, marks.isPaused);
console.log(await iterator.next());
console.log(await iterator.next());
console.log(marks.size, marks.isPaused);
emitter.emit("end");
console.log(await iterator.next(), await iterator.next(), emitter.listenerCount("data"), emitter.listenerCount("error"));

const failing = new EventEmitter();
const errors = on(failing, "data");
const waiting = errors.next();
failing.emit("error", new Error("bad"));
try {
  await waiting;
} catch (error) {
  console.log("rejected", error.message);
}
console.log(await errors.next());

const thrown = on(new EventEmitter(), "x");
try {
  thrown.throw("not an error");
} catch (error) {
  console.log(error.code, error.message);
}
console.log(thrown.throw(new Error("stop")), await thrown.next().catch((error) => error.message), await thrown.next());
const returned = on(new EventEmitter(), "x");
const pending = returned.next();
console.log(await returned.return(), await pending);

const controller = new AbortController();
const aborting = on(new EventEmitter(), "x", { signal: controller.signal });
const next = aborting.next();
controller.abort("why");
try {
  await next;
} catch (error) {
  console.log(error.name, error.cause);
}
try {
  on(new EventEmitter(), "x", { signal: AbortSignal.abort("early") });
} catch (error) {
  console.log("sync", error.name, error.cause);
}
for (const bad of [{ highWaterMark: 0 }, { lowWaterMark: 1.5 }, { highWatermark: "x" }]) {
  try {
    on(new EventEmitter(), "x", bad);
  } catch (error) {
    console.log(error.code, error.message);
  }
}
const both = new EventEmitter();
const array = on(both, ["a", "b"]);
both.emit("a,b", "named by the array's string");
console.log(await array.next());

const target = new EventTarget();
const fromTarget = once(target, "ping");
target.dispatchEvent(new Event("ping"));
console.log((await fromTarget)[0].type);
const onceEmitter = new EventEmitter();
const onceAbort = new AbortController();
const willAbort = once(onceEmitter, "x", { signal: onceAbort.signal });
onceAbort.abort("stop");
console.log(await willAbort.catch((error) => [error.name, error.cause]), onceEmitter.listenerCount("x"), onceEmitter.listenerCount("error"));
console.log(await once(onceEmitter, "x", { signal: AbortSignal.abort(1) }).catch((error) => error.cause));
const pair = once(onceEmitter, "y");
onceEmitter.emit("y", 1, 2);
console.log(await pair);
const errored = once(onceEmitter, "y");
onceEmitter.emit("error", new Error("once failed"));
console.log(await errored.catch((error) => error.message));

const aborted = AbortSignal.abort("done");
const disposable = addAbortListener(aborted, (event) => console.log("abort listener", event.type, event.isTrusted, event.target === aborted, event.eventPhase));
const skipped = addAbortListener(AbortSignal.abort(), () => console.log("never"));
skipped[Symbol.dispose]();
console.log(Object.getPrototypeOf(disposable), typeof disposable[Symbol.dispose]);
await null;
const live = new AbortController();
const removable = addAbortListener(live.signal, () => console.log("never either"));
removable[Symbol.dispose]();
live.abort();

// The helpers of node:events: once and on as promises and async iterators, the listener limits
// of emitters, captured rejections, and the errors node gives for wrong arguments.
import {
  EventEmitter,
  captureRejectionSymbol,
  getEventListeners,
  getMaxListeners,
  on,
  once,
  setMaxListeners,
} from "node:events";

const emitter = new EventEmitter();
setTimeout(() => emitter.emit("ready", 1, "two"), 0);
console.log("once", await once(emitter, "ready"));

setTimeout(() => emitter.emit("error", new Error("failed first")), 0);
try {
  await once(emitter, "ready");
} catch (error) {
  console.log("once rejected", error.message, emitter.listenerCount("ready"), emitter.listenerCount("error"));
}

const stream = new EventEmitter();
setTimeout(() => {
  stream.emit("item", "a");
  stream.emit("item", "b", "c");
  stream.emit("end");
}, 0);
for await (const args of on(stream, "item", { close: ["end"] })) {
  console.log("item", args);
}
console.log("listeners after", stream.eventNames());

const broken = new EventEmitter();
setTimeout(() => broken.emit("error", new Error("stream broke")), 0);
try {
  for await (const args of on(broken, "item")) {
    console.log("never", args);
  }
} catch (error) {
  console.log("on rejected", error.message);
}

const early = new EventEmitter();
const iterator = on(early, "item");
early.emit("item", 1);
early.emit("item", 2);
console.log(await iterator.next(), await iterator.next());
console.log(await iterator.return(), early.listenerCount("item"));

const limited = new EventEmitter();
function listener() {}
limited.on("x", listener);
console.log(getEventListeners(limited, "x")[0] === listener, getMaxListeners(limited));
setMaxListeners(3, limited);
console.log(getMaxListeners(limited), new EventEmitter().getMaxListeners());

const capturing = new EventEmitter({ captureRejections: true });
capturing.on("job", async () => {
  throw new Error("job failed");
});
capturing.on("error", (error) => console.log("captured", error.message));
capturing.emit("job");
await new Promise((resolve) => setTimeout(resolve, 0));

const custom = new EventEmitter({ captureRejections: true });
custom[captureRejectionSymbol] = (error, name, ...args) => console.log("rejection", error.message, name, args);
custom.on("work", async (value) => {
  throw new Error(`work ${value} failed`);
});
custom.emit("work", 7);
await new Promise((resolve) => setTimeout(resolve, 0));

const wrong = [
  () => emitter.on("x", 1),
  () => emitter.on("x", "it's"),
  () => emitter.setMaxListeners(-1),
  () => emitter.setMaxListeners("a"),
  () => { EventEmitter.defaultMaxListeners = NaN; },
  () => { EventEmitter.captureRejections = 1; },
  () => getEventListeners({}, "x"),
  () => getMaxListeners(1),
  () => setMaxListeners(1, {}),
  () => on(emitter, "x", { highWaterMark: 0 }),
  () => new EventEmitter({ captureRejections: "yes" }),
];
for (const call of wrong) {
  try {
    call();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
for (const call of [() => once(emitter, "x", null), () => once(emitter, "x", { signal: 1 }), () => once({}, "x")]) {
  try {
    await call();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

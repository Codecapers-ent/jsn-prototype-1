// The helpers of node:events with an EventTarget: listenerCount and getEventListeners, which
// count and list its listeners, the listener limit of an EventTarget, once with an EventTarget,
// and listenerCount with an EventEmitter and with a value that is neither.
import events, { EventEmitter, getEventListeners, getMaxListeners, listenerCount, once, setMaxListeners } from "node:events";

const target = new EventTarget();
const handler = () => {};
const object = { handleEvent() {} };
target.addEventListener("a", handler);
target.addEventListener("a", object);
target.addEventListener("a", handler, true);
console.log(listenerCount(target, "a"), listenerCount(target, "b"));
console.log(getEventListeners(target, "a").length, getEventListeners(target, "a")[1] === object, getEventListeners(target, "b"));
console.log(events.listenerCount === listenerCount, EventEmitter.listenerCount === listenerCount);

const emitter = new EventEmitter();
emitter.on("x", handler);
console.log(listenerCount(emitter, "x"));
try {
  listenerCount({}, "x");
} catch (error) {
  console.log(error.code, error.message);
}

console.log(getMaxListeners(target));
setMaxListeners(3, target);
console.log(getMaxListeners(target));

setTimeout(() => target.dispatchEvent(new Event("ready")), 1);
const [event] = await once(target, "ready");
console.log("once", event.type, listenerCount(target, "ready"));

// node:events as node v26 lays it out: the constructor's own properties in order with their
// descriptors and function names, the prototype's, EventEmitterAsyncResource made on first
// use, and the defaultMaxListeners named export, which keeps its value until
// module.syncBuiltinESMExports() runs.

import events, { defaultMaxListeners, EventEmitter } from "node:events";
import { syncBuiltinESMExports } from "node:module";

const describe = (target, key) => {
  const d = Object.getOwnPropertyDescriptor(target, key);
  const kind = "value" in d ? `value ${typeof d.value}` : `get ${d.get && d.get.name} set ${d.set && d.set.name}`;
  return `${String(key)}: ${kind} ${d.enumerable} ${d.configurable} ${d.writable}`;
};
console.log(events === EventEmitter, Object.keys(EventEmitter).join(","));
for (const key of Reflect.ownKeys(EventEmitter)) console.log(describe(EventEmitter, key));
for (const key of Reflect.ownKeys(EventEmitter.prototype)) console.log(describe(EventEmitter.prototype, key));
for (const name of ["once", "on", "getEventListeners", "getMaxListeners", "listenerCount", "addAbortListener", "setMaxListeners", "init"]) {
  const f = EventEmitter[name];
  console.log(name, JSON.stringify(f.name), f.length, typeof f.prototype);
}
const A = EventEmitter.EventEmitterAsyncResource;
console.log(A === EventEmitter.EventEmitterAsyncResource, A.name, A.length, Object.getOwnPropertyNames(A.prototype).join(","));
const named = new A("by string");
console.log(named.asyncResource.constructor.name, typeof named.asyncId, named.asyncResource.eventEmitter === named);
class Sub extends A {}
const sub = new Sub();
console.log(sub.asyncResource.eventEmitter === sub);
try {
  new A({ name: 1 });
} catch (error) {
  console.log(error.code, error.message);
}
try {
  new Sub({ name: 1 });
} catch (error) {
  console.log("Sub skips the name check and AsyncResource gets the number:", error.code);
}
sub.on("x", function () {
  console.log("emitted in scope", this === sub);
});
console.log(sub.emit("x"));

EventEmitter.defaultMaxListeners = 4;
console.log(defaultMaxListeners, EventEmitter.defaultMaxListeners);
syncBuiltinESMExports();
console.log(defaultMaxListeners);
EventEmitter.defaultMaxListeners = 10;
try {
  EventEmitter.defaultMaxListeners = -1;
} catch (error) {
  console.log(error.code);
}
try {
  EventEmitter.captureRejections = "yes";
} catch (error) {
  console.log(error.code, error.message);
}

const shaped = new EventEmitter();
shaped.on("a", () => {});
shaped.on("b", () => {});
shaped.on("b", () => {});
console.log(shaped.eventNames(), shaped.listenerCount("b"), shaped.listenerCount("b", () => {}));
shaped.removeAllListeners("b");
console.log(shaped.eventNames(), shaped._eventsCount);
shaped.removeAllListeners();
console.log(shaped.eventNames(), Object.getPrototypeOf(shaped._events));
const withMax = new EventEmitter();
withMax._maxListeners = 0;
EventEmitter.init.call(withMax);
console.log(Object.hasOwn(withMax, "_maxListeners"), withMax._maxListeners);

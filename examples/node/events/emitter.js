// EventEmitter: adding, ordering and removing listeners, the events an emitter emits about its
// own listeners, errors with and without a listener, and subclasses written as classes and as
// functions.
import EventEmitter, { errorMonitor } from "node:events";

const emitter = new EventEmitter();
const order = [];
emitter.on("newListener", (name) => order.push(`new ${String(name)}`));
emitter.on("removeListener", (name) => order.push(`removed ${String(name)}`));

function first(value) {
  order.push(`first ${value}`);
}
emitter.on("data", first);
emitter.prependListener("data", (value) => order.push(`prepended ${value}`));
emitter.once("data", (value) => order.push(`once ${value}`));
emitter.prependOnceListener("data", (value) => order.push(`prepended once ${value}`));
console.log(emitter.emit("data", 1), emitter.emit("data", 2), emitter.emit("nothing"));
console.log(order.join("\n"));

const symbol = Symbol("tick");
emitter.on(symbol, () => {});
console.log(emitter.eventNames());
console.log(emitter.listenerCount("data"), emitter.listenerCount("data", first), emitter.listenerCount("none"));
console.log(emitter.listeners("data").length, emitter.rawListeners("data").length);

const wrapped = new EventEmitter();
function handler() {}
wrapped.once("ready", handler);
console.log(wrapped.listeners("ready")[0] === handler, wrapped.rawListeners("ready")[0] === handler);
console.log(wrapped.rawListeners("ready")[0].listener === handler);
wrapped.off("ready", handler);
console.log(wrapped.listenerCount("ready"), wrapped.eventNames());

order.length = 0;
emitter.removeAllListeners("data");
emitter.removeAllListeners();
console.log(order.join("\n"));
console.log(emitter.eventNames(), emitter.listenerCount("removeListener"));

const failing = new EventEmitter();
try {
  failing.emit("error", new TypeError("bad input"));
} catch (error) {
  console.log("caught", error.name, error.message);
}
try {
  failing.emit("error", { reason: "no listener" });
} catch (error) {
  console.log("caught", error.name, error.code, error.message, error.context);
  console.log(String(error));
}
failing.on(errorMonitor, (error) => console.log("monitor", error.message));
failing.on("error", (error) => console.log("handled", error.message));
failing.emit("error", new Error("watched"));

console.log(emitter.getMaxListeners(), EventEmitter.defaultMaxListeners);
// A limit of 0 is no limit, so node gives no warning for the third listener.
emitter.setMaxListeners(0);
for (let index = 0; index < 3; index++) {
  emitter.on("many", () => {});
}
console.log(emitter.getMaxListeners(), emitter.listenerCount("many"));

class Clock extends EventEmitter {
  tick() {
    this.emit("tick", "tock");
  }
}
const clock = new Clock();
clock.on("tick", function (sound) {
  console.log("class", sound, this === clock);
});
clock.tick();

function Legacy() {
  EventEmitter.call(this);
}
Object.setPrototypeOf(Legacy.prototype, EventEmitter.prototype);
const legacy = new Legacy();
legacy.on("go", (a, b) => console.log("legacy", a + b));
legacy.emit("go", 2, 3);
console.log(legacy instanceof EventEmitter, Object.keys(legacy));

console.log(new EventEmitter());
console.log(EventEmitter.EventEmitter === EventEmitter, typeof EventEmitter.init, EventEmitter.usingDomains);

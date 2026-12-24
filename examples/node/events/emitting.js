// EventEmitter while it emits: a listener added or taken off during an emit goes to a copy
// of the listener array, so the emit in progress runs the listeners it started with, the
// count of emits in progress goes back down when a listener throws, a once listener takes
// itself off before it runs, and an unhandled 'error' event's error gets the function the
// fatal exception printer calls to add where the event was emitted.

import { EventEmitter } from "node:events";

const emitter = new EventEmitter();
const first = () => {
  console.log("first");
  emitter.on("go", () => console.log("added during the emit"));
  emitter.removeListener("go", second);
};
const second = () => console.log("second, taken off during the emit");
emitter.on("go", first);
emitter.on("go", second);
const before = emitter._events.go;
emitter.emit("go");
console.log(before === emitter._events.go, emitter.listenerCount("go"), before.length);
emitter.emit("go");

const throwing = new EventEmitter();
throwing.on("x", () => {
  throw new Error("listener threw");
});
throwing.on("x", () => console.log("not reached"));
try {
  throwing.emit("x");
} catch (error) {
  console.log(error.message);
}
const list = throwing._events.x;
throwing.on("x", () => console.log("third"));
console.log(list === throwing._events.x, throwing.listenerCount("x"));

const once = new EventEmitter();
once.once("y", function (value) {
  console.log("once", value, this === once, once.listenerCount("y"));
});
const wrapper = once.rawListeners("y")[0];
console.log(wrapper.name, wrapper.length, typeof wrapper.listener);
once.emit("y", 1);
once.emit("y", 2);
wrapper(3);

const warned = new EventEmitter();
warned.setMaxListeners(1);
process.removeAllListeners("warning");
process.on("warning", (warning) => console.log(warning.name, warning.count, warning.type));
warned.on("z", () => {});
warned.on("z", () => {});
warned.on("z", () => {
  warned.on("z", () => {});
});
warned.emit("z");
console.log(warned._events.z.warned, warned._events.z.length);

class Mine extends EventEmitter {}
const mine = new Mine();
const symbols = (error) => Object.getOwnPropertySymbols(error).map(String);
try {
  mine.emit("error", new Error("boom"));
} catch (error) {
  console.log(error.message, symbols(error));
  const enhance = error[Object.getOwnPropertySymbols(error)[0]];
  console.log(typeof enhance, enhance.name, enhance.length);
  const text = enhance();
  console.log(text.includes("\nEmitted 'error' event on Mine instance at:\n"), text.startsWith(error.stack));
}
try {
  new EventEmitter().emit("error", new Error("plain"));
} catch (error) {
  const text = error[Object.getOwnPropertySymbols(error)[0]]();
  console.log(text.includes("\nEmitted 'error' event at:\n"));
}
try {
  new EventEmitter().emit("error", { not: "an error" });
} catch (error) {
  console.log(error.code, error.message, error.context, symbols(error));
}
const frozen = Object.freeze(new Error("frozen"));
try {
  new EventEmitter().emit("error", frozen);
} catch (error) {
  console.log(error === frozen, symbols(error));
}

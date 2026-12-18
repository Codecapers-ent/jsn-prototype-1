//
// The MaxListenersExceededWarning an EventEmitter gives once more listeners than its
// maximum are added for one event: once per event, through process.emitWarning, which also
// writes it on standard error. console.error is replaced to write the process id as <pid>,
// since it differs from run to run.
//
import { EventEmitter } from "node:events";

const write = console.error;
console.error = (...args) => {
  write(args.join(" ").replace(/\(node:\d+\)/, "(node:<pid>)"));
};
process.on("warning", (warning) => {
  console.log(warning.name, warning.emitter === emitter, String(warning.type), warning.count, Object.keys(warning));
  console.log(warning.message);
});
const emitter = new EventEmitter();
emitter.setMaxListeners(1);
for (let index = 0; index < 3; index++) {
  emitter.on("data", () => {});
}
const tick = Symbol("tick");
emitter.on(tick, () => {});
emitter.on(tick, () => {});
const unlimited = new EventEmitter();
unlimited.setMaxListeners(0);
for (let index = 0; index < 20; index++) {
  unlimited.on("data", () => {});
}
const crowded = new EventEmitter();
for (let index = 0; index < 11; index++) {
  crowded.prependListener("ready", () => {});
}
console.log("listeners added");

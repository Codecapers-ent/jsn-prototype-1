// node:perf_hooks' timerify: timed calls and constructions queue 'function' entries for observers.
import { performance, PerformanceObserver, timerify } from "node:perf_hooks";
import util from "node:util";
console.log(timerify === performance.timerify, timerify.length, timerify.name);
function add(a, b) { return a + b; }
const timed = timerify(add);
console.log(timed.name, timed.length, Object.getOwnPropertyDescriptor(timed, "name"), Object.getOwnPropertyDescriptor(timed, "length"));
class Point { constructor(x) { this.x = x; } }
const TimedPoint = performance.timerify(Point);
const seen = [];
const observer = new PerformanceObserver((list) => {
  for (const entry of list.getEntries()) {
    console.log(entry.name, entry.entryType, typeof entry.startTime, entry.duration >= 0, entry.detail, entry[0], entry[1], Object.keys(entry));
    const json = entry.toJSON();
    console.log(Object.keys(json), json.detail, Object.prototype.toString.call(entry), entry.constructor.name);
    console.log(Object.getOwnPropertyNames(Object.getPrototypeOf(entry)), Object.keys(Object.getPrototypeOf(entry)));
  }
  console.log(util.inspect(list.getEntries()[0]).replace(/(startTime|duration): [^,\n]+/g, "$1: N"));
  seen.push(list.getEntries().length);
});
observer.observe({ type: "function" });
console.log(timed(2, 3), new TimedPoint(7), TimedPoint.name);
const asyncTimed = timerify(async function slow(v) { return v * 2; });
const promise = asyncTimed(21);
console.log(promise instanceof Promise);
promise.then((v) => console.log("resolved", v));
const thisTimed = timerify(function who() { return this.label; });
console.log(thisTimed.call({ label: "me" }));
const anon = timerify(() => 1);
console.log(JSON.stringify(anon.name), anon());
for (const bad of [[1], [() => {}, 1], [() => {}, { histogram: 1 }], [() => {}, { histogram: {} }]]) {
  try { timerify(...bad); console.log("ok"); } catch (e) { console.log(e.code, e.message); }
}
try { new (Object.getPrototypeOf(performance).timerify(add))(); } catch (e) { console.log(e.message); }
setTimeout(() => console.log(seen), 5);

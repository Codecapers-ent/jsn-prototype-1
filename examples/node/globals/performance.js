// The global performance object and node:perf_hooks: marks, measures and the entry buffers.
import * as perfHooks from "node:perf_hooks";

console.log(perfHooks.performance === performance, perfHooks.default.PerformanceMark === PerformanceMark);
console.log(typeof performance.now(), performance.now() >= 0, performance.timeOrigin > 1e12);
console.log(Object.prototype.toString.call(performance), performance instanceof EventTarget);

const start = performance.mark("start", { startTime: 10, detail: { step: 1 } });
console.log(start);
console.log(start.name, start.entryType, start.startTime, start.duration, start.detail);
performance.mark("middle", { startTime: 25 });
performance.mark("end", { startTime: 40.5 });

console.log(performance.measure("whole", "start", "end").duration);
console.log(performance.measure("from-options", { start: "start", duration: 5 }).toJSON());
console.log(performance.measure("to-end", { end: "end", duration: 0.5 }).startTime);
console.log(performance.measure("numbers", { start: 1, end: 3, detail: [1, 2] }));

const list = performance.getEntries().map((entry) => `${entry.entryType} ${entry.name} ${entry.startTime}`);
console.log(list);
console.log(performance.getEntriesByType("mark").length, performance.getEntriesByType("measure").length);
console.log(performance.getEntriesByName("middle").length, performance.getEntriesByName("middle", "measure").length);

performance.clearMarks("middle");
console.log(performance.getEntriesByType("mark").map((entry) => entry.name));
performance.clearMeasures();
console.log(performance.getEntriesByType("measure").length);
console.log(JSON.stringify(performance.getEntriesByName("end")[0]));

class Lap extends PerformanceMark {}
const lap = new Lap("lap", { startTime: 3 });
console.log(lap instanceof PerformanceEntry, lap.constructor.name, String(lap));
console.log(Object.keys(PerformanceEntry.prototype), Object.keys(PerformanceMark.prototype));

const failures = [
  () => new PerformanceEntry(),
  () => new Performance(),
  () => performance.measure("missing", "no-such-mark"),
  () => performance.mark(),
  () => performance.mark("nodeStart"),
  () => performance.mark("early", { startTime: -1 }),
  () => performance.measure("all", { start: 1, end: 2, duration: 3 }),
  () => performance.measure("both", { start: 1 }, "end"),
  () => performance.now.call({}),
];
for (const failure of failures) {
  try {
    failure();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

// performance.nodeTiming, performance.eventLoopUtilization and performance.toJSON. The times
// change from run to run, so the example prints what holds of them, not the times themselves.
import { eventLoopUtilization, performance } from "node:perf_hooks";

const timing = performance.nodeTiming;
const hide = (text) => text.replace(/-?\d+(\.\d+)?(e[+-]\d+)?/g, "<n>").replace("v<n>Start", "v8Start");

console.log(timing.name, timing.entryType, timing.startTime, timing.constructor.name);
console.log(timing instanceof PerformanceEntry, typeof timing.duration);
console.log(timing.nodeStart >= 0, timing.v8Start >= timing.nodeStart);
console.log(timing.environment >= timing.v8Start, timing.bootstrapComplete >= timing.environment);
console.log("before the loop:", timing.loopStart, timing.loopExit);
console.log(hide(JSON.stringify(timing)));
console.log(hide(JSON.stringify(Object.keys(performance.toJSON()))));

console.log(eventLoopUtilization === performance.eventLoopUtilization);
console.log(performance.eventLoopUtilization());
console.log(performance.eventLoopUtilization({ idle: 10, active: 30 }, { idle: 5, active: 10 }));

const boot = performance.measure("boot", "nodeStart", "bootstrapComplete");
console.log(boot.startTime === timing.nodeStart, boot.duration === timing.bootstrapComplete - timing.nodeStart);
try {
  performance.mark("loopStart");
} catch (error) {
  console.log(error.code, error.message);
}

const before = performance.eventLoopUtilization();
setTimeout(() => {
  console.log("in the loop:", timing.loopStart > 0, timing.loopExit, timing.idleTime >= 0);
  const now = performance.eventLoopUtilization();
  console.log(now.idle >= 0, now.active >= 0, now.utilization >= 0 && now.utilization <= 1);
  const since = performance.eventLoopUtilization(now);
  console.log(Object.keys(since), since.idle >= 0);
  console.log(Object.keys(performance.eventLoopUtilization(now, before)));
  process.on("exit", () => console.log("at exit:", timing.loopExit >= timing.loopStart));
}, 30);

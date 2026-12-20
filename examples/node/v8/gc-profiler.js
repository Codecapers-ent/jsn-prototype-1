// node:v8's GCProfiler: start and stop give the profile's keys, and stopping again or
// without a start gives undefined. How many collections a program sees, and their figures,
// differ from engine to engine, so the example prints the shape of the profile.
import { GCProfiler } from "node:v8";

console.log(GCProfiler.length, Object.getOwnPropertyNames(GCProfiler.prototype), typeof GCProfiler.prototype[Symbol.dispose]);
const unused = new GCProfiler();
console.log(unused.stop());
const profiler = new GCProfiler();
profiler.start();
profiler.start();
const garbage = [];
for (let round = 0; round < 2000; round++) {
  garbage.push({ round, text: "x".repeat(100) });
  if (garbage.length > 100) {
    garbage.length = 0;
  }
}
const profile = profiler.stop();
console.log(Object.keys(profile), profile.version, typeof profile.startTime, profile.endTime >= profile.startTime);
console.log(Array.isArray(profile.statistics), profiler.stop());
const entryKeys = "gcType,beforeGC,cost,afterGC";
const statisticsKeys = "totalHeapSize,totalHeapSizeExecutable,totalPhysicalSize,totalAvailableSize,totalGlobalHandlesSize,usedGlobalHandlesSize,usedHeapSize,heapSizeLimit,mallocedMemory,externalMemory,peakMallocedMemory";
console.log(profile.statistics.every((entry) =>
  Object.keys(entry).join() === entryKeys &&
  Object.keys(entry.beforeGC.heapStatistics).join() === statisticsKeys &&
  entry.afterGC.heapSpaceStatistics.length === entry.beforeGC.heapSpaceStatistics.length &&
  typeof entry.cost === "number"));
try {
  GCProfiler.prototype.start.call({});
} catch (error) {
  console.log(error.name, error.message);
}
{
  using disposed = new GCProfiler();
  disposed.start();
}
console.log("disposed");

// node:perf_hooks' PerformanceObserver: observers get marks and measures of their types in one immediate.
import { PerformanceObserver, PerformanceObserverEntryList, performance } from "node:perf_hooks";
console.log(PerformanceObserver.supportedEntryTypes, Object.isFrozen(PerformanceObserver.supportedEntryTypes));
console.log(globalThis.PerformanceObserver === PerformanceObserver, typeof PerformanceObserverEntryList);
const seen = [];
const obs = new PerformanceObserver(function (list, observer) {
  console.log("callback", this === obs, observer === obs, list instanceof PerformanceObserverEntryList);
  console.log(list.getEntries().map((e) => `${e.entryType}:${e.name}:${e.startTime}`));
  console.log(list.getEntriesByType("mark").length, list.getEntriesByName("b").length, list.getEntriesByName("b", "measure").length);
  console.log(list);
  console.log(Object.prototype.toString.call(list));
});
console.log(obs);
obs.observe({ entryTypes: ["mark", "measure", "bogus", "mark"] });
console.log(obs);
performance.mark("b", { startTime: 20 });
performance.mark("a", { startTime: 5 });
performance.measure("m", "a", "b");
console.log(obs);
console.log("sync end");
for (const bad of [undefined, 1, {}, { entryTypes: "mark" }, { entryTypes: ["mark"], type: "mark" }]) {
  try { new PerformanceObserver(() => {}).observe(bad); console.log("ok", bad); } catch (e) { console.log(e.name, e.code, e.message); }
}
try { obs.observe({ type: "mark" }); } catch (e) { console.log(e.name, e.message); }
try { new PerformanceObserver(1); } catch (e) { console.log(e.code); }
try { new PerformanceObserverEntryList(); } catch (e) { console.log(e.code); }
try { PerformanceObserver.prototype.takeRecords.call({}); } catch (e) { console.log(e.name, e.message); }
try { PerformanceObserverEntryList.prototype.getEntries.call({}); } catch (e) { console.log(e.code, e.message); }
const single = new PerformanceObserver((list) => console.log("single", list.getEntries().map((e) => e.name)));
single.observe({ type: "mark", buffered: true });
single.observe({ type: "unknown" });
try { single.observe({ entryTypes: ["mark"] }); } catch (e) { console.log(e.name, e.message); }
const taker = new PerformanceObserver(() => console.log("never"));
taker.observe({ type: "measure" });
performance.measure("n", { start: 1, end: 2 });
console.log(taker.takeRecords().map((e) => e.name), taker.takeRecords());
setTimeout(() => { obs.disconnect(); single.disconnect(); taker.disconnect(); performance.mark("after"); console.log(obs); }, 5);

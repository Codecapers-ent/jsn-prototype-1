//
// The node:perf_hooks module and the performance global: the export names and
// their types, that the module's performance is the global performance, the
// classes are the globals, and readings that stay the same on every machine,
// such as types, key orders and relations between times. No raw timing is
// printed, because it differs from run to run.
//

import perfHooks, {
  Performance,
  PerformanceEntry,
  PerformanceMark,
  PerformanceMeasure,
  PerformanceObserver,
  PerformanceObserverEntryList,
  PerformanceResourceTiming,
  monitorEventLoopDelay,
  eventLoopUtilization,
  timerify,
  createHistogram,
  createSlidingWindowHistogram,
  importHistogram,
  performance as modulePerformance,
  constants,
} from "node:perf_hooks"
import perfHooksBare from "perf_hooks"

console.log(perfHooks === perfHooksBare, modulePerformance === performance)
console.log(Object.keys(perfHooks).join(" "))
console.log(Object.keys(perfHooks).map(name => typeof perfHooks[name]).join(" "))
console.log(Object.keys(perfHooks).map(name => {
  if (typeof perfHooks[name] === "function") {
    return perfHooks[name].length
  }
  return "-"
}).join(" "))
console.log(
  Performance === globalThis.Performance,
  PerformanceEntry === globalThis.PerformanceEntry,
  PerformanceMark === globalThis.PerformanceMark,
  PerformanceMeasure === globalThis.PerformanceMeasure,
  PerformanceObserver === globalThis.PerformanceObserver,
  PerformanceObserverEntryList === globalThis.PerformanceObserverEntryList,
  PerformanceResourceTiming === globalThis.PerformanceResourceTiming,
)
console.log(performance instanceof Performance, performance instanceof EventTarget)
console.log(typeof performance.now(), performance.now() >= 0)
console.log(typeof performance.timeOrigin, performance.timeOrigin > 0)
console.log(
  Math.abs(performance.timeOrigin + performance.now() - Date.now()) < 1000,
)
console.log(Object.keys(performance.toJSON()).join(" "))
console.log(performance.nodeTiming.name, performance.nodeTiming.entryType)
console.log(
  performance.nodeTiming.startTime,
  typeof performance.nodeTiming.loopStart,
  typeof performance.nodeTiming.loopExit,
  performance.nodeTiming.idleTime >= 0,
  Object.keys(performance.nodeTiming.toJSON()).join(" "),
)
console.log(
  performance.nodeTiming.nodeStart <= performance.nodeTiming.v8Start,
  performance.nodeTiming.v8Start <= performance.nodeTiming.environment,
  performance.nodeTiming.environment <= performance.nodeTiming.bootstrapComplete,
  performance.nodeTiming.bootstrapComplete <= performance.nodeTiming.duration,
)
console.log(Object.keys(constants).join(" "))
console.log(
  constants.NODE_PERFORMANCE_GC_MAJOR,
  constants.NODE_PERFORMANCE_GC_MINOR,
  constants.NODE_PERFORMANCE_GC_INCREMENTAL,
  constants.NODE_PERFORMANCE_GC_FLAGS_NO,
)
const constantsDescriptor = Object.getOwnPropertyDescriptor(perfHooks, "constants")
console.log(
  constantsDescriptor.writable,
  constantsDescriptor.enumerable,
  constantsDescriptor.configurable,
)
console.log(PerformanceObserver.supportedEntryTypes.join(" "))
console.log(
  PerformanceObserver.supportedEntryTypes ===
    PerformanceObserver.supportedEntryTypes,
  Object.isFrozen(PerformanceObserver.supportedEntryTypes),
)
console.log(
  typeof monitorEventLoopDelay,
  typeof eventLoopUtilization,
  typeof timerify,
  typeof createHistogram,
  typeof createSlidingWindowHistogram,
  typeof importHistogram,
)
console.log(performance.eventLoopUtilization === eventLoopUtilization)
console.log(performance.timerify === timerify)
const utilization = eventLoopUtilization()
console.log(Object.keys(utilization).join(" "))
console.log(
  utilization.idle >= 0,
  utilization.active >= 0,
  utilization.utilization >= 0,
  utilization.utilization <= 1,
)
const difference = eventLoopUtilization(utilization)
console.log(
  difference.idle >= 0,
  difference.active >= 0,
  difference.utilization >= 0,
  difference.utilization <= 1,
)
for (const name of ["Performance", "PerformanceEntry", "PerformanceMeasure"]) {
  try {
    new perfHooks[name]()
    console.log(name, "constructed")
  } catch (error) {
    console.log(name, error.name, error.code)
  }
}

//
// Before the event loop starts, event loop utilization gives zero readings
// and nodeTiming.loopStart is -1. On the next immediate the loop has
// started and loopStart is a time since the origin.
//
console.log(eventLoopUtilization({ idle: 10, active: 30 }, { idle: 30, active: 70 }))
console.log(performance.nodeTiming.loopStart)
setImmediate(() => {
  console.log(performance.nodeTiming.loopStart >= 0)
  console.log(eventLoopUtilization({ idle: 10, active: 30 }, { idle: 30, active: 70 }))
})

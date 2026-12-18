//
// Marks and measures: making them with explicit start times so the durations
// are exact, reading the entries back by name and by type, the detail a mark
// carries, clearing marks and measures, and the errors a missing mark and
// invalid measure options throw. Every printed time comes from an explicit
// start time, so the output is the same on every machine.
//

import { inspect } from "node:util"
import { performance, PerformanceMark } from "node:perf_hooks"

performance.clearMarks()
performance.clearMeasures()

const first = performance.mark("first", { startTime: 10, detail: { step: 1 } })
console.log(first.name, first.entryType, first.startTime, first.duration)
console.log(first.detail.step, first instanceof PerformanceMark)
performance.mark("second", { startTime: 25 })
const measure = performance.measure("span", "first", "second")
console.log(measure.name, measure.entryType, measure.startTime, measure.duration)
console.log(measure.detail)
const byOptions = performance.measure("options", {
  start: "first",
  end: "second",
  detail: "kept",
})
console.log(byOptions.startTime, byOptions.duration, byOptions.detail)
const byDuration = performance.measure("duration", { start: 5, duration: 7 })
console.log(byDuration.startTime, byDuration.duration)
console.log(performance.getEntries().map(entry => entry.name).join(" "))
console.log(performance.getEntriesByType("mark").map(entry => entry.name).join(" "))
console.log(performance.getEntriesByName("first").length)
console.log(performance.getEntriesByName("first", "mark").length)
console.log(performance.getEntriesByName("first", "measure").length)
console.log(Object.keys(first.toJSON()).join(" "))
console.log(first.toJSON().detail.step)
const made = new PerformanceMark("made", { startTime: 3 })
console.log(made.name, made.entryType, made.startTime, made.duration, made.detail)
try {
  performance.measure("missing", "nope")
} catch (error) {
  console.log(error.name, error.code, error.message)
}
try {
  performance.measure("invalid", { start: 0, end: 2, duration: 1 })
} catch (error) {
  console.log(error.name, error.code)
}
try {
  performance.mark()
} catch (error) {
  console.log(error.name, error.code)
}
try {
  performance.mark("negative", { startTime: -1 })
} catch (error) {
  console.log(error.name, error.code, error.message)
}
performance.clearMarks("first")
console.log(performance.getEntriesByType("mark").map(entry => entry.name).join(" "))
performance.clearMeasures()
console.log(performance.getEntries().map(entry => entry.name).join(" "))
performance.clearMarks()
console.log(performance.getEntries().length)
const nowMark = performance.mark("now")
console.log(nowMark.startTime >= 0, nowMark.startTime <= performance.now())
performance.clearMarks()

//
// A mark made with the constructor registers its time for measure without
// entering the buffer, a duration alone measures from the origin to now,
// and names convert as node converts them.
//
performance.clearMarks()
performance.clearMeasures()
new PerformanceMark("registered", { startTime: 4 })
console.log(performance.getEntries().length)
console.log(performance.measure("from-registered", "registered", 9).duration)
console.log(performance.measure("duration-only", { duration: -1 }).startTime)
console.log(performance.mark(42, { startTime: 1 }).name)
console.log(performance.getEntriesByName(42).length)
try {
  performance.mark("nodeStart")
} catch (error) {
  console.log(error.name, error.code)
}
try {
  performance.measure("both", { start: 0 }, 5)
} catch (error) {
  console.log(error.name, error.code)
}
performance.clearMarks()
performance.clearMeasures()

//
// Inspecting an entry gives its class name and fields, with the detail
// inspected to the depth util.inspect gives.
//
const inspected = performance.mark("inspected", {
  startTime: 3,
  detail: { a: { b: 1 } },
})
console.log(inspect(inspected))
console.log(inspect(inspected, { depth: 0 }))
console.log(inspect([inspected], { depth: 0 }))

//
// PerformanceObserver and timerify: observing marks and measures, taking the
// records at once and receiving them in the callback, the buffered form
// giving entries already recorded, disconnecting, and a timerified function
// recording a function entry. The names printed are fixed; no timing is
// printed.
//

import { performance, PerformanceObserver, timerify } from "node:perf_hooks"

performance.clearMarks()
performance.clearMeasures()

const taken = new PerformanceObserver(() => {})
taken.observe({ entryTypes: ["mark", "measure"] })
performance.mark("taken-mark")
performance.measure("taken-measure", { start: 0, duration: 1 })
console.log(taken.takeRecords().map(entry => entry.name).join(" "))
console.log(taken.takeRecords().length)
taken.disconnect()

const buffered = new PerformanceObserver(() => {})
buffered.observe({ type: "mark", buffered: true })
console.log(buffered.takeRecords().map(entry => entry.name).join(" "))
buffered.disconnect()

function add(first, second) {
  return first + second
}

const functionObserver = new PerformanceObserver(() => {})
functionObserver.observe({ type: "function" })
const timerified = timerify(add)
console.log(timerified.name, timerified.length, timerified(2, 3))
console.log(performance.getEntriesByType("function").length)
const functionEntry = functionObserver.takeRecords()[0]
functionObserver.disconnect()
console.log(
  functionEntry.entryType,
  functionEntry.duration >= 0,
  functionEntry[0],
  functionEntry[1],
)

const delivered = new PerformanceObserver((list, observer) => {
  console.log(list.getEntries().map(entry => entry.name).join(" "))
  console.log(list.getEntriesByType("mark").length, observer === delivered)
  delivered.disconnect()
  performance.mark("after-disconnect")
  console.log(delivered.takeRecords().length)
})
delivered.observe({ type: "mark" })
performance.mark("delivered-mark")
console.log("queued")

try {
  new PerformanceObserver(1)
} catch (error) {
  console.log(error.name, error.code)
}
try {
  delivered.observe({})
} catch (error) {
  console.log(error.name, error.code)
}
try {
  timerify(1)
} catch (error) {
  console.log(error.name, error.code)
}

//
// Observing one type and then another delivers both, an unsupported type
// observes nothing, and disconnecting lets the observer change form.
//
const twoTypes = new PerformanceObserver(() => {})
twoTypes.observe({ type: "mark" })
twoTypes.observe({ type: "measure" })
performance.mark("two-mark")
performance.measure("two-measure", { start: 0, duration: 1 })
console.log(twoTypes.takeRecords().map(entry => entry.name).join(" "))
twoTypes.disconnect()
twoTypes.observe({ entryTypes: ["mark", "nope", 1] })
performance.mark("after-disconnect-form")
console.log(twoTypes.takeRecords().map(entry => entry.name).join(" "))
twoTypes.disconnect()
const unsupported = new PerformanceObserver(() => {})
unsupported.observe({ type: "nope" })
performance.mark("not-observed")
console.log(unsupported.takeRecords().length)
unsupported.disconnect()
performance.clearMarks()
performance.clearMeasures()

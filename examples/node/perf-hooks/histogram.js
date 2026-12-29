//
// Histograms: a recordable histogram with exact readings from recorded
// values, its percentiles, export and import, corrected recording, the event
// loop delay monitor enabled and disabled, and a sliding window histogram
// snapshot. The delay monitor prints only relations, because its readings
// depend on the machine.
//

import {
  createHistogram,
  createSlidingWindowHistogram,
  importHistogram,
  monitorEventLoopDelay,
} from "node:perf_hooks"

const histogram = createHistogram()
console.log(histogram.count, histogram.max, histogram.exceeds)
for (const value of [10, 20, 30, 40]) {
  histogram.record(value)
}
console.log(histogram.count, histogram.min, histogram.max, histogram.mean)
console.log(Math.round(histogram.stddev * 1000) / 1000)
console.log(histogram.percentile(50), histogram.percentile(75), histogram.percentile(100))
console.log([...histogram.percentiles.entries()].map(pair => pair.join(":")).join(" "))
console.log(histogram.countBigInt, histogram.minBigInt, histogram.maxBigInt)
console.log(Object.keys(histogram.toJSON()).join(" "))
const exported = histogram.export()
console.log(exported instanceof Uint8Array, exported.length > 0)
const imported = importHistogram(exported)
console.log(imported.count, imported.min, imported.max, imported.mean)
const other = createHistogram()
other.record(50)
histogram.add(other)
console.log(histogram.count, histogram.max)
histogram.subtract(other)
console.log(histogram.count, histogram.max)
const corrected = createHistogram()
corrected.recordCorrected(100, 10)
console.log(corrected.count, corrected.min, corrected.max)
histogram.reset()
console.log(histogram.count, histogram.max, histogram.resetCount)
try {
  histogram.record(-1)
} catch (error) {
  console.log(error.name, error.code)
}
try {
  histogram.percentile(0)
} catch (error) {
  console.log(error.name, error.code)
}
try {
  createHistogram({ lowest: 0 })
} catch (error) {
  console.log(error.name, error.code)
}
try {
  importHistogram({})
} catch (error) {
  console.log(error.name, error.code)
}

const sliding = createSlidingWindowHistogram({ chunks: 2, recordsPerChunk: 2 })
for (const value of [1, 2, 3, 4, 5]) {
  sliding.record(value)
}
const snapshot = sliding.snapshot()
console.log(snapshot.count, snapshot.min, snapshot.max)
sliding.reset()
console.log(sliding.snapshot().count)

//
// The delay monitor samples every 10 milliseconds. The check waits until it has a sample,
// looking every 20 milliseconds for up to 10 seconds, since on a busy machine node had none
// after 200 milliseconds (the Intel Mac in CI, 29 December 2026), and 35 milliseconds was
// sometimes too short before that. With no sample by then, the line shows it.
//
const delay = monitorEventLoopDelay()
console.log(delay.count, delay.enable(), delay.enable())
const delayStarted = Date.now()
function checkDelay() {
  if (delay.count === 0 && Date.now() - delayStarted < 10000) {
    setTimeout(checkDelay, 20)
    return
  }
  console.log(delay.count > 0, delay.min > 0, delay.max >= delay.min)
  console.log(delay.disable(), delay.disable())
  delay.reset()
  console.log(delay.count, delay.max)
}
setTimeout(checkDelay, 20)
try {
  monitorEventLoopDelay({ resolution: 0 })
} catch (error) {
  console.log(error.name, error.code)
}

//
// Bigint recording, subtracting values that are not there, and the
// confidence interval objects with no prototype.
//
const bigintHistogram = createHistogram()
bigintHistogram.record(10n)
bigintHistogram.record(20)
console.log(bigintHistogram.count, bigintHistogram.min, bigintHistogram.max)
const missing = createHistogram()
missing.record(99)
bigintHistogram.subtract(missing)
console.log(bigintHistogram.count, bigintHistogram.resetCount)
console.log(Object.getPrototypeOf(bigintHistogram.meanCI()))
console.log(Object.getPrototypeOf(bigintHistogram.percentileCI(50)))
console.log([...bigintHistogram.percentilesAt([100, 50]).keys()].join(" "))
try {
  createSlidingWindowHistogram()
} catch (error) {
  console.log(error.name, error.code)
}
try {
  importHistogram(new Uint8Array([1, 2, 3]))
} catch (error) {
  console.log(error.name, error.code)
}

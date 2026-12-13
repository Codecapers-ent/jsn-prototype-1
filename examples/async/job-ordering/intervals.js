//
// Runs setInterval callbacks until clearInterval stops them, and shows that an interval cleared
// from its own callback, or before it first fires, runs no more.
//

let ticks = 0
const interval = setInterval(() => {
  ticks += 1
  console.log(`interval tick ${ticks}`)
  if (ticks === 4) {
    clearInterval(interval)
    console.log("interval cleared from its own callback")
    setTimeout(() => {
      console.log(`after the interval stopped, ticks is still ${ticks}`)
    }, 100)
  }
}, 30)

const neverRuns = setInterval(() => {
  console.log("an interval cleared before it fires never runs")
}, 5)
clearInterval(neverRuns)

console.log("the intervals are set")

//
// clearTimeout cancels a pending callback, setInterval repeats one until clearInterval stops it,
// and a callback may cancel a timer that has not run yet. Each timer after the interval is set by
// the callback before it, so the order holds however late a callback runs.
//

const cancelled = setTimeout(() => console.log("never printed"), 10)
clearTimeout(cancelled)
clearTimeout(undefined)
clearTimeout(12345)

const selfCancelling = setInterval(() => {
  console.log("runs once")
  clearInterval(selfCancelling)
}, 5)

let ticks = 0
const interval = setInterval(() => {
  ticks++
  console.log("tick " + ticks)
  if (ticks === 3) {
    clearInterval(interval)
    console.log("interval stopped")
    const late = setTimeout(() => console.log("also never printed"), 200)
    setTimeout(() => {
      clearTimeout(late)
      console.log("cancelled the 200 ms timer")
      setTimeout(() => console.log("last timer"), 10)
    }, 10)
  }
}, 100)

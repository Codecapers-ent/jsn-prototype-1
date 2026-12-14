//
// Prints the order in which timers of different delays run, including timers set from inside
// other timers. A timer runs when its delay since it was set has passed, so a timer set later
// with a short delay can run before one set earlier with a long delay. The timers of the first
// turn are set shortest first, and every two timers whose order depends on their delays are due
// a second or more apart, so the order holds even when a busy machine runs a timer, or the timers
// it sets, hundreds of milliseconds late.
//

const started = []

//
// Sets a timer that prints its name, so each line shows the order the timers ran in.
//
function schedule(name, milliseconds, then) {
  started.push(name)
  setTimeout(() => {
    console.log(`${name} (delay ${milliseconds})`)
    if (then !== undefined) {
      then()
    }
  }, milliseconds)
}

schedule("immediate", 0, () => {
  Promise.resolve().then(() => {
    console.log("a microtask from the immediate timer")
  })
})
schedule("fast", 1000, () => {
  schedule("fast's child", 1000)
  schedule("fast's late child", 5000)
})
setTimeout(
  (first, second) => {
    console.log(`a timer passes on its extra arguments: ${first} and ${second}`)
  },
  3000,
  "alpha",
  "beta",
)

schedule("medium", 4000, () => {
  schedule("medium's child", 1000, () => {
    schedule("medium's grandchild", 0)
  })
})
schedule("slow", 7000)

const cancelled = setTimeout(() => {
  console.log("a cancelled timer never runs")
}, 10)
clearTimeout(cancelled)
clearTimeout(cancelled)

console.log(`set ${started.length} timers before any ran`)

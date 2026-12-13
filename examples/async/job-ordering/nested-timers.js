//
// Prints the order in which timers of different delays run, including timers set from inside
// other timers. A timer runs when its delay since it was set has passed, so a timer set later
// with a short delay can run before one set earlier with a long delay. The timers of the first
// turn are set shortest first, and the delays differ by hundreds of milliseconds, so the order
// holds even when the machine is too busy to run a timer on time.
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
schedule("fast", 20, () => {
  schedule("fast's child", 20)
  schedule("fast's late child", 1100)
})
setTimeout(
  (first, second) => {
    console.log(`a timer passes on its extra arguments: ${first} and ${second}`)
  },
  300,
  "alpha",
  "beta",
)

schedule("medium", 400, () => {
  schedule("medium's child", 100, () => {
    schedule("medium's grandchild", 0)
  })
})
schedule("slow", 900)

const cancelled = setTimeout(() => {
  console.log("a cancelled timer never runs")
}, 10)
clearTimeout(cancelled)
clearTimeout(cancelled)

console.log(`set ${started.length} timers before any ran`)

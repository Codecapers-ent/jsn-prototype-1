//
// Waits in ticks for the modules of this example that await at their top level.
//

//
// Waits the number of ticks of 10 milliseconds, one timer after another. Every timer of the
// modules of this example has the same delay, so the timers run in the order they were set and
// the order of the lines never depends on how busy the machine is.
//
export async function waitTicks(count) {
  for (let tick = 0; tick < count; tick += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, 10)
    })
  }
}

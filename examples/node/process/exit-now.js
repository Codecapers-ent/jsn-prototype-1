//
// process.exit: the 'exit' listeners run with the code, then the program ends at once, with no
// more timers, ticks or promise jobs.
//

process.on("exit", code => console.log("exit with", code))
setTimeout(() => console.log("never runs"), 0)
Promise.resolve().then(() => {
  console.log("before exit")
  process.nextTick(() => console.log("never runs either"))
  process.exit(6)
})

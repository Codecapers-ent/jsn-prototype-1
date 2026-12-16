//
// process.exitCode and the 'beforeExit' and 'exit' events: the program ends with the code it
// set, 'beforeExit' runs again while its listener starts more work, and an 'exit' listener can
// change the code. Then process.exit ends the program at once.
//

let rounds = 0
process.on("beforeExit", code => {
  console.log("beforeExit", code, rounds)
  if (rounds++ < 2) setTimeout(() => console.log("more work", rounds), 1)
})
process.once("exit", code => {
  console.log("exit", code, process.exitCode)
  process.exitCode = 5
})
process.exitCode = "3"
console.log(process.exitCode, process.listenerCount("exit"))

for (const bad of [1.5, "x", {}]) {
  try {
    process.exitCode = bad
  } catch (error) {
    console.log(error.code)
  }
}

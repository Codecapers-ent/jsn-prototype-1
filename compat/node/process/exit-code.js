// Behaviour: process.exitCode and process.exit
//
// The program ends with the exit code it sets, and process.exit stops it at once.
//

process.exitCode = 3
process.on("exit", code => console.log("exiting with", code))
console.log("before")
setTimeout(() => {
  process.exit(4)
  console.log("never printed")
}, 0)

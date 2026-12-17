//
// Signal listeners: a listener for a signal name receives the name and number
// when the process sends itself that signal, and removing it takes the count
// back down. SIGUSR1 is not a Windows signal, so the example sends SIGTERM,
// which every system names, and the listener keeps the program alive for it.
//

let heard = 0
const listener = (name, number) => {
  heard += 1
  console.log(name, typeof number, heard)
  process.removeListener("SIGTERM", listener)
  console.log(process.listenerCount("SIGTERM"))
}
process.on("SIGTERM", listener)
console.log(process.listenerCount("SIGTERM"))
process.kill(process.pid, "SIGTERM")
setTimeout(() => console.log("done", heard), 50)

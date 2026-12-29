//
// Signal listeners: a listener for a signal name receives the name and number
// when the process sends itself that signal, and removing it takes the count
// back down. SIGUSR1 is not a Windows signal, so away from Windows the example
// sends SIGTERM, which every system names, and the listener keeps the program
// alive for it. On Windows node cannot deliver SIGTERM to a listener:
// process.kill with SIGTERM ends the process there, listener or not, so the
// example checks the listener count and removes the listener instead of
// sending a signal that would end it before the timer runs.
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
if (process.platform === "win32") {
  process.removeListener("SIGTERM", listener)
  console.log(process.listenerCount("SIGTERM"))
} else {
  process.kill(process.pid, "SIGTERM")
}

// The signal can reach the listener late on a busy machine, so the example checks for it every
// 10 ms, for up to 10 s, rather than waiting a fixed time.
const started = Date.now()
const waitForSignal = () => {
  if (heard > 0 || process.platform === "win32" || Date.now() - started > 10000) console.log("done", heard)
  else setTimeout(waitForSignal, 10)
}
setTimeout(waitForSignal, 10)

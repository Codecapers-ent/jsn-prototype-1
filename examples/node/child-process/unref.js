//
// An unreferenced child: its output and its events arrive while something else keeps the program
// alive, its open output pipes keep the program alive, and nothing of it does once those are
// unreferenced too.
//
import { spawn } from "node:child_process"

const mode = process.env.JSN_EXAMPLE_CHILD
if (mode === "prints") {
  setTimeout(() => console.log("from the child"), 100)
} else if (mode === "stays") {
  setInterval(() => {}, 1000)
} else {
  const start = (mode, options) =>
    spawn(process.execPath, [process.argv[1] ?? "unref.js"], { env: { ...process.env, JSN_EXAMPLE_CHILD: mode }, ...options })

  // Another thing keeps the program alive.
  const keep = setInterval(() => {}, 1000)
  const first = start("prints")
  first.unref()
  for (const stream of first.stdio) {
    stream.unref()
  }
  first.stdout.on("data", (data) => console.log("data:", String(data).trim()))
  first.on("exit", (code) => console.log("exit", code))
  first.on("close", (code) => {
    console.log("close", code)
    clearInterval(keep)
    pipes()
  })

  // Its output pipes do.
  function pipes() {
    const second = start("prints")
    second.unref()
    second.stdout.on("data", (data) => console.log("data:", String(data).trim()))
    second.stdout.on("end", () => {
      console.log("end")
      left()
    })
  }

  // Nothing does, and ref() takes unref() back.
  function left() {
    const third = start("stays", { stdio: "ignore" })
    third.unref()
    process.on("exit", () => {
      console.log("still running", third.exitCode, third.signalCode)
      third.kill()
    })
    const fourth = start("prints", { stdio: "ignore" })
    fourth.unref()
    fourth.ref()
    fourth.on("exit", (code) => console.log("exit", code))
  }
}

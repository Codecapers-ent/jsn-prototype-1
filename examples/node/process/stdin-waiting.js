//
// process.stdin while input is still to come: the program goes on, a character split between two
// chunks comes out whole, a paused stdin gives nothing and lets the program end, and a pipe waits
// for its destination.
//
import { spawn, spawnSync } from "node:child_process"
import { Writable } from "node:stream"

const children = {
  // Timers run while stdin waits, and the input answers one.
  waits() {
    let ticks = 0
    const timer = setInterval(() => {
      ticks += 1
      if (ticks === 3) {
        clearInterval(timer)
        console.log("ready")
      }
    }, 5)
    process.stdin.once("data", (data) => {
      console.log("ticks before the input:", ticks, String(data))
      process.stdin.on("close", (hadError) => console.log("close", hadError))
      process.stdin.destroy()
    })
  },
  // Each half of the character is written on its own. Both can still be read as one chunk.
  encodes() {
    process.stdin.setEncoding("utf8")
    const chunks = []
    process.stdin.on("data", (text) => {
      chunks.push(text)
      if (text.includes("a")) {
        console.log("ready")
      }
    })
    process.stdin.on("end", () => console.log(chunks.join(""), process.stdin.readableEncoding))
  },
  // What comes while stdin is paused arrives after resume().
  pauses() {
    const seen = []
    process.stdin.on("data", (data) => {
      seen.push(String(data))
      if (seen.length === 1) {
        process.stdin.pause()
        console.log("ready")
        setTimeout(() => {
          console.log("paused:", process.stdin.isPaused(), seen.join())
          process.stdin.resume()
        }, 150)
      }
    })
    process.stdin.on("end", () => console.log("all:", seen.join()))
    process.stdin.on("close", () => console.log("close"))
  },
  // A stdin paused while it waits lets the program end.
  stops() {
    process.stdin.on("data", () => console.log("never"))
    setTimeout(() => {
      process.stdin.pause()
      console.log("ready")
    }, 20)
  },
  // An unreferenced stdin lets the program end while it reads.
  unrefs() {
    process.stdin.on("data", () => console.log("never"))
    process.stdin.unref()
    console.log("ready")
  },
}

const mode = process.env.JSN_EXAMPLE_CHILD
const script = process.argv[1] ?? "stdin-waiting.js"
const environment = (mode) => ({ env: { ...process.env, JSN_EXAMPLE_CHILD: mode } })
if (mode in children) {
  children[mode]()
} else if (mode === "reads") {
  // read() with a size, unpipe(), a slow destination and for await.
  process.stdin.once("readable", async () => {
    console.log("read:", String(process.stdin.read(3)), process.stdin.readableLength > 0)
    let waiting = 0
    let most = 0
    const slow = new Writable({
      highWaterMark: 16,
      write(chunk, encoding, callback) {
        waiting += 1
        most = Math.max(most, waiting)
        setTimeout(() => {
          waiting -= 1
          callback()
          if (process.stdin.listenerCount("data") > 0) {
            process.stdin.unpipe(slow)
            console.log("unpiped:", process.stdin.listenerCount("data"), process.stdin.readableFlowing, most)
            rest()
          }
        }, 5)
      },
    })
    process.stdin.pipe(slow)
  })
  const rest = async () => {
    let length = 0
    for await (const chunk of process.stdin) {
      length += chunk.length
    }
    console.log("rest:", length > 0, process.stdin.readableEnded, process.stdin.destroyed)
  }
} else {
  const run = (mode, answer) =>
    new Promise((resolve) => {
      const child = spawn(process.execPath, [script], environment(mode))
      let output = ""
      child.stdout.on("data", (data) => {
        const before = output
        output += data
        if (!before.includes("ready") && output.includes("ready")) {
          answer(child.stdin)
        }
      })
      child.stderr.on("data", (data) => console.log("stderr", String(data)))
      child.on("close", (code) => {
        console.log(`-- ${mode}\n${output}exit ${code}`)
        resolve()
      })
      child.stdin.on("error", () => {})
      if (mode === "encodes") {
        child.stdin.write("a")
      } else if (mode === "pauses") {
        child.stdin.write("one")
      }
    })
  await run("waits", (stdin) => stdin.write("input"))
  await run("encodes", (stdin) => {
    const bytes = Buffer.from("é€")
    stdin.write(bytes.subarray(0, 1))
    setTimeout(() => stdin.write(bytes.subarray(1, 3)), 50)
    setTimeout(() => stdin.end(bytes.subarray(3)), 100)
  })
  await run("pauses", (stdin) => stdin.end("two"))
  await run("stops", () => {})
  await run("unrefs", () => {})
  const read = spawnSync(process.execPath, [script], { ...environment("reads"), input: "x".repeat(300000), encoding: "utf8" })
  console.log(`-- reads\n${read.stdout}${read.stderr}exit ${read.status}`)
}

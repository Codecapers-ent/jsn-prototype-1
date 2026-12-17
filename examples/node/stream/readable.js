// Readable streams: flowing data, paused reads and Readable.from.

import { Readable } from "node:stream"

const flowing = new Readable({
  read() {
    this.push("hello ")
    this.push("world")
    this.push(null)
  },
})
flowing.on("data", (chunk) => {
  console.log("data", chunk.toString())
})
flowing.on("end", () => {
  console.log("end")
})
await new Promise((resolve) => setImmediate(resolve))

const paused = Readable.from(["a", "b", "c"])
paused.on("readable", () => {
  let chunk = paused.read()
  while (chunk !== null) {
    console.log("read", chunk)
    chunk = paused.read()
  }
})
paused.on("end", () => {
  console.log("paused end")
})
await new Promise((resolve) => setImmediate(resolve))

for await (const value of Readable.from([1, 2, 3])) {
  console.log("value", value)
}

// Writable streams: writes, callbacks, corking, drain and finish.

import { Writable } from "node:stream"

const seen = []
const writable = new Writable({
  highWaterMark: 4,
  write(chunk, encoding, callback) {
    seen.push(chunk.toString())
    callback()
  },
})
console.log("write", writable.write("ab"))
console.log("write", writable.write("cdef"))
writable.on("drain", () => {
  console.log("drain")
})
writable.cork()
writable.write("g")
writable.write("h")
writable.uncork()
writable.end("i", () => {
  console.log("end callback", seen.join(""))
})
writable.on("finish", () => {
  console.log("finish", writable.writableFinished)
})

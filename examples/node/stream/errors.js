// Stream errors, destroy and the state checks.

import { Readable, Writable, isDestroyed, isErrored, isReadable, isWritable } from "node:stream"

const readable = new Readable({
  read() {},
})
console.log("isReadable", isReadable(readable), isWritable(readable))
readable.on("error", (error) => {
  console.log("error", error.message)
})
readable.on("close", () => {
  console.log("close", isDestroyed(readable), isErrored(readable))
})
readable.destroy(new Error("boom"))

const writable = new Writable({
  write(chunk, encoding, callback) {
    callback(new Error("write failed"))
  },
})
writable.on("error", (error) => {
  console.log("write error", error.message)
})
writable.write("x", (error) => {
  console.log("write callback", error.message)
})

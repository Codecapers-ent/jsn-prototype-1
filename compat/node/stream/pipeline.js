// Behaviour: Readable, Transform, Writable and pipeline
//
// Streams values through a transform into a writable, and reads a stream with for await.
//

import { Readable, Transform, Writable } from "node:stream"
import { pipeline } from "node:stream/promises"

const seen = []
await pipeline(
  Readable.from(["a", "b", "c"]),
  new Transform({
    transform(chunk, encoding, callback) {
      callback(null, chunk.toString().toUpperCase())
    },
  }),
  new Writable({
    write(chunk, encoding, callback) {
      seen.push(chunk.toString())
      callback()
    },
  }),
)
console.log(seen.join(""))
const collected = []
for await (const value of Readable.from([1, 2, 3])) {
  collected.push(value)
}
console.log(collected.join(","))

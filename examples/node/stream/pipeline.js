// pipeline, finished, compose and the promises forms.

import { Readable, Transform, Writable, compose, finished, pipeline } from "node:stream"
import { pipeline as pipelinePromise } from "node:stream/promises"

const seen = []
await pipelinePromise(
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
console.log("pipeline", seen.join(""))

const composed = compose(
  new Transform({
    objectMode: true,
    transform(value, encoding, callback) {
      callback(null, value * 2)
    },
  }),
  new Transform({
    objectMode: true,
    transform(value, encoding, callback) {
      callback(null, value + 1)
    },
  }),
)
composed.on("data", (value) => {
  console.log("composed", value)
})
composed.end(10)

const source = Readable.from(["x"])
finished(source, (error) => {
  console.log("finished", error === undefined)
})
source.resume()

pipeline(
  Readable.from(["y"]),
  new Writable({
    write(chunk, encoding, callback) {
      console.log("callback pipeline", chunk.toString())
      callback()
    },
  }),
  (error) => {
    console.log("pipeline callback", error === undefined)
  },
)

// Transform, PassThrough, Duplex and duplexPair.

import { Duplex, PassThrough, Transform, duplexPair } from "node:stream"

const upper = new Transform({
  transform(chunk, encoding, callback) {
    callback(null, chunk.toString().toUpperCase())
  },
  flush(callback) {
    callback(null, "!")
  },
})
upper.on("data", (chunk) => {
  console.log("upper", chunk.toString())
})
upper.end("hi")

const pass = new PassThrough({ objectMode: true })
pass.on("data", (value) => {
  console.log("pass", value)
})
pass.write({ answer: 42 })
pass.end()

const duplex = new Duplex({
  read() {
    this.push("from duplex")
    this.push(null)
  },
  write(chunk, encoding, callback) {
    console.log("duplex wrote", chunk.toString())
    callback()
  },
})
duplex.on("data", (chunk) => {
  console.log("duplex read", chunk.toString())
})
duplex.end("to duplex")

const [first, second] = duplexPair()
second.on("data", (chunk) => {
  console.log("pair", chunk.toString())
})
first.end("across")

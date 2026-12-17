// Converting between node streams and web streams with fromWeb and toWeb, and
// reading a web stream with stream/consumers.

import { Readable, Writable, Duplex } from "node:stream"
import { text } from "node:stream/consumers"

const fromWeb = Readable.fromWeb(new ReadableStream({
  start(controller) {
    controller.enqueue(new TextEncoder().encode("from "))
    controller.enqueue(new TextEncoder().encode("web"))
    controller.close()
  },
}))
for await (const chunk of fromWeb) {
  console.log("fromWeb", chunk.toString())
}

const toWeb = Readable.toWeb(Readable.from([Buffer.from("to web")]))
for await (const chunk of toWeb) {
  console.log("toWeb", new TextDecoder().decode(chunk))
}

const written = []
const writable = Writable.fromWeb(new WritableStream({
  write(chunk) {
    written.push(new TextDecoder().decode(chunk))
  },
}))
writable.end("written")
await new Promise((resolve) => writable.on("finish", resolve))
console.log("writable fromWeb", written.join(""))

const sink = []
const webWritable = Writable.toWeb(new Writable({
  write(chunk, encoding, callback) {
    sink.push(chunk.toString())
    callback()
  },
}))
const writer = webWritable.getWriter()
await writer.write(new TextEncoder().encode("sink"))
await writer.close()
console.log("writable toWeb", sink.join(""))

const duplex = Duplex.fromWeb({
  readable: new ReadableStream({
    start(controller) {
      controller.enqueue(new TextEncoder().encode("duplex read"))
      controller.close()
    },
  }),
  writable: new WritableStream({
    write(chunk) {
      console.log("duplex write", new TextDecoder().decode(chunk))
    },
  }),
})
duplex.write("duplex data")
for await (const chunk of duplex) {
  console.log("duplex", chunk.toString())
}

console.log("consumers", await text(new ReadableStream({
  start(controller) {
    controller.enqueue(new TextEncoder().encode("consumed"))
    controller.close()
  },
})))

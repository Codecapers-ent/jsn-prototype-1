// Web writable and transform streams: backpressure through ready and
// desiredSize, pipeThrough, and the text encoder and decoder streams.

const written = []
const sink = new WritableStream({
  write(chunk) {
    written.push(chunk)
  },
  close() {
    console.log("sink closed", written.join(","))
  },
}, new CountQueuingStrategy({ highWaterMark: 1 }))
const writer = sink.getWriter()
console.log("desired", writer.desiredSize)
await writer.write("one")
await writer.ready
await writer.write("two")
await writer.close()
await writer.closed
console.log("writer done")

const upper = new TransformStream({
  transform(chunk, controller) {
    controller.enqueue(chunk.toUpperCase())
  },
  flush(controller) {
    controller.enqueue("!")
  },
})
const piped = ReadableStream.from(["web ", "streams"]).pipeThrough(upper)
for await (const chunk of piped) {
  console.log("piped", chunk)
}

const encoded = ReadableStream.from(["héllo ", "wörld"]).pipeThrough(new TextEncoderStream())
let bytes = 0
for await (const chunk of encoded) {
  bytes += chunk.byteLength
}
console.log("encoded bytes", bytes)

const decoder = new TextDecoderStream()
console.log("decoder", decoder.encoding, decoder.fatal, decoder.ignoreBOM)
const decoded = new Blob(["decoded text"]).stream().pipeThrough(decoder)
for await (const chunk of decoded) {
  console.log("decoded", chunk)
}

// Byte streams: a BYOB reader reading into a view, the controller's byobRequest,
// and a default reader over a byte stream.

const source = new ReadableStream({
  type: "bytes",
  pull(controller) {
    const request = controller.byobRequest
    if (request) {
      const view = request.view
      view[0] = 104
      view[1] = 105
      request.respond(2)
    } else {
      controller.enqueue(new Uint8Array([33]))
      controller.close()
    }
  },
})
const reader = source.getReader({ mode: "byob" })
const first = await reader.read(new Uint8Array(4), { min: 2 })
console.log("byob", first.done, Array.from(first.value).join(","))
const second = await reader.read(new Uint8Array(4))
console.log("byob", second.done, Array.from(second.value).join(","))
const third = await reader.read(new Uint8Array(4))
console.log("byob", third.done, third.value.byteLength)
reader.releaseLock()

const bytes = new ReadableStream({
  type: "bytes",
  autoAllocateChunkSize: 8,
  start(controller) {
    controller.enqueue(new TextEncoder().encode("auto"))
    controller.close()
  },
})
for await (const chunk of bytes) {
  console.log("auto", new TextDecoder().decode(chunk))
}

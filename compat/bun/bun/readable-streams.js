// Behaviour: Bun's stream readers and direct streams
//
// Reads a stream into an array, a buffer and form data, and writes a direct stream.
//

const stream = () => new Blob(["a=1", "&b=2"]).stream()
console.log((await Bun.readableStreamToArrayBuffer(stream())).byteLength)
const chunks = await Bun.readableStreamToArray(new ReadableStream({
  start(controller) {
    controller.enqueue("x")
    controller.enqueue("y")
    controller.close()
  },
}))
console.log(chunks.join())
console.log([...(await Bun.readableStreamToFormData(stream())).entries()].join())
const direct = new ReadableStream({
  type: "direct",
  async pull(controller) {
    controller.write("direct ")
    await controller.flush()
    controller.write("stream")
    controller.close()
  },
})
console.log(await direct.text())
async function* parts() {
  yield "from "
  yield "a generator"
}
console.log(await new Response(parts()).text())

// Behaviour: stream/consumers and web streams
//
// Reads a whole stream as text and JSON, and pipes a web ReadableStream through a
// TransformStream.
//

import { Readable } from "node:stream"
import { text, json } from "node:stream/consumers"

console.log(await text(Readable.from(["he", "llo"])))
console.log((await json(Readable.from(['{"a":', "1}"]))).a)
const upper = new ReadableStream({
  start(controller) {
    controller.enqueue("web ")
    controller.enqueue("streams")
    controller.close()
  },
}).pipeThrough(new TransformStream({
  transform(chunk, controller) {
    controller.enqueue(chunk.toUpperCase())
  },
}))
let result = ""
for await (const chunk of upper) {
  result += chunk
}
console.log(result)

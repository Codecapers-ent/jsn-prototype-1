//
// emitKeypressEvents and the cursor functions of node:readline, over
// in-memory streams, with the sequences written to a recording stream.
//

import { clearLine, clearScreenDown, cursorTo, emitKeypressEvents, moveCursor } from "node:readline"
import { PassThrough } from "node:stream"

const input = new PassThrough()
emitKeypressEvents(input)
input.on("keypress", (text, key) => {
  console.log("key:", JSON.stringify(text), key.name, key.ctrl, key.meta, key.shift, key.code)
})
input.write("a \x1b[A\r\x03\x7f\x1b[3~\x1ba\x1b[E\x1b[I")
await new Promise(resolve => setImmediate(resolve))

const output = new PassThrough()
let written = ""
output.on("data", chunk => {
  written += chunk
})
console.log(cursorTo(output, 2, 3))
console.log(cursorTo(output, 1))
console.log(moveCursor(output, -1, 2))
console.log(clearLine(output, 0))
console.log(clearScreenDown(output))
await new Promise(resolve => setImmediate(resolve))
console.log("written:", JSON.stringify(written))

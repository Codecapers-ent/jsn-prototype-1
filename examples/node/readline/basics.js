//
// Reading lines with node:readline over in-memory streams: line events split
// across chunks, a question answered by the next line, and the async
// iterator over the lines that follow.
//

import readline, { createInterface, Interface } from "node:readline"
import { PassThrough } from "node:stream"

console.log(Object.keys(readline).join(" "))
console.log(createInterface === readline.createInterface, Interface === readline.Interface)
console.log(Interface.length, createInterface.length, readline.cursorTo.length)
console.log(readline.moveCursor.length, readline.clearLine.length)
console.log(readline.clearScreenDown.length, readline.emitKeypressEvents.length)
console.log(Object.keys(readline.promises).join(" "))

const input = new PassThrough()
const output = new PassThrough()
let written = ""
output.on("data", chunk => {
  written += chunk
})
const lines = createInterface({ input, output, prompt: "P> " })
console.log(lines instanceof Interface, lines.terminal, lines.getPrompt())
lines.prompt()
lines.on("line", line => {
  console.log("line:", line)
})
input.write("one\ntw")
await new Promise(resolve => setImmediate(resolve))
input.write("o\r\nthree\r")
await new Promise(resolve => setImmediate(resolve))
lines.question("Name? ", answer => {
  console.log("answer:", answer)
})
input.write("bob\n")
await new Promise(resolve => setImmediate(resolve))
console.log("written:", JSON.stringify(written))
lines.close()

const iteratorInput = new PassThrough()
const iterator = createInterface({ input: iteratorInput })
const reading = (async () => {
  for await (const line of iterator) {
    console.log("iterator:", line)
  }
})()
iteratorInput.write("first\nsecond\n")
iteratorInput.end()
await reading

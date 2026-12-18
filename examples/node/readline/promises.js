//
// node:readline/promises over in-memory streams: a question answered through
// a promise, an aborted question, and the Readline class queueing cursor
// sequences until commit writes them.
//

import readlinePromises, { createInterface, Interface, Readline } from "node:readline/promises"
import readline from "node:readline"
import { PassThrough, Writable } from "node:stream"

console.log(Object.keys(readlinePromises).join(" "))
console.log(readlinePromises === readline.promises)
console.log(Interface.length, Readline.length, createInterface.length)

const input = new PassThrough()
const output = new PassThrough()
let written = ""
output.on("data", chunk => {
  written += chunk
})
const lines = createInterface({ input, output })
const answerPromise = lines.question("Name? ")
input.write("bob\n")
console.log("answer:", await answerPromise)
const controller = new AbortController()
const aborted = lines.question("Again? ", { signal: controller.signal })
controller.abort()
try {
  await aborted
  console.log("aborted: no")
} catch (error) {
  console.log("aborted:", error.name, error.code)
}
console.log("written:", JSON.stringify(written))
lines.close()

const chunks = []
const stream = new Writable({
  write(chunk, encoding, callback) {
    chunks.push(chunk.toString())
    callback()
  },
})
const cursor = new Readline(stream)
console.log(cursor.cursorTo(2, 3) === cursor)
cursor.moveCursor(1, -1).clearLine(0).clearScreenDown()
console.log("before commit:", chunks.length)
console.log("commit value:", await cursor.commit())
console.log("committed:", JSON.stringify(chunks.join("")))
cursor.cursorTo(0, 0)
console.log("rollback gives itself:", cursor.rollback() === cursor)
await cursor.commit()
console.log("after rollback:", JSON.stringify(chunks.join("")))

//
// node:readline over the process streams: lines from standard input, which
// the smoke test runs with no input, so the interface closes at once, and a
// question the end of the input leaves unanswered.
//

import { createInterface } from "node:readline"

const lines = createInterface({ input: process.stdin, output: process.stdout })
console.log("terminal:", lines.terminal)
lines.on("line", line => {
  console.log("line:", line)
})
lines.on("close", () => {
  console.log("closed")
})
lines.question("Name? ", answer => {
  console.log("answer:", answer)
})
console.log("waiting")

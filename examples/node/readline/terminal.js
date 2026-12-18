//
// A terminal interface over in-memory streams: typing, cursor movement,
// insert and backspace, history walking, completion and the refresh
// sequences written to the output.
//

import { createInterface } from "node:readline"
import { PassThrough } from "node:stream"

const input = new PassThrough()
const output = new PassThrough()
output.columns = 80
let written = ""
output.on("data", chunk => {
  written += chunk
})
const completer = line => {
  const completions = ["hello", "help"].filter(candidate => candidate.startsWith(line))
  return [completions, line]
}
const terminal = createInterface({ input, output, prompt: "P> ", terminal: true, completer })
console.log(terminal.terminal, terminal.columns, terminal.historySize)
terminal.on("line", line => {
  console.log("line:", line)
})
terminal.prompt()
input.write("abc")
await new Promise(resolve => setImmediate(resolve))
console.log("typed:", terminal.line, terminal.cursor)
input.write("\x1b[D\x1b[D")
await new Promise(resolve => setImmediate(resolve))
console.log("moved:", terminal.line, terminal.cursor, JSON.stringify(terminal.getCursorPos()))
input.write("X")
await new Promise(resolve => setImmediate(resolve))
console.log("inserted:", terminal.line, terminal.cursor)
input.write("\x7f")
await new Promise(resolve => setImmediate(resolve))
console.log("deleted:", terminal.line, terminal.cursor)
input.write("\r")
await new Promise(resolve => setImmediate(resolve))
console.log("history:", terminal.history.join(" "))
input.write("\x1b[A")
await new Promise(resolve => setImmediate(resolve))
console.log("recalled:", terminal.line, terminal.cursor)
input.write("\x15hel\t")
await new Promise(resolve => setImmediate(resolve))
console.log("completed:", terminal.line, terminal.cursor)
input.write("\t")
await new Promise(resolve => setImmediate(resolve))
console.log("listed:", terminal.line, terminal.cursor)
console.log("written:", JSON.stringify(written))
terminal.close()

//
// The errors node:readline throws for bad options, a bad completer, a
// question on a closed interface and bad cursor arguments, with the name,
// code and message node gives each one.
//

import readline, { createInterface } from "node:readline"
import { PassThrough } from "node:stream"

function check(label, work) {
  try {
    work()
    console.log(label, "ok")
  } catch (error) {
    console.log(label, error.name, error.code, error.message)
  }
}

check("no input", () => createInterface())
check("null input", () => createInterface(null))
check("number input", () => createInterface(1))
check("history", () => createInterface({ input: new PassThrough(), history: "x" }))
check("historySize", () => createInterface({ input: new PassThrough(), historySize: -1 }))
check("tabSize", () => createInterface({ input: new PassThrough(), tabSize: 0 }))
check("escapeCodeTimeout", () => {
  createInterface({ input: new PassThrough(), escapeCodeTimeout: "x" })
})
check("completer", () => createInterface({ input: new PassThrough(), completer: 1 }))
check("signal", () => createInterface({ input: new PassThrough(), signal: 1 }))

const lines = createInterface({ input: new PassThrough(), output: new PassThrough() })
lines.close()
check("closed question", () => lines.question("Name? ", () => {}))
check("closed prompt", () => lines.prompt())

const output = new PassThrough()
check("cursor NaN", () => readline.cursorTo(output, NaN))
check("cursor row", () => readline.cursorTo(output, undefined, 1))
check("cursor callback", () => readline.cursorTo(output, 1, 1, "x"))
check("clearLine callback", () => readline.clearLine(output, 0, "x"))

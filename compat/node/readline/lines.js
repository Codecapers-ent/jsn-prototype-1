// Behaviour: readline over a stream
//
// Reads a stream line by line with readline's async iterator.
//

import readline from "node:readline"
import { Readable } from "node:stream"

const lines = readline.createInterface({ input: Readable.from(["one\ntw", "o\nthree\n"]) })
for await (const line of lines) {
  console.log("line:", line)
}

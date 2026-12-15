// Behaviour: fs callbacks and streams
//
// Writes a file with a write stream, then reads it with a callback and with a read stream.
//

import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const folder = fs.mkdtempSync(path.join(os.tmpdir(), "jsn-compat-"))
const file = path.join(folder, "lines.txt")
const output = fs.createWriteStream(file)
for (let line = 1; line <= 3; line++) {
  output.write(`line ${line}\n`)
}
output.end(() => {
  fs.readFile(file, "utf8", (error, text) => {
    console.log(error, JSON.stringify(text))
    const chunks = []
    fs.createReadStream(file, { encoding: "utf8", highWaterMark: 4 })
      .on("data", chunk => chunks.push(chunk))
      .on("end", () => {
        console.log(chunks.length > 1, chunks.join("") === text)
        fs.rmSync(folder, { recursive: true })
      })
  })
})

//
// The callback file operations of node:fs and its streams: a write stream, a
// callback read, a read stream in small chunks, and an error delivered to a
// callback.
//

import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const folder = fs.mkdtempSync(path.join(os.tmpdir(), "jsn-fs-"))
const file = path.join(folder, "lines.txt")
const output = fs.createWriteStream(file)
console.log(output instanceof fs.WriteStream, output.path === file, output.pending)
output.on("open", fd => console.log("open", typeof fd))
for (let line = 1; line <= 3; line++) {
  output.write(`line ${line}\n`)
}
output.end(() => {
  console.log("written", output.bytesWritten)
  fs.readFile(file, "utf8", (error, text) => {
    console.log(error, JSON.stringify(text))
    const chunks = []
    const input = fs.createReadStream(file, { encoding: "utf8", highWaterMark: 4 })
    console.log(input instanceof fs.ReadStream)
    input
      .on("data", chunk => chunks.push(chunk))
      .on("end", () => {
        console.log(chunks.length > 1, chunks.join("") === text, input.bytesRead)
        fs.readFile(path.join(folder, "missing.txt"), error => {
          console.log(error.code, error.syscall)
          fs.rmSync(folder, { recursive: true })
        })
      })
  })
})

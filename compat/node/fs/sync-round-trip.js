// Behaviour: writing, reading, listing and removing files synchronously
//
// Writes a file in a new temporary folder, reads it back, lists the folder and removes it.
//

import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const folder = fs.mkdtempSync(path.join(os.tmpdir(), "jsn-compat-"))
const file = path.join(folder, "note.txt")
fs.writeFileSync(file, "first line\n")
fs.appendFileSync(file, "second line\n")
console.log(fs.readFileSync(file, "utf8"))
console.log(fs.existsSync(file), fs.statSync(file).size, fs.statSync(folder).isDirectory())
fs.mkdirSync(path.join(folder, "a", "b"), { recursive: true })
console.log(fs.readdirSync(folder).sort().join(","))
fs.renameSync(file, path.join(folder, "renamed.txt"))
console.log(fs.readdirSync(folder).sort().join(","))
fs.rmSync(folder, { recursive: true })
console.log(fs.existsSync(folder))
try {
  fs.readFileSync(file)
} catch (error) {
  console.log(error.code)
}

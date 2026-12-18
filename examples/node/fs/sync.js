//
// The synchronous file operations of node:fs: writing, appending, reading,
// listing, renaming, linking and removing files in a temporary folder, with
// Stats and Dirent readings. Only names, sizes and kinds are printed, so the
// output is the same on every system.
//

import fs from "node:fs"
import os from "node:os"
import path from "node:path"

const folder = fs.mkdtempSync(path.join(os.tmpdir(), "jsn-fs-"))
const file = path.join(folder, "note.txt")
fs.writeFileSync(file, "first line\n")
fs.appendFileSync(file, "second line\n")
console.log(fs.readFileSync(file, "utf8"))
console.log(Buffer.isBuffer(fs.readFileSync(file)), fs.existsSync(file))
const stats = fs.statSync(file)
console.log(stats.isFile(), stats.isDirectory(), stats.size, typeof stats.mtimeMs)
console.log(Object.keys(stats).join(" "))
fs.mkdirSync(path.join(folder, "a", "b"), { recursive: true })
console.log(fs.readdirSync(folder).sort().join(","))
const dirents = fs.readdirSync(folder, { withFileTypes: true })
console.log(dirents.map(entry => entry.name + ":" + entry.isDirectory()).sort().join(","))
if (process.platform !== "win32") {
  const previous = process.umask(0)
  const made = path.join(folder, "made.txt")
  const made_fd = fs.openSync(made, "w", 0o640)
  fs.closeSync(made_fd)
  console.log((fs.statSync(made).mode & 0o777).toString(8))
  process.umask(previous)
}
fs.renameSync(file, path.join(folder, "renamed.txt"))
fs.copyFileSync(path.join(folder, "renamed.txt"), path.join(folder, "copy.txt"))
console.log(fs.readdirSync(folder).sort().join(","))
console.log(fs.readFileSync(path.join(folder, "copy.txt"), "utf8").split("\n")[0])
const fd = fs.openSync(path.join(folder, "copy.txt"), "r")
const buffer = Buffer.alloc(5)
console.log(fs.readSync(fd, buffer, 0, 5, 0), buffer.toString())
fs.closeSync(fd)
try {
  fs.readFileSync(path.join(folder, "missing.txt"))
} catch (error) {
  console.log(error.code, error.syscall, error.errno < 0)
}
fs.rmSync(folder, { recursive: true })
console.log(fs.existsSync(folder))

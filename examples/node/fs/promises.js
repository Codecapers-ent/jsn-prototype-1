//
// The promise file operations of node:fs/promises and the FileHandle it gives:
// writing, reading, a positioned read, listing and removing, with the handle's
// methods.
//

import fs from "node:fs"
import { mkdtemp, writeFile, readFile, rm, open, readdir, stat } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"

console.log(fs.promises === fs.promises, typeof fs.promises.open)
const folder = await mkdtemp(join(tmpdir(), "jsn-fs-"))
const file = join(folder, "data.json")
await writeFile(file, JSON.stringify({ ok: true }))
console.log(JSON.parse(await readFile(file, "utf8")).ok)
const handle = await open(file, "r")
console.log(typeof handle.fd)
const { bytesRead, buffer } = await handle.read(Buffer.alloc(4), 0, 4, 0)
console.log(bytesRead, buffer.toString())
console.log((await handle.stat()).isFile())
await handle.close()
console.log((await readdir(folder)).join(","))
console.log((await stat(file)).size > 0)
await rm(folder, { recursive: true })
try {
  await readFile(file)
} catch (error) {
  console.log(error.code)
}

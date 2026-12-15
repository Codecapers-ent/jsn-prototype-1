// Behaviour: fs/promises
//
// Writes, reads and removes a file with the promise API, and opens a file handle.
//

import { mkdtemp, writeFile, readFile, rm, open, readdir } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = await mkdtemp(join(tmpdir(), "jsn-compat-"))
const file = join(folder, "data.json")
await writeFile(file, JSON.stringify({ ok: true }))
console.log(JSON.parse(await readFile(file, "utf8")).ok)
const handle = await open(file, "r")
const { bytesRead, buffer } = await handle.read(Buffer.alloc(4), 0, 4, 0)
console.log(bytesRead, buffer.toString())
await handle.close()
console.log((await readdir(folder)).join(","))
await rm(folder, { recursive: true })

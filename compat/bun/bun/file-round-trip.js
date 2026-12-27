// Behaviour: Bun.write and Bun.file, writing and reading a file
//
// Writes text, a Response and another file, and reads each back in every form.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
const path = join(folder, "a.txt")
console.log(await Bun.write(path, "héllo"))
const file = Bun.file(path)
console.log(file.size, file.type, await file.exists(), await file.text())
console.log((await file.bytes()).join(), (await file.arrayBuffer()).byteLength)
console.log(await Bun.file(path).slice(0, 3).text())
console.log(await Bun.write(join(folder, "b.json"), new Response("{\"a\":1}")))
console.log((await Bun.file(join(folder, "b.json")).json()).a, Bun.file("b.json").type)
console.log(await Bun.write(join(folder, "c.txt"), file), await Bun.file(join(folder, "c.txt")).text())
await file.delete()
console.log(await Bun.file(path).exists())
await Bun.file(join(folder, "none")).text().catch(error => console.log(error.name, error.code))
rmSync(folder, { recursive: true })

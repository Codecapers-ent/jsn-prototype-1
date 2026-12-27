// Behaviour: Bun.mmap, a file as memory
//
// Maps a file, reads it and writes to it through the map.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
const path = join(folder, "a.txt")
await Bun.write(path, "mapped")
const map = Bun.mmap(path)
console.log(new TextDecoder().decode(map))
map[0] = 77
console.log(await Bun.file(path).text())
rmSync(folder, { recursive: true })

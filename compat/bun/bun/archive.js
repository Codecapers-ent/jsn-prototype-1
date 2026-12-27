// Behaviour: Bun.Archive, making and reading a tar archive
//
// Packs files, reads them back and extracts them.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
const archive = new Bun.Archive({ "a.txt": "first", "b/c.txt": new Uint8Array([104, 105]) })
const bytes = await archive.bytes()
const files = await new Bun.Archive(bytes).files()
for (const name of [...files.keys()].sort()) {
  console.log(name, await files.get(name).text())
}
console.log(await new Bun.Archive(bytes).extract(folder))
console.log(await Bun.file(join(folder, "b/c.txt")).text())
const gzip = await new Bun.Archive({ "a.txt": "x" }, { compress: "gzip" }).bytes()
console.log(gzip[0], gzip[1])
rmSync(folder, { recursive: true })

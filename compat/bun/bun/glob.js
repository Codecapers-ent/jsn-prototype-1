// Behaviour: Bun.Glob, matching and scanning
//
// Matches patterns and scans a folder.
//

import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
for (const name of ["a.ts", "b.js", "deep/c.ts", ".hidden.ts"]) {
  await Bun.write(join(folder, name), "")
}
const matches = (pattern, name) => new Bun.Glob(pattern).match(name)
console.log(matches("*.ts", "a.ts"), matches("*.{js,ts}", "a.css"), matches("[a-c]?.txt", "b1.txt"),
  matches("!*.txt", "a.txt"), matches("**/x", "a/b/x"))
console.log([...new Bun.Glob("**/*.ts").scanSync(folder)].sort().join())
const found = []
for await (const name of new Bun.Glob("**/*.ts").scan({ cwd: folder, dot: true })) {
  found.push(name)
}
console.log(found.sort().join())
rmSync(folder, { recursive: true })

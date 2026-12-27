// Behaviour: the Bun shell, Bun.$
//
// Runs pipes, substitutions, globs, redirects and failures through the shell's tagged template.
//

import { $ } from "bun"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const folder = mkdtempSync(join(tmpdir(), "jsn-compat-"))
$.cwd(folder)
console.log(await $`echo hello ${"a b; rm"}`.text())
console.log((await $`echo one two | wc -w`.text()).trim())
await $`echo first > a.txt && echo second >> a.txt && touch b.txt`
console.log(await $`cat a.txt`.text(), (await $`ls *.txt`.text()).split("\n").sort().join())
console.log(await $`echo $(echo inner)`.text())
console.log((await $`echo '{"a":1}'`.json()).a)
for await (const line of $`cat a.txt`.lines()) {
  console.log("line", line)
}
console.log((await $`exit 5`.nothrow().quiet()).exitCode)
await $`exit 6`.quiet().catch(error => console.log(error.name, error.exitCode))
console.log(await $`echo $NAME`.env({ NAME: "value" }).text())
console.log($.escape("a b'c"), $.braces("x{1,2}").join())
rmSync(folder, { recursive: true })

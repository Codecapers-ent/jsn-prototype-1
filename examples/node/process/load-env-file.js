//
// process.loadEnvFile: reads a file of variables and sets each one the environment does
// not already hold, from a path given as text, bytes or a file URL, and gives node's
// errors for a missing file, a folder and a bad argument.
//

import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { pathToFileURL } from "node:url"

const folder = mkdtempSync(join(tmpdir(), "jsn-env-"))
const file = join(folder, "vars.env")
writeFileSync(file, 'JSN_ENV_A=1\n# a comment\nexport JSN_ENV_B="two words"\nJSN_ENV_C=from file\n')
process.env.JSN_ENV_C = "already set"
process.loadEnvFile(file)
console.log(process.env.JSN_ENV_A, process.env.JSN_ENV_B, process.env.JSN_ENV_C)
delete process.env.JSN_ENV_A
process.loadEnvFile(new TextEncoder().encode(file))
console.log(process.env.JSN_ENV_A)
delete process.env.JSN_ENV_A
process.loadEnvFile(pathToFileURL(file))
console.log(process.env.JSN_ENV_A, process.loadEnvFile.length, process.loadEnvFile.name)

for (const path of [join(folder, "missing.env"), folder, 5, "a\0b", new URL("http://example.com/")]) {
  try {
    process.loadEnvFile(path)
    console.log("loaded")
  } catch (error) {
    console.log(error.code, error.syscall)
  }
}
rmSync(folder, { recursive: true })

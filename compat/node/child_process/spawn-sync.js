// Behaviour: running another program
//
// Runs this program again as a child process, under node as the script and under jsn as the
// executable, and reads its output and exit code. A child that node runs with -e would need code
// made from source text at run time, which jsn bans.
//

import { spawnSync, execFileSync } from "node:child_process"

if (process.env.COMPAT_CHILD === "status") {
  console.log("child")
  process.exit(5)
}
if (process.env.COMPAT_CHILD === "sum") {
  console.log(1 + 1)
  process.exit(0)
}
const args = process.argv[1]?.endsWith("spawn-sync.js") ? [process.argv[1]] : []
const result = spawnSync(process.execPath, args,
  { encoding: "utf8", env: { ...process.env, COMPAT_CHILD: "status" } })
console.log(JSON.stringify(result.stdout), result.status)
console.log(execFileSync(process.execPath, args,
  { encoding: "utf8", env: { ...process.env, COMPAT_CHILD: "sum" } }).trim())

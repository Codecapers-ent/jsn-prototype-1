// Behaviour: running another program
//
// Runs node itself as a child process and reads its output and exit code.
//

import { spawnSync, execFileSync } from "node:child_process"

const result = spawnSync(process.execPath, ["-e", "console.log('child'); process.exit(5)"],
  { encoding: "utf8" })
console.log(JSON.stringify(result.stdout), result.status)
console.log(execFileSync(process.execPath, ["-p", "1 + 1"], { encoding: "utf8" }).trim())

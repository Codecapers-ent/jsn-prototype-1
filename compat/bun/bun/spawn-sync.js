// Behaviour: Bun.spawnSync, its output and exit code
//
// Runs commands that pass, fail and do not exist.
//

const passed = Bun.spawnSync(["sh", "-c", "echo out; echo err >&2"], { stderr: "pipe" })
console.log(passed.success, passed.exitCode, passed.stdout.toString(), passed.stderr.toString())
const failed = Bun.spawnSync({ cmd: ["sh", "-c", "exit 4"] })
console.log(failed.success, failed.exitCode)
try {
  Bun.spawnSync(["jsn-no-such-command"])
} catch (error) {
  console.log(error.constructor.name, error.code)
}

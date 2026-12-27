// Behaviour: Bun.spawn, its streams and exit
//
// Writes to a child's standard input, reads its output, and reads exit codes and signals.
//

const child = Bun.spawn(["cat"], { stdin: "pipe", stdout: "pipe" })
child.stdin.write("through cat")
await child.stdin.end()
console.log(await child.stdout.text(), await child.exited, child.exitCode, child.signalCode)
const failed = Bun.spawn(["sh", "-c", "echo oops >&2; exit 3"], { stderr: "pipe", stdout: "ignore" })
console.log(await failed.exited, (await new Response(failed.stderr).text()).trim())
const killed = Bun.spawn(["sleep", "10"])
killed.kill()
await killed.exited
console.log(killed.killed, killed.signalCode)
const placed = Bun.spawn(["sh", "-c", "echo $NAME; pwd"], {
  env: { ...process.env, NAME: "value" }, cwd: "/",
})
console.log(await placed.stdout.text())

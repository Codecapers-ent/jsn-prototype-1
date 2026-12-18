// Spawning a child process and reading its output. The child is this same
// program run again with a marker in its environment, which prints one line
// and exits; under node it runs as a script, under jsn as the executable.
import { spawn } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "spawn") {
  console.log("hello from child");
  process.exit(0);
}
const child = spawn(process.execPath, [process.argv[1] ?? "spawn.js"], {
  env: { ...process.env, JSN_EXAMPLE_CHILD: "spawn" },
});
console.log("connected:", child.connected);
child.stdout.on("data", (chunk) => {
  console.log("stdout:", String(chunk).trim());
});
child.on("exit", (code, signal) => {
  console.log("exit:", code, signal);
});
child.on("close", (code, signal) => {
  console.log("close:", code, signal, child.exitCode, child.killed);
});

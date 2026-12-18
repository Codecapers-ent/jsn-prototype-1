// Forking this program again with an IPC channel. The child prints a line;
// under node it runs as a script, under jsn as the executable.
import { fork } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "fork") {
  console.log("hello from fork");
  process.exit(0);
}
const child = fork(process.argv[1] ?? "fork.js", [], {
  silent: true,
  env: { ...process.env, JSN_EXAMPLE_CHILD: "fork" },
});
console.log("connected:", child.connected);
child.stdout.on("data", (chunk) => {
  console.log("stdout:", String(chunk).trim());
});
child.on("close", (code, signal) => {
  console.log("close:", code, signal);
});

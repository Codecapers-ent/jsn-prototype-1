// Errors from child processes: a missing command and bad arguments.
import { spawn, spawnSync } from "node:child_process";

const child = spawn("definitely-not-a-command-xyz", ["arg"]);
console.log("pid:", child.pid);
child.on("error", (error) => {
  console.log("error:", error.code, error.errno, error.syscall, error.spawnargs);
});
child.on("close", (code, signal) => {
  console.log("close:", code, signal);
});
try {
  spawn(123);
} catch (error) {
  console.log("bad file:", error.name, error.code);
}
try {
  spawnSync("echo", [], { stdio: "bogus" });
} catch (error) {
  console.log("bad stdio:", error.name, error.code);
}

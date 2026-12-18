// Ending a child: kill() with a signal, and the timeout option.
import { spawn, spawnSync } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "kill") {
  setTimeout(() => {}, 30000);
} else {
  const env = { ...process.env, JSN_EXAMPLE_CHILD: "kill" };
  const child = spawn(process.execPath, [process.argv[1] ?? "kill.js"], { env });
  console.log("kill:", child.kill("SIGTERM"), child.killed);
  child.on("exit", (code, signal) => {
    console.log("exit:", code, signal, child.signalCode);
  });
  const timed = spawnSync(process.execPath, [process.argv[1] ?? "kill.js"], {
    env,
    timeout: 200,
    encoding: "utf8",
  });
  console.log("timeout:", timed.status, timed.signal, timed.error.code);
}

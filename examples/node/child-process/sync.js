// Running child processes synchronously. The child is this same program run
// again with a marker in its environment.
import { spawnSync, execSync, execFileSync } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "sync") {
  console.log("sync child");
  process.exit(5);
}
if (process.env.JSN_EXAMPLE_CHILD === "sync-ok") {
  console.log("sync child ok");
  process.exit(0);
}
const env = { ...process.env, JSN_EXAMPLE_CHILD: "sync" };
const result = spawnSync(process.execPath, [process.argv[1] ?? "sync.js"], {
  encoding: "utf8",
  env,
});
console.log("spawnSync:", JSON.stringify(result.stdout), result.status, result.signal);
console.log("execSync:", execSync("echo from shell", { encoding: "utf8" }).trim());
console.log(
  "execFileSync:",
  execFileSync(process.execPath, [process.argv[1] ?? "sync.js"], {
    encoding: "utf8",
    env: { ...process.env, JSN_EXAMPLE_CHILD: "sync-ok" },
  }).trim(),
);
const missing = spawnSync("definitely-not-a-command-xyz", [], { encoding: "utf8" });
console.log("missing:", missing.status, missing.error.code);
try {
  execSync("exit 7", { encoding: "utf8" });
} catch (error) {
  console.log("execSync failed:", error.status, error.signal);
}

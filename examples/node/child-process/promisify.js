// Promisified exec and execFile through util.promisify.
import { exec, execFile } from "node:child_process";
import { promisify } from "node:util";

if (process.env.JSN_EXAMPLE_CHILD === "promisify") {
  console.log("from execFile");
  process.exit(0);
}
const execAsync = promisify(exec);
const execFileAsync = promisify(execFile);
const shell = await execAsync("echo promised");
console.log("exec:", shell.stdout.trim(), JSON.stringify(shell.stderr));
const filed = await execFileAsync(process.execPath, [process.argv[1] ?? "promisify.js"], {
  env: { ...process.env, JSN_EXAMPLE_CHILD: "promisify" },
});
console.log("execFile:", filed.stdout.trim());
try {
  await execAsync("exit 4");
} catch (error) {
  console.log("failed:", error.code, JSON.stringify(error.stdout));
}

// Running a command and gathering its output.
import { exec, execFile } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "exec") {
  console.log("from execFile");
  process.exit(0);
}
await new Promise((resolve) => {
  exec("echo shell output", (error, stdout, stderr) => {
    console.log("exec:", error, stdout.trim(), JSON.stringify(stderr));
    resolve();
  });
});
await new Promise((resolve) => {
  execFile(
    process.execPath,
    [process.argv[1] ?? "exec.js"],
    { env: { ...process.env, JSN_EXAMPLE_CHILD: "exec" } },
    (error, stdout) => {
      console.log("execFile:", error, stdout.trim());
      resolve();
    },
  );
});
await new Promise((resolve) => {
  exec("exit 3", (error, stdout) => {
    console.log("exec failed:", error.code, error.killed, error.signal, JSON.stringify(stdout));
    resolve();
  });
});

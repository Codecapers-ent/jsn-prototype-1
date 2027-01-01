//
// Destroying a child's stream closes this end of its pipe: a child that reads its standard input
// sees the end of it.
//
import { spawn } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD) {
    process.stdin.on("data", () => {});
    process.stdin.on("end", () => console.log("input ended"));
} else {
    const child = spawn(process.execPath, process.argv.slice(1, 2), {
        env: { ...process.env, JSN_EXAMPLE_CHILD: "1" },
        stdio: ["pipe", "pipe", "inherit"],
    });
    child.stdin.on("close", () => console.log("stdin closed", child.stdin.destroyed));
    child.stdout.on("data", (chunk) => console.log("child:", String(chunk).trim()));
    child.on("close", (code, signal) => console.log("exit:", code, signal));
    child.stdin.destroy();
}

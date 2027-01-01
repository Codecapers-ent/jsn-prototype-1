//
// A write to standard output after the reader has gone fails with EPIPE, which reaches the
// program as an 'error' event, instead of ending the program with SIGPIPE.
//
import { spawn, spawnSync } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD) {
    process.stdout.on("error", (error) => {
        process.stderr.write(`${error.code} ${error.syscall}\n`);
        clearInterval(timer);
    });
    const timer = setInterval(() => process.stdout.write("more\n"), 5);
} else if (process.platform === "win32") {
    console.log("Windows has no SIGPIPE.");
} else {
    const child = spawn(process.execPath, process.argv.slice(1, 2), {
        env: { ...process.env, JSN_EXAMPLE_CHILD: "1" },
        stdio: ["ignore", "pipe", "pipe"],
    });
    child.stdout.once("data", () => child.stdout.destroy());
    let errors = "";
    child.stderr.on("data", (chunk) => (errors += chunk));
    child.on("close", (code, signal) => {
        // A program it starts has the signal's default action, which ends it.
        const shell = spawnSync("sh", ["-c", "sleep 0.1; kill -PIPE $$; echo ignored"]);
        console.log(`child: ${errors.trim()}\nexit: ${code} ${signal}\nshell: ${shell.status} ${shell.signal}`);
    });
}

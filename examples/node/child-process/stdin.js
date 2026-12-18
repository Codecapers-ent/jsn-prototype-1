// Writing to a child's stdin. The child reads its stdin and writes it back.
import { spawn, spawnSync } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "stdin") {
  process.stdin.on("data", (chunk) => process.stdout.write(chunk));
} else {
  const env = { ...process.env, JSN_EXAMPLE_CHILD: "stdin" };
  const child = spawn(process.execPath, [process.argv[1] ?? "stdin.js"], { env });
  child.stdout.on("data", (chunk) => {
    console.log("echoed:", String(chunk));
  });
  child.stdin.end("through the pipe");
  const sync = spawnSync(process.execPath, [process.argv[1] ?? "stdin.js"], {
    input: "sync input",
    encoding: "utf8",
    env,
  });
  console.log("sync echoed:", sync.stdout);
}

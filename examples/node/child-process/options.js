// Child options: environment, working directory and stdio arrangements.
import { spawnSync } from "node:child_process";

if (process.env.JSN_EXAMPLE_CHILD === "options") {
  console.log("env:", process.env.JSN_EXAMPLE_VALUE);
  console.log("cwd ends with child-process:", process.cwd().endsWith("child-process"));
  process.exit(0);
}
const env = { ...process.env, JSN_EXAMPLE_CHILD: "options", JSN_EXAMPLE_VALUE: "given" };
const result = spawnSync(process.execPath, [process.argv[1] ?? "options.js"], {
  encoding: "utf8",
  env,
  cwd: new URL(".", import.meta.url),
});
console.log(result.stdout.trim());
const ignored = spawnSync(process.execPath, [process.argv[1] ?? "options.js"], {
  stdio: "ignore",
  env,
});
console.log("ignored:", ignored.stdout, ignored.stderr, ignored.status);

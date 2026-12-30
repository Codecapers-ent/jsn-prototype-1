import { parseArgs } from "node:util";
import pc from "picocolors";
import { listFiles } from "./lib/files.js";

const { values, positionals } = parseArgs({
  options: { count: { type: "string", short: "c", default: "5" } },
  allowPositionals: true,
});

const files = await listFiles(positionals[0] ?? ".");
files.sort((a, b) => b.size - a.size);
for (const { path, size } of files.slice(0, Number(values.count))) {
  console.log(`${pc.bold(String(size).padStart(10))}  ${path}`);
}

//
// Checks that a guide shows the code of example files as they are: that the whole of each file is
// one fenced code block of the guide. The smoke test of the getting started guides runs it, so the
// programs a reader copies from a guide are the ones the smoke test runs.
//
// Usage: node scripts/check-guide-code.mjs <guide.md> <file>...
//

import { readFileSync } from "node:fs";

const [guide, ...files] = process.argv.slice(2);
if (files.length === 0) {
  process.stderr.write("Usage: node scripts/check-guide-code.mjs <guide.md> <file>...\n");
  process.exit(2);
}

//
// Reads a file as text with line feeds, since git can check files out with CRLF on Windows.
//
function read(path) {
  return readFileSync(path, "utf8").replaceAll("\r\n", "\n");
}

const blocks = new Set();
for (const [, code] of read(guide).matchAll(/^```\w*\n(.*?)^```$/gms)) {
  blocks.add(code);
}
for (const file of files) {
  if (!blocks.has(read(file))) {
    process.stderr.write(
      `FAIL: ${guide} has no code block that is ${file}. Change one to match the other.\n`,
    );
    process.exitCode = 1;
  }
}

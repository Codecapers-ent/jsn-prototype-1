//
// Starts a program that serves http://localhost:3000, sends it requests one after another, prints
// what the program printed and each answer, and stops the program. The smoke test of the getting
// started guides runs each guide's server this way under node and as an executable, and compares
// what the two gave, since a server never ends by itself.
//
// Usage: node scripts/visit-server.mjs <request>... -- <program> [<argument>...]
//
// A request is "GET /path", or "POST /path body". The program runs in the current folder, and what
// it writes to standard error goes to this script's. Exits with code 1 when the program ends or
// cannot be reached before every request has its answer.
//

import { spawn } from "node:child_process";

const origin = "http://localhost:3000";
const timeLimitMilliseconds = 30_000;

const separator = process.argv.indexOf("--");
const requests = process.argv.slice(2, separator);
const [program, ...programArguments] = separator < 0 ? [] : process.argv.slice(separator + 1);
if (program === undefined || requests.length === 0) {
  process.stderr.write(
    "Usage: node scripts/visit-server.mjs <request>... -- <program> [<argument>...]\n",
  );
  process.exit(2);
}

const server = spawn(program, programArguments, { stdio: ["ignore", "pipe", "inherit"] });
let printed = "";
let isStopping = false;

//
// Ends the server and this script with `message`, for a visit that cannot go on.
//
function fail(message) {
  isStopping = true;
  process.stderr.write(`${message}\n`);
  server.kill();
  process.exit(1);
}

setTimeout(() => fail("The visit took too long."), timeLimitMilliseconds).unref();
server.on("error", (error) => fail(`The server did not start: ${error.message}`));
server.on("exit", (code) => {
  if (!isStopping) {
    fail(`The server ended with exit code ${code} before the visit was over.`);
  }
});

// Each server prints one line once it listens.
await new Promise((resolve) => {
  server.stdout.setEncoding("utf8");
  server.stdout.on("data", (text) => {
    printed += text;
    if (printed.includes("\n")) {
      resolve();
    }
  });
});

const lines = [];
for (const request of requests) {
  const [, method, path, body] = /^(\S+) (\S+)(?: (.*))?$/s.exec(request);
  try {
    const response = await fetch(origin + path, { method, body });
    lines.push(`${method} ${path}: ${response.status} ${response.headers.get("content-type")}`);
    lines.push(await response.text());
  } catch (error) {
    fail(`${method} ${path} failed: ${error.cause?.message ?? error.message}`);
  }
}

isStopping = true;
await new Promise((resolve) => {
  server.on("close", resolve);
  server.kill();
});
process.stdout.write(`${printed}${lines.join("\n")}\n`);
process.exit(0);

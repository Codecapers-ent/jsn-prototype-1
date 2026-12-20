// A worker that throws as it starts: its error comes to the parent as an 'error' event and
// it exits with code 1. Bad filenames and options throw as node's do.
import { Worker } from "node:worker_threads";

const show = (label, fn) => {
  try {
    fn();
    console.log(label, "no error");
  } catch (error) {
    console.log(label, error.name, error.code, error.message);
  }
};

show("bare name", () => new Worker("worker.js"));
show("file URL string", () => new Worker("file:///tmp/worker.js"));
show("number", () => new Worker(42));
show("env", () => new Worker("./workers/echo.js", { env: 42 }));
show("argv", () => new Worker("./workers/echo.js", { argv: "x" }));
show("execArgv", () => new Worker("./workers/echo.js", { execArgv: "x" }));
show("name", () => new Worker("./workers/echo.js", { name: 7 }));
show("eval with a URL", () => new Worker(new URL("file:///tmp/worker.js"), { eval: true }));

const worker = new Worker(new URL("./workers/throws.js", import.meta.url));
worker.on("error", (error) => {
  console.log("error event", error instanceof RangeError, error.name, error.message, error.extra);
});
worker.on("exit", (code) => console.log("exit", code));

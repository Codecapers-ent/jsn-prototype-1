// A Worker running a module file: online, a message each way with workerData, the worker's
// threadId, threadName and resourceLimits, process's 'worker' event, and the exit code
// process.exit gives. The old generation limit is 64 MB, since node's worker runs out of
// memory while it starts with less on some machines, such as Linux on aarch64.
import { Worker, threadId } from "node:worker_threads";

process.on("worker", (worker) => console.log("process worker event", worker.threadId));
const worker = new Worker(new URL("./workers/echo.js", import.meta.url), {
  workerData: { code: 3, list: [1, 2, 3] },
  name: "  echo  ",
  resourceLimits: { maxOldGenerationSizeMb: 64, stackSizeMb: 4 },
});
console.log("main thread", threadId, worker.threadId, worker.threadName);
worker.on("online", () => console.log("online"));
let count = 0;
worker.on("message", (reply) => {
  console.log("reply", JSON.stringify(reply));
  count += 1;
  worker.postMessage(count < 2 ? count : "exit");
});
worker.on("exit", (code) => {
  console.log("exit", code, worker.threadId, worker.threadName, JSON.stringify(worker.resourceLimits));
});
worker.postMessage("hello");

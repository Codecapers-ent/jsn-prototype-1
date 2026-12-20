// A worker that never ends by itself: unref lets the parent finish its own work, ref keeps
// it alive again, and terminate stops it, with exit code 1, after a message each way.
import { Worker } from "node:worker_threads";

const worker = new Worker(new URL("./workers/forever.js", import.meta.url));
worker.unref();
worker.ref();
worker.on("message", async (message) => {
  console.log("message", message);
  const code = await worker.terminate();
  console.log("terminated", code, worker.threadId);
  console.log("again", await worker.terminate());
  worker.postMessage("after the end");
  console.log("ref and unref after the end", worker.ref(), worker.unref());
});
worker.on("exit", (code) => console.log("exit", code));
worker.postMessage(1);

// A worker for the examples that never ends by itself: it keeps a timer and answers pings.
// It does nothing when run on its own.
import { parentPort } from "node:worker_threads";

if (parentPort) {
  setInterval(() => {}, 1000);
  parentPort.on("message", (message) => parentPort.postMessage(`pong ${message}`));
}

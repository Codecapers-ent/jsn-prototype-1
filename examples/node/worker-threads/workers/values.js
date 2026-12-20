// A worker for the examples that sends back each value it receives, so the structured clone
// is tested both ways. It does nothing when run on its own.
import { parentPort } from "node:worker_threads";

if (parentPort) {
  parentPort.on("message", (value) => {
    if (value instanceof ArrayBuffer) {
      parentPort.postMessage(value, [value]);
      parentPort.postMessage(value.byteLength);
      return;
    }
    parentPort.postMessage(value);
  });
}

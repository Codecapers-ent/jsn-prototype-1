// A worker for the examples: replies to each message with what it knows of itself, and
// exits with the code a message asks for. It does nothing when run on its own.
import { parentPort, workerData, isMainThread, threadId, threadName, resourceLimits } from "node:worker_threads";

if (parentPort) {
  parentPort.on("message", (message) => {
    if (message === "exit") {
      process.exit(workerData?.code ?? 0);
    }
    const { maxOldGenerationSizeMb, stackSizeMb } = resourceLimits;
    parentPort.postMessage({ message, workerData, isMainThread, threadId, threadName, maxOldGenerationSizeMb, stackSizeMb });
    if (message === "last") {
      parentPort.close();
    }
  });
}

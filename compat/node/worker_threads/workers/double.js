// The worker of message.js: doubles the number it receives, replies and exits.
import { parentPort } from "node:worker_threads"

parentPort.on("message", n => {
  parentPort.postMessage(n * 2)
  process.exit(0)
})

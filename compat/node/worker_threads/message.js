// Behaviour: worker threads
//
// Starts a worker from a source string, sends it a message and reads its reply.
//

import { Worker } from "node:worker_threads"

const worker = new Worker(
  "require('node:worker_threads').parentPort.on('message', n => { " +
  "require('node:worker_threads').parentPort.postMessage(n * 2); process.exit(0) })",
  { eval: true })
worker.postMessage(21)
worker.on("message", value => console.log("worker replied", value))
worker.on("exit", code => console.log("worker exited", code))

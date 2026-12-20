// Behaviour: worker threads
//
// Starts a worker from a module file, sends it a message and reads its reply. jsn never
// runs code made from a string, so the worker is a file, not a source string with eval.
//

import { Worker } from "node:worker_threads"

const worker = new Worker(new URL("./workers/double.js", import.meta.url))
worker.postMessage(21)
worker.on("message", value => console.log("worker replied", value))
worker.on("exit", code => console.log("worker exited", code))

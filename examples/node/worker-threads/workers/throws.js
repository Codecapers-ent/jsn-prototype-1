// A worker for the examples that throws as it starts. It does nothing when run on its own.
import { parentPort } from "node:worker_threads";

if (parentPort) {
  const error = new RangeError("out of range in the worker");
  error.extra = 42;
  throw error;
}

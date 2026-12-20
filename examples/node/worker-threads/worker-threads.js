// node:worker_threads on the main thread: its constants, the environment data, the marks
// that stop an object from being cloned or transferred, receiveMessageOnPort,
// moveMessagePortToContext, postMessageToThread's errors, locks, and what require gives.
// Worker is left out of the key list, since jsn does not have it yet.
import workerThreads, * as namespace from "node:worker_threads";
import {
  isMainThread, isInternalThread, threadId, threadName, resourceLimits, parentPort, workerData,
  SHARE_ENV, MessageChannel, BroadcastChannel, MessagePort, markAsUncloneable,
  markAsUntransferable, isMarkedAsUntransferable, receiveMessageOnPort, moveMessagePortToContext,
  postMessageToThread, setEnvironmentData, getEnvironmentData, locks,
} from "worker_threads";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const show = (label, fn) => {
  try {
    console.log(label, fn());
  } catch (error) {
    console.log(label, error.name, error.code, error.message);
  }
};

console.log(Object.keys(workerThreads).filter((key) => key !== "Worker"));
console.log(isMainThread, isInternalThread, threadId, JSON.stringify(threadName), resourceLimits);
console.log(parentPort, workerData, typeof SHARE_ENV, SHARE_ENV === Symbol.for("nodejs.worker_threads.SHARE_ENV"));
console.log(MessageChannel === globalThis.MessageChannel, MessagePort === globalThis.MessagePort,
  BroadcastChannel === globalThis.BroadcastChannel, locks === navigator.locks);
console.log(require("worker_threads") === workerThreads, require("node:worker_threads").locks === locks,
  namespace.postMessageToThread === postMessageToThread);
console.log(Object.getOwnPropertyDescriptor(workerThreads, "locks").writable);

// One Map of environment data for the process.
const key = { name: "key" };
setEnvironmentData(key, [1, 2]);
setEnvironmentData("text", "value");
console.log(getEnvironmentData(key), getEnvironmentData("text"), getEnvironmentData("missing"));
setEnvironmentData("text", undefined);
console.log(getEnvironmentData("text"));

// An uncloneable object: structuredClone and postMessage refuse a plain object or an error,
// but an array, a Map or a Date still clone.
const secret = { token: 1 };
markAsUncloneable(secret);
markAsUncloneable(1);
show("clone", () => structuredClone(secret));
show("nested", () => structuredClone({ inner: [secret] }));
const marked = new TypeError("marked");
markAsUncloneable(marked);
show("error", () => structuredClone(marked));
const list = [1, 2];
markAsUncloneable(list);
show("array", () => structuredClone(list));
const { port1, port2 } = new MessageChannel();
show("postMessage", () => port1.postMessage({ secret }));

// An untransferable ArrayBuffer is copied, never moved.
const pooled = new ArrayBuffer(8);
markAsUntransferable(pooled);
console.log(isMarkedAsUntransferable(pooled), isMarkedAsUntransferable({}), isMarkedAsUntransferable(null));
console.log(structuredClone(pooled).byteLength);
const free = new ArrayBuffer(4);
show("transfer", () => structuredClone(free, { transfer: [free, pooled] }));
console.log(free.byteLength);
show("duplicate", () => structuredClone(free, { transfer: [free, free] }));
show("not a buffer", () => structuredClone(1, { transfer: [{}] }));
show("not an object", () => structuredClone(1, { transfer: [free, 1] }));
show("port transfer", () => port1.postMessage(free, [pooled]));
show("port primitive", () => port1.postMessage(free, [1]));
console.log(free.byteLength);

// receiveMessageOnPort takes a message off a port at once.
show("receive empty", () => receiveMessageOnPort(port2));
port1.postMessage({ n: 1 });
port1.postMessage("two");
show("receive 1", () => receiveMessageOnPort(port2));
show("receive 2", () => receiveMessageOnPort(port2));
show("receive none", () => receiveMessageOnPort(port2));
show("receive object", () => receiveMessageOnPort({}));
const sender = new BroadcastChannel("news");
const receiver = new BroadcastChannel("news");
sender.postMessage("hello");
show("receive channel", () => receiveMessageOnPort(receiver));
sender.close();
receiver.close();
show("receive closed channel", () => receiveMessageOnPort(receiver));

// moveMessagePortToContext needs a port and a context.
show("move nothing", () => moveMessagePortToContext());
show("move object", () => moveMessagePortToContext(port1, {}));
port1.close();
show("move closed", () => moveMessagePortToContext(port1, {}));

// postMessageToThread: the main thread is 0, and no other thread exists. node settles the
// promise for another thread in a later turn of the event loop and jsn in a microtask, so the
// example waits for a timer first, which puts both at the same point when output fails.
await new Promise((resolve) => setTimeout(resolve, 1));
for (const args of [
  [0, "self"],
  [-0, "self"],
  [1, "x", -1],
  [1, "x", [], "1"],
  [1, "x", 0],
  [1, "x", [], 0],
  [1, "x"],
  [1, "x", 100],
  ["1", "x"],
]) {
  try {
    await postMessageToThread(...args);
    console.log("delivered");
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

// locks is navigator.locks' LockManager.
const held = await locks.request("resource", async (lock) => {
  const snapshot = await locks.query();
  return [lock.name, lock.mode, snapshot.held.length];
});
console.log(held);

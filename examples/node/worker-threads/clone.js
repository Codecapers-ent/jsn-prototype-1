// Values sent to a worker and back are structured clones: Maps, Sets, Dates, regular
// expressions, BigInts, typed arrays, errors and shared references survive, and a
// transferred ArrayBuffer is emptied on the side that sent it.
import { Worker } from "node:worker_threads";

const shared = { name: "shared" };
const values = [
  new Map([["a", 1], ["b", [2, 3]]]),
  new Set(["x", 4]),
  new Date(0),
  /ab+c/gi,
  12345678901234567890n,
  new Uint16Array([1, 2, 65535]),
  new TypeError("bad type"),
  { first: shared, second: shared, nested: { array: [1, , 3], value: -0 } },
  "text with é and ✓",
  new ArrayBuffer(8),
];
const describe = (value) => {
  if (value instanceof Map) return ["Map", [...value.entries()]];
  if (value instanceof Set) return ["Set", [...value]];
  if (value instanceof Date) return ["Date", value.toISOString()];
  if (value instanceof RegExp) return ["RegExp", value.source, value.flags];
  if (typeof value === "bigint") return ["BigInt", String(value)];
  if (value instanceof Uint16Array) return ["Uint16Array", [...value]];
  if (value instanceof Error) return ["Error", value.name, value.message, value instanceof TypeError];
  if (value instanceof ArrayBuffer) return ["ArrayBuffer", value.byteLength];
  if (typeof value === "object") {
    return ["object", value.first === value.second, value.nested.array, 1 / value.nested.value];
  }
  return [typeof value, value];
};

const worker = new Worker(new URL("./workers/values.js", import.meta.url));
let index = 0;
worker.on("message", (value) => {
  console.log(...describe(value));
  if (typeof value === "number") {
    worker.terminate();
    return;
  }
  index += 1;
  if (index < values.length - 1) {
    worker.postMessage(values[index]);
  } else if (index === values.length - 1) {
    const buffer = values[index];
    worker.postMessage(buffer, [buffer]);
    console.log("transferred, now", buffer.byteLength);
  }
});
worker.postMessage(values[0]);

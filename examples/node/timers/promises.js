// node:timers/promises: timers that give promises, an async iterator of intervals, the scheduler,
// and cancelling a timer with an AbortSignal.
import { setTimeout, setImmediate, setInterval, scheduler } from "node:timers/promises";
import { promisify } from "node:util";

console.log(await setTimeout(1, "timeout value"));
console.log(await setImmediate("immediate value"));
console.log(promisify(globalThis.setTimeout) === setTimeout);

let count = 0;
for await (const value of setInterval(1, "interval value")) {
  console.log(value, ++count);
  if (count === 3) break;
}

await scheduler.wait(1);
await scheduler.yield();
console.log("scheduler");

const controller = new AbortController();
const pending = setTimeout(1000, "never", { signal: controller.signal });
controller.abort();
try {
  await pending;
} catch (error) {
  console.log(error.name, error.code, error.message);
}
try {
  await setTimeout(1, null, { signal: AbortSignal.abort("reason") });
} catch (error) {
  console.log(error.name, error.cause);
}
for (const options of [{ ref: 1 }, { signal: 1 }, null]) {
  try {
    await setTimeout(1, null, options);
  } catch (error) {
    console.log(error.code, error.message);
  }
}

const intervalController = new AbortController();
let ticks = 0;
try {
  for await (const value of setInterval(1, "tick", { signal: intervalController.signal })) {
    console.log(value, ++ticks);
    if (ticks === 2) intervalController.abort();
  }
} catch (error) {
  console.log(error.name, error.code);
}
console.log(promisify(globalThis.setImmediate) === setImmediate);

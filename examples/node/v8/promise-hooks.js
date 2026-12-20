// node:v8's promiseHooks: the init, before, after and settled hooks around promises made with
// the Promise constructor, then, catch, Promise.resolve and Promise.reject, and the checks of
// the hooks given. The hooks start after the module has been evaluated, inside a timer, so
// the module's own promise is not among them.
import { promiseHooks } from "node:v8";

console.log(Object.keys(promiseHooks), promiseHooks.createHook.length, promiseHooks.onInit.length);
for (const value of [1, async () => {}, null]) {
  try {
    promiseHooks.onSettled(value);
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
try {
  promiseHooks.createHook(null);
} catch (error) {
  console.log(error.name, error.message);
}

setTimeout(() => {
  const ids = new Map();
  const id = (promise) => {
    if (!ids.has(promise)) {
      ids.set(promise, ids.size + 1);
    }
    return ids.get(promise);
  };
  const log = [];
  const stop = promiseHooks.createHook({
    init(promise, parent) {
      log.push(`init ${id(promise)} ${parent ? id(parent) : "-"}`);
    },
    settled(promise) {
      log.push(`settled ${id(promise)}`);
    },
    before(promise) {
      log.push(`before ${id(promise)}`);
    },
    after(promise) {
      log.push(`after ${id(promise)}`);
    },
  });
  const stopSecond = promiseHooks.onInit(() => log.push("second init"));
  const first = new Promise((resolve) => resolve(1));
  first.then((value) => value + 1);
  stopSecond();
  stopSecond();
  Promise.reject(new Error("x")).catch(() => 0);
  new Promise((resolve) => resolve(Promise.resolve(3)));
  setTimeout(() => {
    stop();
    Promise.resolve(4);
    console.log(log.join("\n"));
  }, 5);
}, 1);

import { AsyncLocalStorage } from "node:async_hooks";

const storage = new AsyncLocalStorage({ name: "request", defaultValue: "none" });
const other = new AsyncLocalStorage({ defaultValue: "other-none" });
console.log(storage.name, storage.getStore(), other.getStore());
let finishImmediate;
const immediateDone = new Promise((resolve) => { finishImmediate = resolve; });
storage.run("one", () => {
  console.log("run", storage.getStore());
  process.nextTick(() => console.log("tick", storage.getStore()));
  queueMicrotask(() => console.log("microtask", storage.getStore()));
  Promise.resolve().then(() => console.log("promise", storage.getStore()));
  setTimeout(() => {
    console.log("timer", storage.getStore());
    setImmediate(() => {
      console.log("immediate", storage.getStore());
      finishImmediate();
    });
  }, 1);
  storage.run("two", () => console.log("nested", storage.getStore()));
  console.log("back", storage.getStore());
  console.log("exit", storage.exit(() => storage.getStore()));
  other.run("other-one", () => {
    console.log("both", storage.getStore(), other.getStore());
  });
});
console.log("outside", storage.getStore());
const snapshot = storage.run("snap", () => AsyncLocalStorage.snapshot());
console.log("snapshot", snapshot(() => storage.getStore()));
function readStore() {
  return storage.getStore();
}
const bound = storage.run("bound", () => AsyncLocalStorage.bind(readStore));
console.log("bound", bound.name, bound.length, bound());
storage.run("scoped-outer", () => {
  const scope = storage.withScope("scoped");
  console.log("in scope", storage.getStore());
  scope.dispose();
  console.log("after scope", storage.getStore());
  {
    using inner = storage.withScope("using");
    console.log("using", storage.getStore(), typeof inner.dispose);
  }
  console.log("after using", storage.getStore());
});
async function work() {
  console.log("async start", storage.getStore());
  await new Promise((resolve) => setTimeout(resolve, 20));
  console.log("async after timer", storage.getStore());
  await null;
  console.log("async after await", storage.getStore());
  return storage.getStore();
}
await immediateDone;
await storage.run("async-store", work);
console.log("after async", storage.getStore());
storage.enterWith("entered");
console.log("entered", storage.getStore());
storage.disable();
console.log("disabled", storage.getStore());

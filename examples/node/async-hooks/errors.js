import { AsyncLocalStorage, AsyncResource, createHook } from "node:async_hooks";

function show(label, fn) {
  try {
    console.log(label, fn());
  } catch (error) {
    console.log(label, error.constructor.name, error.code, error.message);
  }
}
const storage = new AsyncLocalStorage();
show("options null", () => new AsyncLocalStorage(null));
show("options number", () => new AsyncLocalStorage(5));
show("run callback", () => storage.run(1, 5));
show("exit callback", () => storage.exit(null));
show("bind undefined", () => AsyncLocalStorage.bind(undefined));
show("bind number", () => AsyncLocalStorage.bind(5));
show("snapshot callback", () => AsyncLocalStorage.snapshot()(5));
show("resource type", () => new AsyncResource(5));
show("resource trigger", () => new AsyncResource("T", { triggerAsyncId: -5 }));
show("resource trigger text", () => new AsyncResource("T", { triggerAsyncId: "5" }));
show("hook undefined", () => createHook(undefined));
show("hook null", () => createHook(null));
show("hook init", () => createHook({ init: 5 }));
show("getStore this", () => storage.getStore.call({}));
console.log("name default", JSON.stringify(new AsyncLocalStorage().name));
console.log("name number", new AsyncLocalStorage({ name: 5 }).name);

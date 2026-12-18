import { AsyncLocalStorage, executionAsyncId } from "node:async_hooks";
import { EventEmitter, EventEmitterAsyncResource } from "node:events";

const storage = new AsyncLocalStorage({ defaultValue: "none" });
storage.run("emitter-store", () => {
  const emitter = new EventEmitterAsyncResource({ name: "my-emitter" });
  console.log("instanceof", emitter instanceof EventEmitter);
  console.log("ids", emitter.asyncId > 1, emitter.triggerAsyncId);
  console.log("async resource", emitter.asyncResource.asyncId() === emitter.asyncId);
  console.log("event emitter back", emitter.asyncResource.eventEmitter === emitter);
  emitter.on("ping", function (value) {
    console.log(
      "listener",
      value,
      executionAsyncId() === emitter.asyncId,
      storage.getStore(),
      this === emitter,
    );
  });
  console.log("emit", emitter.emit("ping", 42));
  console.log("emit missing", emitter.emit("missing"));
  console.log("emitDestroy", emitter.emitDestroy());
});
console.log("outside", storage.getStore());

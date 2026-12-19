import {
  AsyncResource,
  asyncWrapProviders,
  createHook,
  executionAsyncId,
  executionAsyncResource,
  triggerAsyncId,
} from "node:async_hooks";

console.log(executionAsyncId(), triggerAsyncId(), typeof executionAsyncResource());
console.log(asyncWrapProviders.NONE, asyncWrapProviders.PROMISE, asyncWrapProviders.TIMEOUT);
console.log(Object.getPrototypeOf(asyncWrapProviders), Object.isFrozen(asyncWrapProviders));
const events = [];
let resource;
const hook = createHook({
  init(id, type, trigger, res) {
    if (type === "Timeout" || type === "TEST") {
      events.push(`init ${type} ${trigger === 1} ${typeof res}`);
    }
  },
  before(id) {
    if (resource && id === resource.asyncId()) events.push("before resource");
  },
  after(id) {
    if (resource && id === resource.asyncId()) events.push("after resource");
  },
  destroy(id) {
    if (resource && id === resource.asyncId()) events.push("destroy resource");
  },
  promiseResolve(id) {
    events.push("promiseResolve");
  },
});
console.log("enable returns hook", hook.enable() === hook);
resource = new AsyncResource("TEST");
console.log(resource.asyncId() > 1, resource.triggerAsyncId());
console.log(
  resource.runInAsyncScope(
    function (a, b) {
      return [executionAsyncId() === resource.asyncId(), triggerAsyncId(), this.tag, a + b];
    },
    { tag: "this" },
    2,
    3,
  ),
);
console.log("execution resource is resource in scope", resource.runInAsyncScope(
  () => executionAsyncResource() === resource,
));
const bound = resource.bind(() => executionAsyncId() === resource.asyncId());
console.log("bound", bound.name, bound.length, bound());
function named(a, b, c) {
  return executionAsyncId() > 1 && a + b + c;
}
const staticBound = AsyncResource.bind(named, "STATIC", null);
console.log("static bound", staticBound.name, staticBound.length, staticBound(1, 2, 3));
const triggered = new AsyncResource("TRIGGERED", { triggerAsyncId: 7 });
console.log("triggered", triggered.triggerAsyncId());
resource.emitDestroy();
resource.emitDestroy();
Promise.resolve().then(() => console.log("promise callback"));
// The events print from an immediate after the timer, once the destroy hooks
// have run, so a slow start that makes the timer due at once changes nothing.
setTimeout(() => setImmediate(() => {
  console.log(events.join(","));
  console.log("disable returns hook", hook.disable() === hook);
}), 5);

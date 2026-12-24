// DOMException as node's per_context/domexception.js makes it, and undici's MessageEvent,
// CloseEvent and ErrorEvent: prototype chains, own keys, options, codes, the brand checks,
// the dictionary conversions and their messages, and frozen ports.

const e = new DOMException("m", { name: "AbortError", cause: 1 });
console.log(Object.getPrototypeOf(DOMException) === Function.prototype, DOMException.length, e.code, e.cause, e instanceof Error);
console.log(Object.getOwnPropertyNames(e), String(e), e.stack.split("\n")[0]);
const q = new QuotaExceededError("q", { quota: 2, requested: 3 });
console.log(q.quota, q.requested, q.name, q.code, QuotaExceededError.length, Object.getPrototypeOf(QuotaExceededError) === DOMException);
try {
  Object.getOwnPropertyDescriptor(DOMException.prototype, "name").get.call({});
} catch (error) {
  console.log(error.code, error.message, error.toString(), Object.getOwnPropertyNames(error));
}
class Sub extends DOMException {}
console.log(new Sub("s", "NotFoundError").code, Object.getPrototypeOf(new Sub()) === Sub.prototype);
console.log(Object.getPrototypeOf(Reflect.construct(DOMException, ["x"], Object)) === Object.prototype);
for (const bad of [{ quota: NaN }, { requested: -1 }, { quota: 3, requested: 2 }]) {
  try {
    new QuotaExceededError("q", bad);
  } catch (error) {
    console.log(error.name, error.message);
  }
}
console.log(new DOMException("a", null).name, new DOMException().name, new DOMException(1, 5).name, new DOMException("a", "ValidationError").code);

for (const C of [MessageEvent, CloseEvent, ErrorEvent]) {
  try {
    new C();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
console.log(MessageEvent.length, CloseEvent.length, ErrorEvent.length);
console.log(Object.getOwnPropertyNames(CloseEvent.prototype), Object.getOwnPropertyDescriptor(ErrorEvent.prototype, "lineno").enumerable);
const attempts = [
  () => new CloseEvent("x", 5),
  () => new ErrorEvent("x", { message: Symbol("s") }),
  () => new MessageEvent("x", { ports: [1] }),
  () => new MessageEvent("x", { source: {} }),
  () => new MessageEvent("x", { ports: 1 }),
  () => Object.getOwnPropertyDescriptor(MessageEvent.prototype, "data").get.call({}),
];
for (const attempt of attempts) {
  try {
    attempt();
  } catch (error) {
    console.log(error.code, error.message);
  }
}
const message = new MessageEvent("m", { data: 1, ports: [], origin: 5, bubbles: 1 });
console.log(Object.isFrozen(message.ports), message.ports, message.bubbles, message.origin, String(message));
console.log(new CloseEvent("c", { code: 70000, reason: 5, wasClean: 1 }).code, new ErrorEvent("e", { lineno: -1 }).lineno, new ErrorEvent("e").error, new ErrorEvent("e", null).message);
const { port1, port2 } = new MessageChannel();
const withPort = new MessageEvent("m", { source: port1, ports: [port1] });
console.log(withPort.source === port1, withPort.ports[0] === port1);
port2.onmessage = (event) => {
  console.log(event.constructor.name, event.data, event.ports.length, Object.isFrozen(event.ports));
  port1.close();
  port2.close();
};
port1.postMessage("hello");

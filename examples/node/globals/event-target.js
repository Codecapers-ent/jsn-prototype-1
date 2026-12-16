// EventTarget, Event and CustomEvent: listeners in order, once, handleEvent objects,
// stopImmediatePropagation, preventDefault, passive listeners, a signal that removes a listener,
// the event's state during and after a dispatch, and the errors for wrong arguments.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

attempt(() => new Event());
attempt(() => new EventTarget().dispatchEvent({}));
attempt(() => new EventTarget().addEventListener("x"));
attempt(() => new EventTarget().addEventListener("x", 5));
attempt(() => Event.prototype.type);

const event = new Event("go", { cancelable: true });
console.log(event.type, event.bubbles, event.cancelable, event.composed, event.eventPhase);
console.log(event.defaultPrevented, event.returnValue, event.cancelBubble, event.isTrusted);
console.log(event.target, event.currentTarget, event.srcElement, typeof event.timeStamp, event.composedPath());
console.log(Object.getOwnPropertyNames(event), Object.keys(event), Event.AT_TARGET, event.BUBBLING_PHASE);

const target = new EventTarget();
const order = [];
target.addEventListener("go", function (received) {
  order.push(["a", this === target, received.eventPhase, received.target === target, received.currentTarget === target, received.composedPath().length]);
  received.preventDefault();
});
target.addEventListener("go", { handleEvent() { order.push(["b", this === target]); } }, { once: true });
target.addEventListener("go", received => {
  order.push("c");
  received.stopImmediatePropagation();
});
target.addEventListener("go", () => order.push("d"));
console.log(target.dispatchEvent(event), event.defaultPrevented, event.eventPhase, event.currentTarget, event.target === target);
console.log(order);
console.log(target.dispatchEvent(new Event("go")), order.length);

const custom = new CustomEvent("x", { detail: { a: 1 } });
console.log(custom.detail, custom instanceof Event, String(custom), Object.prototype.toString.call(target));
console.log(new CustomEvent("y").detail);

const controller = new AbortController();
target.addEventListener("z", () => console.log("never"), { signal: controller.signal });
controller.abort();
target.dispatchEvent(new Event("z"));

const passive = new Event("p", { cancelable: true });
target.addEventListener("p", received => {
  received.preventDefault();
  console.log("passive", received.defaultPrevented);
}, { passive: true });
target.dispatchEvent(passive);
console.log(new Event("q", { bubbles: 1 }).bubbles, event.returnValue);

const twice = () => console.log("added once");
target.addEventListener("t", twice);
target.addEventListener("t", twice);
target.dispatchEvent(new Event("t"));
target.removeEventListener("t", twice);
target.dispatchEvent(new Event("t"));

const legacy = new Event("old");
legacy.initEvent("new", true, true);
console.log(legacy.type, legacy.bubbles, legacy.cancelable);

class Emitter extends EventTarget {}
const emitter = new Emitter();
emitter.addEventListener("hello", received => console.log("subclass", received.type, received.target === emitter));
emitter.dispatchEvent(new Event("hello"));
console.log(Object.keys(EventTarget.prototype), Object.keys(CustomEvent.prototype));

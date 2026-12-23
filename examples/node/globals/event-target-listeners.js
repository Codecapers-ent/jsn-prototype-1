// What node's EventTarget does beyond adding and dispatching: the warnings it gives for too
// many listeners and for a listener that does nothing, the symbols an Event carries, a
// listener removed by its signal, an error thrown by a listener reaching uncaughtException,
// inspecting an Event, and the checks on the type and options.
import { inspect } from "node:util";
import { getEventListeners, setMaxListeners } from "node:events";

// The default handler prints warnings with the process id, so it is taken off and this one
// keeps them instead.
process.removeAllListeners("warning");
const warnings = [];
process.on("warning", (warning) => warnings.push(`${warning.name}: ${warning.message}`));

// More listeners than the limit give one MaxListenersExceededWarning.
const crowded = new EventTarget();
setMaxListeners(2, crowded);
for (let index = 0; index < 4; index++) {
  crowded.addEventListener("tick", () => {});
}

// A listener that is undefined adds nothing and warns.
const target = new EventTarget();
target.addEventListener("tick", undefined);
console.log("listeners after undefined", getEventListeners(target, "tick").length);

// An Event keeps its fields under symbols.
const event = new Event("tick", { cancelable: true });
const descriptions = Object.getOwnPropertySymbols(event).map((symbol) => symbol.description);
console.log("event symbols", descriptions.join(", "));
console.log("timeStamp is a performance time", event.timeStamp >= 0 && event.timeStamp < 1e7);
console.log("isTrusted", event.isTrusted, Object.getOwnPropertyDescriptor(Event.prototype, "isTrusted").get.name);

// A listener added with a signal comes off when the signal aborts.
const controller = new AbortController();
const seen = [];
target.addEventListener("tick", (event) => seen.push(event.type), { signal: controller.signal });
target.dispatchEvent(new Event("tick"));
controller.abort();
target.dispatchEvent(new Event("tick"));
console.log("signal listener ran", seen.length, "times; left", getEventListeners(target, "tick").length);

// An abort event is trusted.
const other = new AbortController();
other.signal.addEventListener("abort", (event) => console.log("abort trusted", event.isTrusted));
other.abort();

// stopImmediatePropagation skips the listeners after it, and a passive listener cannot prevent
// the default.
const order = [];
target.addEventListener("go", (event) => { order.push("first"); event.stopImmediatePropagation(); });
target.addEventListener("go", () => order.push("second"));
target.addEventListener("cancel", (event) => event.preventDefault(), { passive: true });
console.log("dispatch result", target.dispatchEvent(new Event("go")), order.join(" "));
console.log("passive prevented", !target.dispatchEvent(new Event("cancel", { cancelable: true })));

// Inspecting shows the event's fields, and the target's class name.
console.log(inspect(new Event("shown"), { depth: 0 }).replace(/timeStamp: [\d.]+/, "timeStamp: N"));
console.log(inspect(new EventTarget()));
console.log(inspect({ nested: new Event("deep") }, { depth: -1 }));

// The type and options are checked.
for (const attempt of [
  () => target.addEventListener(Symbol("s"), () => {}),
  () => target.addEventListener("x", 5),
  () => target.addEventListener("x", () => {}, 3),
  () => target.dispatchEvent({}),
  () => EventTarget.prototype.addEventListener.call({}, "x", () => {}),
  () => new Event(),
]) {
  try {
    attempt();
  } catch (error) {
    console.log(error.code ?? error.name, error.message);
  }
}

// A listener's error reaches uncaughtException on the next tick, after the other listeners ran.
process.once("uncaughtException", (error) => {
  console.log("uncaught", error.message);
  console.log(warnings.join("\n"));
});
target.addEventListener("boom", () => { throw new Error("listener failed"); });
target.addEventListener("boom", () => console.log("second listener still ran"));
target.dispatchEvent(new Event("boom"));

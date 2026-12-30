// AbortSignal.any's composite signals, a composite of a composite, a composite of a timeout
// signal, the default abort reason's stack, Error.stackTraceLimit, util.inspect of a
// controller and a signal, util.aborted, util.transferableAbortSignal and
// util.transferableAbortController, and the brand and private-field checks.

import util from "node:util";

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

const first = new AbortController();
const second = new AbortController();
const inner = AbortSignal.any([first.signal, second.signal]);
const outer = AbortSignal.any([inner, first.signal]);
inner.addEventListener("abort", (event) => console.log("inner", event.isTrusted, inner.reason));
outer.addEventListener("abort", () => console.log("outer", outer.reason));
console.log(inner.aborted, outer.aborted, AbortSignal.any([]).aborted);
second.abort("second");
console.log(inner.aborted, outer.aborted, AbortSignal.any([inner]).reason);

const timed = AbortSignal.any([AbortSignal.timeout(5)]);
timed.onabort = () => console.log("timed", timed.reason.name, timed.reason.message);
setTimeout(() => console.log("timed aborted", timed.aborted), 60);

const controller = new AbortController();
console.log(util.inspect(controller), util.inspect(controller.signal));
console.log(util.inspect({ a: { b: controller } }, { depth: 0 }), util.inspect([controller], { depth: 1 }));
controller.abort();
console.log(util.inspect(controller), JSON.stringify(controller.signal.reason.stack));
console.log(controller.signal.reason instanceof DOMException, controller.signal.reason.code);

Error.stackTraceLimit = 0;
console.log(JSON.stringify(new Error("none").stack), JSON.stringify(new TypeError("none").stack));
Error.stackTraceLimit = "3";
console.log(new Error("text").stack, Object.hasOwn(new Error("text"), "stack"));
Error.stackTraceLimit = 10;

attempt(() => AbortSignal.any(1));
attempt(() => AbortSignal.any([Object.create(AbortSignal.prototype)]));
attempt(() => Object.getOwnPropertyDescriptor(AbortSignal.prototype, "aborted").get.call({}));
attempt(() => Object.getOwnPropertyDescriptor(AbortSignal.prototype, "reason").get.call(null));
attempt(() => AbortSignal.prototype.throwIfAborted.call(1));
attempt(() => Object.getOwnPropertyDescriptor(AbortController.prototype, "signal").get.call({}));
attempt(() => AbortController.prototype.abort.call({}));
attempt(() => AbortController());

console.log(util.aborted.constructor.name, util.aborted.length, util.aborted.name);
const pending = new AbortController();
// util.aborted holds its listener only as long as the resource lives, so the resource is kept in a
// binding: an object nothing keeps may be collected before the abort, and the promise then never
// settles, in node as in jsn, whenever a collection falls between the two.
const abortResource = {};
util.aborted(pending.signal, abortResource).then((value) => console.log("aborted resolved", value.type, value.isTrusted));
util.aborted(AbortSignal.abort(), []).then((value) => console.log("already aborted", value));
util.aborted(1, {}).catch((error) => console.log("bad signal", error.code, error.message));
util.aborted(pending.signal, 1).catch((error) => console.log("bad resource", error.code, error.message));
pending.abort();
void abortResource;

const signal = new AbortController().signal;
console.log(util.transferableAbortSignal(signal) === signal);
attempt(() => util.transferableAbortSignal(1));
attempt(() => util.transferableAbortSignal({}));
const transferable = util.transferableAbortController();
console.log(transferable.signal.aborted, transferable instanceof AbortController);
transferable.abort("bye");
console.log(transferable.signal.reason);

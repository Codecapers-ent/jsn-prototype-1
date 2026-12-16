// AbortController and AbortSignal: aborting with and without a reason, the abort event and
// onabort, throwIfAborted, AbortSignal.abort, AbortSignal.any, AbortSignal.timeout, whose timer
// does not keep the program running, and the errors for wrong arguments.

function attempt(run) {
  try {
    console.log("ok", run());
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

attempt(() => new AbortSignal());

const controller = new AbortController();
const signal = controller.signal;
console.log(signal.aborted, signal.reason, typeof signal.onabort, signal.onabort);
console.log(Object.prototype.toString.call(signal), Object.prototype.toString.call(controller));
signal.onabort = received => console.log("onabort", received.type, received.isTrusted, received.target === signal);
signal.addEventListener("abort", () => console.log("listener"));
controller.abort();
console.log(signal.aborted, signal.reason.name, signal.reason.message, signal.reason.code);
controller.abort("again");
console.log(signal.reason.name);
attempt(() => signal.throwIfAborted());
attempt(() => new AbortController().signal.throwIfAborted());

const aborted = AbortSignal.abort("why");
console.log(aborted.aborted, aborted.reason);

const first = new AbortController();
const second = new AbortController();
const any = AbortSignal.any([first.signal, second.signal]);
any.onabort = () => console.log("any aborted", any.reason);
second.abort(7);
console.log(any.aborted);
console.log(AbortSignal.any([AbortSignal.abort("early")]).reason);

attempt(() => AbortSignal.any([1]));
attempt(() => AbortSignal.timeout(-1));
attempt(() => AbortSignal.timeout("x"));

const soon = AbortSignal.timeout(5);
soon.onabort = () => console.log("timeout", soon.reason.name, soon.reason.message, soon.reason.code);
setTimeout(() => console.log("after the timeout", soon.aborted), 50);
AbortSignal.timeout(100000);

console.log(Object.keys(AbortSignal.prototype), Object.keys(AbortController.prototype));

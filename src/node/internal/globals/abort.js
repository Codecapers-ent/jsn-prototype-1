// node:internal/globals/abort: the AbortController and AbortSignal globals, as node gives them.
// The runtime runs this module before the program's entry module when the program names one of
// them, as docs/node-modules.md explains. AbortSignal.timeout's timer does not keep the program
// running, as node's does not.

import { DOMException } from "node:internal/globals/dom-exception";
import { Event, EventTarget, trustEvent } from "node:internal/globals/event-target";
import { ERR_ILLEGAL_CONSTRUCTOR, ERR_INVALID_ARG_TYPE, ERR_INVALID_THIS, validateInteger } from "node:internal/errors";

// The token that lets this module make an AbortSignal, which the program cannot construct.
const kCreate = Symbol("kCreate");

// The state of each AbortSignal: whether it aborted, why, its onabort handler, and the signals
// AbortSignal.any made from it.
const signals = new WeakMap();

function signalOf(object) {
  const state = signals.get(object);
  if (state === undefined) {
    throw new ERR_INVALID_THIS("AbortSignal");
  }
  return state;
}

function createSignal() {
  return new AbortSignal(kCreate);
}

// Aborts `signal` with `reason`, fires its "abort" event, then aborts every signal
// AbortSignal.any made from it, as the DOM's "signal abort" does.
function abortSignal(signal, reason) {
  const state = signalOf(signal);
  if (state.aborted) {
    return;
  }
  state.aborted = true;
  state.reason = reason;
  const dependents = state.dependents;
  state.dependents = [];
  signal.dispatchEvent(trustEvent(new Event("abort")));
  for (const dependent of dependents) {
    abortSignal(dependent, reason);
  }
}

export class AbortSignal extends EventTarget {
  constructor(token = undefined) {
    if (token !== kCreate) {
      throw new ERR_ILLEGAL_CONSTRUCTOR();
    }
    super();
    signals.set(this, { aborted: false, reason: undefined, onabort: null, handlerAdded: false, dependents: [] });
  }

  get aborted() {
    return signalOf(this).aborted;
  }

  get reason() {
    return signalOf(this).reason;
  }

  throwIfAborted() {
    const state = signalOf(this);
    if (state.aborted) {
      throw state.reason;
    }
  }

  get onabort() {
    return signalOf(this).onabort;
  }

  set onabort(handler) {
    const state = signalOf(this);
    state.onabort = typeof handler === "function" || (typeof handler === "object" && handler !== null) ? handler : null;
    // The handler takes its place among the listeners when it is first set, as an event handler
    // attribute does, and keeps it when it changes.
    if (state.onabort !== null && !state.handlerAdded) {
      state.handlerAdded = true;
      this.addEventListener("abort", event => {
        const current = signalOf(this).onabort;
        if (typeof current === "function") {
          current.call(this, event);
        }
      });
    }
  }

  static abort(reason = new DOMException("This operation was aborted", "AbortError")) {
    const signal = createSignal();
    const state = signalOf(signal);
    state.aborted = true;
    state.reason = reason;
    return signal;
  }

  static timeout(delay) {
    validateInteger(delay, "delay", 0, 4294967295);
    const signal = createSignal();
    const timer = setTimeout(() => {
      abortSignal(signal, new DOMException("The operation was aborted due to timeout", "TimeoutError"));
    }, delay);
    timer.unref();
    return signal;
  }

  static any(sources) {
    const list = [...sources];
    list.forEach((source, index) => {
      if (!signals.has(source)) {
        const error = new ERR_INVALID_ARG_TYPE(`signals[${index}]`, "AbortSignal", source);
        error.message = `signals[${index}] is not of type AbortSignal.`;
        throw error;
      }
    });
    const signal = createSignal();
    for (const source of list) {
      const state = signals.get(source);
      if (state.aborted) {
        const own = signalOf(signal);
        own.aborted = true;
        own.reason = state.reason;
        return signal;
      }
    }
    for (const source of list) {
      signals.get(source).dependents.push(signal);
    }
    return signal;
  }
}

Object.defineProperty(AbortSignal.prototype, Symbol.toStringTag, { value: "AbortSignal", configurable: true });
for (const name of ["aborted", "onabort"]) {
  const descriptor = Object.getOwnPropertyDescriptor(AbortSignal.prototype, name);
  descriptor.enumerable = true;
  Object.defineProperty(AbortSignal.prototype, name, descriptor);
}

// The signal of each AbortController.
const controllers = new WeakMap();

function controllerSignal(object) {
  const signal = controllers.get(object);
  if (signal === undefined) {
    throw new ERR_INVALID_THIS("AbortController");
  }
  return signal;
}

export class AbortController {
  constructor() {
    controllers.set(this, createSignal());
  }

  get signal() {
    return controllerSignal(this);
  }

  abort(reason = new DOMException("This operation was aborted", "AbortError")) {
    abortSignal(controllerSignal(this), reason);
  }
}

Object.defineProperty(AbortController.prototype, Symbol.toStringTag, { value: "AbortController", configurable: true });
for (const name of ["signal", "abort"]) {
  const descriptor = Object.getOwnPropertyDescriptor(AbortController.prototype, name);
  descriptor.enumerable = true;
  Object.defineProperty(AbortController.prototype, name, descriptor);
}

for (const [name, value] of [["AbortController", AbortController], ["AbortSignal", AbortSignal]]) {
  Object.defineProperty(globalThis, name, { value, writable: true, enumerable: false, configurable: true });
}

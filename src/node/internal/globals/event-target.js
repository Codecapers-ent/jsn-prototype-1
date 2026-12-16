// node:internal/globals/event-target: the Event, EventTarget and CustomEvent globals, as node
// gives them. The runtime runs this module before the program's entry module when the program
// names one of them, as docs/node-modules.md explains. An error a listener throws is thrown
// again from a microtask, so it reaches the program as an uncaught exception, as node's does,
// and the other listeners still run.

import { DOMException } from "node:internal/globals/dom-exception";
import { ERR_INVALID_ARG_TYPE, ERR_MISSING_ARGS, ERR_INVALID_THIS } from "node:internal/errors";

const NONE = 0;
const CAPTURING_PHASE = 1;
const AT_TARGET = 2;
const BUBBLING_PHASE = 3;

// When the program started, for each event's timeStamp, in milliseconds since then.
const timeOrigin = Date.now();

// The state of each Event, kept away from the object so that only the getters read it.
const events = new WeakMap();

// The listeners of each EventTarget: a Map from each event type to an array of listener
// records, in the order they were added.
const targets = new WeakMap();

function eventOf(object, name = "Event") {
  const state = events.get(object);
  if (state === undefined) {
    throw new ERR_INVALID_THIS(name);
  }
  return state;
}

function listenersOf(object) {
  const listeners = targets.get(object);
  if (listeners === undefined) {
    throw new ERR_INVALID_THIS("EventTarget");
  }
  return listeners;
}

export class Event {
  constructor(type, options = undefined) {
    if (arguments.length === 0) {
      throw new ERR_MISSING_ARGS("type");
    }
    if (options !== undefined && options !== null && typeof options !== "object") {
      throw new ERR_INVALID_ARG_TYPE("options", "object", options);
    }
    events.set(this, {
      type: `${type}`,
      bubbles: Boolean(options?.bubbles),
      cancelable: Boolean(options?.cancelable),
      composed: Boolean(options?.composed),
      target: null,
      currentTarget: null,
      eventPhase: NONE,
      defaultPrevented: false,
      inPassiveListener: false,
      stopPropagation: false,
      stopImmediatePropagation: false,
      dispatching: false,
      isTrusted: false,
      timeStamp: Date.now() - timeOrigin,
    });
  }

  get type() {
    return eventOf(this).type;
  }

  get target() {
    return eventOf(this).target;
  }

  get currentTarget() {
    return eventOf(this).currentTarget;
  }

  get srcElement() {
    return eventOf(this).target;
  }

  get eventPhase() {
    return eventOf(this).eventPhase;
  }

  get bubbles() {
    return eventOf(this).bubbles;
  }

  get cancelable() {
    return eventOf(this).cancelable;
  }

  get composed() {
    return eventOf(this).composed;
  }

  get defaultPrevented() {
    const state = eventOf(this);
    return state.cancelable && state.defaultPrevented;
  }

  get returnValue() {
    return !this.defaultPrevented;
  }

  set returnValue(value) {
    if (!value) {
      this.preventDefault();
    }
  }

  get cancelBubble() {
    return eventOf(this).stopPropagation;
  }

  set cancelBubble(value) {
    if (value) {
      eventOf(this).stopPropagation = true;
    }
  }

  get timeStamp() {
    return eventOf(this).timeStamp;
  }

  get isTrusted() {
    return eventOf(this).isTrusted;
  }

  initEvent(type, bubbles = false, cancelable = false) {
    if (arguments.length === 0) {
      throw new ERR_MISSING_ARGS("type");
    }
    const state = eventOf(this);
    if (state.dispatching) {
      return;
    }
    state.type = `${type}`;
    state.bubbles = Boolean(bubbles);
    state.cancelable = Boolean(cancelable);
  }

  composedPath() {
    const state = eventOf(this);
    return state.dispatching ? [state.currentTarget] : [];
  }

  stopPropagation() {
    eventOf(this).stopPropagation = true;
  }

  stopImmediatePropagation() {
    const state = eventOf(this);
    state.stopPropagation = true;
    state.stopImmediatePropagation = true;
  }

  preventDefault() {
    const state = eventOf(this);
    if (state.cancelable && !state.inPassiveListener) {
      state.defaultPrevented = true;
    }
  }
}

for (const [name, value] of [["NONE", NONE], ["CAPTURING_PHASE", CAPTURING_PHASE], ["AT_TARGET", AT_TARGET], ["BUBBLING_PHASE", BUBBLING_PHASE]]) {
  Object.defineProperty(Event, name, { value, enumerable: true });
}
Object.defineProperty(Event.prototype, Symbol.toStringTag, { value: "Event", configurable: true });
makeEnumerable(Event.prototype);

// Marks an event made by the runtime, such as a signal's "abort" event, as trusted.
export function trustEvent(event) {
  eventOf(event).isTrusted = true;
  return event;
}

export class CustomEvent extends Event {
  #detail;

  constructor(type, options = undefined) {
    if (arguments.length === 0) {
      throw new ERR_MISSING_ARGS("type");
    }
    super(type, options);
    this.#detail = options?.detail ?? null;
  }

  get detail() {
    if (!(#detail in this)) {
      throw new ERR_INVALID_THIS("CustomEvent");
    }
    return this.#detail;
  }
}

Object.defineProperty(CustomEvent.prototype, Symbol.toStringTag, { value: "CustomEvent", configurable: true });
makeEnumerable(CustomEvent.prototype);

// The listeners of `type` on `target`, an EventTarget, in the order they were added, or null
// when `target` is no EventTarget, for node:events's getEventListeners and listenerCount.
export function targetListeners(target, type) {
  const listeners = targets.get(target);
  if (listeners === undefined) {
    return null;
  }
  return (listeners.get(`${type}`) ?? []).map(record => record.listener);
}

// Reads the capture flag of the options of addEventListener and removeEventListener: a boolean
// or an object with `capture`.
function captureOf(options) {
  if (typeof options === "boolean") {
    return options;
  }
  return Boolean(options?.capture);
}

export class EventTarget {
  constructor() {
    targets.set(this, new Map());
  }

  addEventListener(type, listener, options = undefined) {
    if (arguments.length < 2) {
      throw new ERR_MISSING_ARGS("type", "listener");
    }
    const listeners = listenersOf(this);
    if (listener === null || listener === undefined) {
      return;
    }
    if (typeof listener !== "function" && typeof listener !== "object") {
      throw new ERR_INVALID_ARG_TYPE("listener", "EventListener", listener);
    }
    const capture = captureOf(options);
    const once = typeof options === "object" && options !== null && Boolean(options.once);
    const passive = typeof options === "object" && options !== null && Boolean(options.passive);
    const signal = typeof options === "object" && options !== null ? options.signal : undefined;
    if (signal?.aborted) {
      return;
    }
    const name = `${type}`;
    let records = listeners.get(name);
    if (records === undefined) {
      records = [];
      listeners.set(name, records);
    }
    for (const record of records) {
      if (record.listener === listener && record.capture === capture) {
        return;
      }
    }
    const record = { listener, capture, once, passive, removed: false };
    records.push(record);
    if (signal !== undefined) {
      signal.addEventListener("abort", () => {
        this.removeEventListener(name, listener, { capture });
      }, { once: true });
    }
  }

  removeEventListener(type, listener, options = undefined) {
    if (arguments.length < 2) {
      throw new ERR_MISSING_ARGS("type", "listener");
    }
    const listeners = listenersOf(this);
    const name = `${type}`;
    const records = listeners.get(name);
    if (records === undefined) {
      return;
    }
    const capture = captureOf(options);
    const index = records.findIndex(record => record.listener === listener && record.capture === capture);
    if (index === -1) {
      return;
    }
    records[index].removed = true;
    records.splice(index, 1);
    if (records.length === 0) {
      listeners.delete(name);
    }
  }

  dispatchEvent(event) {
    const listeners = listenersOf(this);
    if (!events.has(event)) {
      throw new ERR_INVALID_ARG_TYPE("event", "Event", event);
    }
    const state = events.get(event);
    if (state.dispatching) {
      throw new DOMException("The event is already being dispatched", "InvalidStateError");
    }
    state.dispatching = true;
    state.target = this;
    state.currentTarget = this;
    state.eventPhase = AT_TARGET;
    const records = listeners.get(state.type);
    if (records !== undefined) {
      for (const record of records.slice()) {
        if (record.removed) {
          continue;
        }
        if (record.once) {
          this.removeEventListener(state.type, record.listener, { capture: record.capture });
        }
        state.inPassiveListener = record.passive;
        try {
          const listener = record.listener;
          if (typeof listener === "function") {
            listener.call(this, event);
          } else if (typeof listener.handleEvent === "function") {
            listener.handleEvent(event);
          }
        } catch (error) {
          queueMicrotask(() => {
            throw error;
          });
        }
        state.inPassiveListener = false;
        if (state.stopImmediatePropagation) {
          break;
        }
      }
    }
    state.dispatching = false;
    state.currentTarget = null;
    state.eventPhase = NONE;
    return !event.defaultPrevented;
  }
}

Object.defineProperty(EventTarget.prototype, Symbol.toStringTag, { value: "EventTarget", configurable: true });
makeEnumerable(EventTarget.prototype);

// Makes the methods and accessors of a class's prototype enumerable, as WebIDL's are.
function makeEnumerable(prototype) {
  for (const key of Object.getOwnPropertyNames(prototype)) {
    if (key === "constructor") {
      continue;
    }
    const descriptor = Object.getOwnPropertyDescriptor(prototype, key);
    descriptor.enumerable = true;
    Object.defineProperty(prototype, key, descriptor);
  }
}

for (const [name, value] of [["Event", Event], ["EventTarget", EventTarget], ["CustomEvent", CustomEvent]]) {
  Object.defineProperty(globalThis, name, { value, writable: true, enumerable: false, configurable: true });
}

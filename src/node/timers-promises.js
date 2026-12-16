//
// node:timers/promises, node's timers that give promises. The code is node's own
// lib/timers/promises.js from v26.15.0, with node's primordials written as ordinary calls and its
// internal Timeout and Immediate classes replaced by the global setTimeout, setInterval and
// setImmediate that jsn's runtime gives natively. It also gives setTimeout and setImmediate the
// util.promisify.custom function node gives them, these timers. docs/node-modules.md explains
// how built-in modules work.
//

import {
  AbortError,
  ERR_ILLEGAL_CONSTRUCTOR,
  ERR_INVALID_THIS,
  validateAbortSignal,
  validateBoolean,
  validateNumber,
  validateObject,
} from "node:internal/errors";

const kScheduler = Symbol("kScheduler");
const kEmptyObject = Object.freeze({ __proto__: null });

const globalTimers = {
  setTimeout: globalThis.setTimeout,
  setInterval: globalThis.setInterval,
  setImmediate: globalThis.setImmediate,
  clearTimeout: globalThis.clearTimeout,
  clearInterval: globalThis.clearInterval,
  clearImmediate: globalThis.clearImmediate,
};

function validateOptions(options) {
  validateObject(options, "options");
  if (typeof options?.signal !== "undefined") {
    validateAbortSignal(options.signal, "options.signal");
  }
  if (typeof options?.ref !== "undefined") {
    validateBoolean(options.ref, "options.ref");
  }
}

// Settles `promise` once the timer `timer` runs, or rejects it with an AbortError once `signal`
// aborts first, the way node's cancelListenerHandler does.
function whenAbortable(timer, clear, signal, promise, reject) {
  if (!signal) {
    return promise;
  }
  let fired = false;
  const oncancel = () => {
    if (!fired) {
      clear(timer);
      reject(new AbortError(undefined, { cause: signal?.reason }));
    }
  };
  signal.addEventListener("abort", oncancel);
  return promise.finally(() => {
    fired = true;
    signal.removeEventListener("abort", oncancel);
  });
}

function setTimeout(after, value, options = kEmptyObject) {
  try {
    if (typeof after !== "undefined") {
      validateNumber(after, "delay");
    }
    validateOptions(options);
  } catch (err) {
    return Promise.reject(err);
  }

  const { signal, ref = true } = options;

  if (signal?.aborted) {
    return Promise.reject(new AbortError(undefined, { cause: signal.reason }));
  }

  const { promise, resolve, reject } = Promise.withResolvers();
  const timeout = globalTimers.setTimeout(resolve, after, value);
  if (!ref) {
    timeout.unref();
  }
  return whenAbortable(timeout, globalTimers.clearTimeout, signal, promise, reject);
}

function setImmediate(value, options = kEmptyObject) {
  try {
    validateOptions(options);
  } catch (err) {
    return Promise.reject(err);
  }

  const { signal, ref = true } = options;

  if (signal?.aborted) {
    return Promise.reject(new AbortError(undefined, { cause: signal.reason }));
  }

  const { promise, resolve, reject } = Promise.withResolvers();
  const immediate = globalTimers.setImmediate(resolve, value);
  if (!ref) {
    immediate.unref();
  }
  return whenAbortable(immediate, globalTimers.clearImmediate, signal, promise, reject);
}

async function* setInterval(after, value, options = kEmptyObject) {
  if (typeof after !== "undefined") {
    validateNumber(after, "delay");
  }
  validateOptions(options);

  const { signal, ref = true } = options;

  if (signal?.aborted) {
    throw new AbortError(undefined, { cause: signal.reason });
  }

  let onCancel;
  let interval;
  try {
    let notYielded = 0;
    let callback;
    interval = globalTimers.setInterval(() => {
      notYielded++;
      if (callback) {
        callback();
        callback = undefined;
      }
    }, after);
    if (!ref) {
      interval.unref();
    }
    if (signal) {
      onCancel = () => {
        globalTimers.clearInterval(interval);
        if (callback) {
          callback(Promise.reject(new AbortError(undefined, { cause: signal.reason })));
          callback = undefined;
        }
      };
      signal.addEventListener("abort", onCancel, { once: true });
    }

    while (!signal?.aborted) {
      if (notYielded === 0) {
        await new Promise((resolve) => callback = resolve);
      }
      for (; notYielded > 0; notYielded--) {
        yield value;
      }
    }
    throw new AbortError(undefined, { cause: signal?.reason });
  } finally {
    globalTimers.clearInterval(interval);
    signal?.removeEventListener("abort", onCancel);
  }
}

// Scheduler is an API the WICG is discussing for the web, which node gives only as
// timers/promises' `scheduler` object.
class Scheduler {
  constructor() {
    throw new ERR_ILLEGAL_CONSTRUCTOR();
  }

  yield() {
    if (!this[kScheduler]) {
      throw new ERR_INVALID_THIS("Scheduler");
    }
    return setImmediate();
  }

  wait(delay, options) {
    if (!this[kScheduler]) {
      throw new ERR_INVALID_THIS("Scheduler");
    }
    return setTimeout(delay, undefined, options);
  }
}

const scheduler = Reflect.construct(function () {
  this[kScheduler] = true;
}, [], Scheduler);

// util.promisify(setTimeout) and util.promisify(setImmediate) give these timers, as in node.
const promisifyCustom = Symbol.for("nodejs.util.promisify.custom");
for (const [timer, custom] of [[globalTimers.setTimeout, setTimeout], [globalTimers.setImmediate, setImmediate]]) {
  if (!Object.hasOwn(timer, promisifyCustom)) {
    Object.defineProperty(timer, promisifyCustom, {
      enumerable: true,
      get() {
        return custom;
      },
    });
  }
}

export { setTimeout, setImmediate, setInterval, scheduler };

export default { setTimeout, setImmediate, setInterval, scheduler };

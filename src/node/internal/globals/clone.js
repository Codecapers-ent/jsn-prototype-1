// node:internal/globals/clone: the structuredClone global, as node gives it: a deep copy of a
// value through the HTML structured clone algorithm, which keeps cycles and shared references,
// and throws a DataCloneError for a value it cannot copy, such as a function. Its transfer
// option moves ArrayBuffers. The runtime runs this module before the program's entry module when
// the program names structuredClone, as docs/node-modules.md explains.

import { DOMException } from "node:internal/globals/dom-exception";
import { ERR_INVALID_ARG_TYPE, ERR_MISSING_ARGS } from "node:internal/errors";

const typedArrayPrototype = Object.getPrototypeOf(Uint8Array.prototype);
const typedArrayTag = Object.getOwnPropertyDescriptor(typedArrayPrototype, Symbol.toStringTag).get;
const arrayBufferByteLength = Object.getOwnPropertyDescriptor(ArrayBuffer.prototype, "byteLength").get;
const sharedArrayBufferByteLength = typeof SharedArrayBuffer === "function"
  ? Object.getOwnPropertyDescriptor(SharedArrayBuffer.prototype, "byteLength").get
  : undefined;
const dataViewByteLength = Object.getOwnPropertyDescriptor(DataView.prototype, "byteLength").get;
const regExpSource = Object.getOwnPropertyDescriptor(RegExp.prototype, "source").get;
const regExpFlags = Object.getOwnPropertyDescriptor(RegExp.prototype, "flags").get;

// The error constructors whose name a cloned error keeps; any other name clones as Error.
const errorConstructors = { Error, EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError };

// Returns whether calling `method` on `value` works, which tells whether `value` has the
// internal slots the method reads, such as a Map's.
function hasSlots(method, value) {
  try {
    method.call(value);
    return true;
  } catch {
    return false;
  }
}

function cannotClone(text) {
  return new DOMException(`${text} could not be cloned.`, "DataCloneError");
}

// The name V8 gives an object it cannot clone: #<Name>, from its constructor.
function objectName(value) {
  let name = "Object";
  try {
    const constructor = value.constructor;
    if (typeof constructor === "function" && typeof constructor.name === "string" && constructor.name !== "") {
      name = constructor.name;
    }
  } catch {
    // An object whose constructor throws is named Object.
  }
  return `#<${name}>`;
}

// Copies the own enumerable string-keyed properties of `source` onto `target`, each cloned.
function copyProperties(source, target, memory) {
  for (const key of Object.keys(source)) {
    target[key] = cloneValue(source[key], memory);
  }
}

function cloneValue(value, memory) {
  if (typeof value === "symbol") {
    throw cannotClone(String(value));
  }
  if (typeof value === "function") {
    throw cannotClone(Function.prototype.toString.call(value));
  }
  if (value === null || typeof value !== "object") {
    return value;
  }
  const seen = memory.get(value);
  if (seen !== undefined) {
    return seen;
  }
  let copy;
  if (Array.isArray(value)) {
    copy = new Array(value.length);
    memory.set(value, copy);
    copyProperties(value, copy, memory);
    return copy;
  }
  if (hasSlots(Date.prototype.getTime, value)) {
    copy = new Date(Date.prototype.getTime.call(value));
  } else if (value !== RegExp.prototype && hasSlots(regExpSource, value)) {
    copy = new RegExp(regExpSource.call(value), regExpFlags.call(value));
  } else if (hasSlots(Boolean.prototype.valueOf, value)) {
    copy = Object(Boolean.prototype.valueOf.call(value));
  } else if (hasSlots(Number.prototype.valueOf, value)) {
    copy = Object(Number.prototype.valueOf.call(value));
  } else if (hasSlots(String.prototype.valueOf, value)) {
    copy = Object(String.prototype.valueOf.call(value));
  } else if (hasSlots(BigInt.prototype.valueOf, value)) {
    copy = Object(BigInt.prototype.valueOf.call(value));
  } else if (hasSlots(Symbol.prototype.valueOf, value)) {
    throw cannotClone(String(Symbol.prototype.valueOf.call(value)));
  } else if (hasSlots(arrayBufferByteLength, value)) {
    copy = value.slice(0);
  } else if (sharedArrayBufferByteLength !== undefined && hasSlots(sharedArrayBufferByteLength, value)) {
    copy = value;
  } else if (typedArrayTag.call(value) !== undefined) {
    const Constructor = globalThis[typedArrayTag.call(value)];
    const buffer = cloneValue(value.buffer, memory);
    copy = new Constructor(buffer, value.byteOffset, value.length);
  } else if (hasSlots(dataViewByteLength, value)) {
    const buffer = cloneValue(value.buffer, memory);
    copy = new DataView(buffer, value.byteOffset, value.byteLength);
  } else if (hasSlots(Map.prototype.has, value)) {
    copy = new Map();
    memory.set(value, copy);
    for (const [key, entry] of Map.prototype.entries.call(value)) {
      copy.set(cloneValue(key, memory), cloneValue(entry, memory));
    }
    return copy;
  } else if (hasSlots(Set.prototype.has, value)) {
    copy = new Set();
    memory.set(value, copy);
    for (const entry of Set.prototype.values.call(value)) {
      copy.add(cloneValue(entry, memory));
    }
    return copy;
  } else if (Error.isError(value)) {
    copy = cloneError(value, memory);
    return copy;
  } else if (
    hasSlots(WeakMap.prototype.has, value) ||
    hasSlots(WeakSet.prototype.has, value) ||
    hasSlots(WeakRef.prototype.deref, value) ||
    Object.prototype.toString.call(value) === "[object Promise]"
  ) {
    throw cannotClone(objectName(value));
  } else {
    copy = {};
    memory.set(value, copy);
    copyProperties(value, copy, memory);
    return copy;
  }
  memory.set(value, copy);
  return copy;
}

// Clones an error: its name when it is a built-in error's, its own message, its stack and its
// cause.
function cloneError(value, memory) {
  const name = value.name;
  const Constructor = Object.hasOwn(errorConstructors, name) ? errorConstructors[name] : Error;
  const message = Object.getOwnPropertyDescriptor(value, "message");
  const copy = message !== undefined && "value" in message ? new Constructor(`${message.value}`) : new Constructor();
  memory.set(value, copy);
  const stack = value.stack;
  if (typeof stack === "string") {
    Object.defineProperty(copy, "stack", { value: stack, writable: true, enumerable: false, configurable: true });
  }
  if (Object.hasOwn(value, "cause")) {
    Object.defineProperty(copy, "cause", {
      value: cloneValue(value.cause, memory),
      writable: true,
      enumerable: false,
      configurable: true,
    });
  }
  return copy;
}

export function structuredClone(value, options = undefined) {
  if (arguments.length === 0) {
    // node 26 passes its whole message as the argument name.
    throw new ERR_MISSING_ARGS("The value argument must be specified");
  }
  if (options !== undefined && options !== null && typeof options !== "object") {
    throw new ERR_INVALID_ARG_TYPE("options", "Object", options);
  }
  const memory = new Map();
  const transfer = options?.transfer;
  const moved = [];
  if (transfer !== undefined) {
    if (transfer === null || typeof transfer !== "object" || typeof transfer[Symbol.iterator] !== "function") {
      throw new ERR_INVALID_ARG_TYPE("options.transfer", "Array", transfer);
    }
    for (const item of transfer) {
      const index = moved.length;
      if (!hasSlots(arrayBufferByteLength, item)) {
        throw cannotClone(typeof item === "object" && item !== null ? objectName(item) : String(item));
      }
      if (moved.includes(item)) {
        throw new DOMException(`ArrayBuffer at index ${index} is a duplicate of an earlier ArrayBuffer.`, "DataCloneError");
      }
      moved.push(item);
    }
    // A transferred buffer is moved rather than copied: the clone holds its bytes and the
    // original is left detached.
    for (const item of moved) {
      memory.set(item, item.transfer());
    }
  }
  return cloneValue(value, memory);
}

Object.defineProperty(globalThis, "structuredClone", {
  value: structuredClone,
  writable: true,
  enumerable: true,
  configurable: true,
});

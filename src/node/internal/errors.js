// node:internal/errors: node's errors with a code, such as ERR_INVALID_ARG_TYPE, with the
// messages node gives them, for the built-in modules to throw. Only the built-in modules can
// import it, as docs/node-modules.md explains.

const native = import.meta.jsn;

// The class of each error with a code: a subclass of `Base` whose `code` is `key`, and whose
// toString gives `Name [key]: message`, as node's own classes do.
// The class takes its base's name, as node's do, so `error.constructor.name` is, say, TypeError.
function makeNodeError(Base, key, format) {
  const NodeError = class extends Base {
    constructor(...args) {
      super(format(...args));
      this.code = key;
    }

    toString() {
      return `${this.name} [${key}]: ${this.message}`;
    }
  };
  Object.defineProperty(NodeError, "name", { value: Base.name, configurable: true });
  return NodeError;
}

// The names of types that ERR_INVALID_ARG_TYPE writes as "of type ...".
const typeNames = ["string", "function", "number", "object", "Function", "Object", "boolean", "bigint", "symbol"];
const className = /^[A-Z][a-zA-Z0-9]*$/;

// How node describes a value it did not expect: its type and value, its class, or its name.
export function describeReceived(value) {
  if (value === null) {
    return "null";
  }
  if (value === undefined) {
    return "undefined";
  }
  switch (typeof value) {
    case "bigint":
      return `type bigint (${value}n)`;
    case "number":
      if (value === 0) {
        return 1 / value === -Infinity ? "type number (-0)" : "type number (0)";
      }
      return `type number (${value})`;
    case "boolean":
      return `type boolean (${value})`;
    case "symbol":
      return `type symbol (${String(value)})`;
    case "function":
      return `function ${value.name}`;
    case "object":
      if (value.constructor && "name" in value.constructor) {
        return `an instance of ${value.constructor.name}`;
      }
      return native.inspect(value);
    default: {
      let shown = value;
      if (shown.length > 28) {
        shown = `${shown.slice(0, 25)}...`;
      }
      if (!shown.includes("'")) {
        return `type string ('${shown}')`;
      }
      return `type string (${JSON.stringify(shown)})`;
    }
  }
}

// Joins `items` as node's messages do: "a", "a or b", or "a, b, or c".
function joinChoices(items, last) {
  if (items.length > 2) {
    return `${items.slice(0, -1).join(", ")}, ${last} ${items[items.length - 1]}`;
  }
  return items.join(` ${last} `);
}

function invalidArgTypeMessage(name, expected, actual) {
  const expectedList = Array.isArray(expected) ? expected : [expected];
  let message = "The ";
  if (name.endsWith(" argument")) {
    message += `${name} `;
  } else {
    message += `"${name}" ${name.includes(".") ? "property" : "argument"} `;
  }
  message += "must be ";
  const types = [];
  const instances = [];
  const other = [];
  for (const value of expectedList) {
    if (typeNames.includes(value)) {
      types.push(value.toLowerCase());
    } else if (className.test(value)) {
      instances.push(value);
    } else {
      other.push(value);
    }
  }
  if (instances.length > 0) {
    const position = types.indexOf("object");
    if (position !== -1) {
      types.splice(position, 1);
      instances.push("Object");
    }
  }
  const parts = [];
  if (types.length > 0) {
    parts.push(types.length > 1 ? `one of type ${joinChoices(types, "or")}` : `of type ${types[0]}`);
  }
  if (instances.length > 0) {
    parts.push(`an instance of ${joinChoices(instances, "or")}`);
  }
  if (other.length > 0) {
    if (other.length > 1) {
      parts.push(`one of ${joinChoices(other, "or")}`);
    } else {
      parts.push(other[0].toLowerCase() !== other[0] ? `an ${other[0]}` : other[0]);
    }
  }
  message += parts.join(" or ");
  return `${message}. Received ${describeReceived(actual)}`;
}

// Puts a _ between each group of three digits, as node writes a large number it received.
function addNumericalSeparator(text) {
  let result = "";
  let index = text.length;
  const start = text[0] === "-" ? 1 : 0;
  for (; index >= start + 4; index -= 3) {
    result = `_${text.slice(index - 3, index)}${result}`;
  }
  return `${text.slice(0, index)}${result}`;
}

function outOfRangeMessage(name, range, input) {
  let received;
  if (Number.isInteger(input) && Math.abs(input) > 2 ** 32) {
    received = addNumericalSeparator(String(input));
  } else if (typeof input === "bigint") {
    received = String(input);
    if (input > 2n ** 32n || input < -(2n ** 32n)) {
      received = addNumericalSeparator(received);
    }
    received += "n";
  } else {
    received = native.inspect(input);
  }
  return `The value of "${name}" is out of range. It must be ${range}. Received ${received}`;
}

export const ERR_INVALID_ARG_TYPE = makeNodeError(TypeError, "ERR_INVALID_ARG_TYPE", invalidArgTypeMessage);
export const ERR_OUT_OF_RANGE = makeNodeError(RangeError, "ERR_OUT_OF_RANGE", outOfRangeMessage);
export const ERR_INVALID_ARG_VALUE = makeNodeError(TypeError, "ERR_INVALID_ARG_VALUE", (name, value, reason = "is invalid") => {
  let shown = native.inspect(value);
  if (shown.length > 128) {
    shown = `${shown.slice(0, 128)}...`;
  }
  return `The ${name.includes(".") ? "property" : "argument"} '${name}' ${reason}. Received ${shown}`;
});
export const ERR_UNHANDLED_ERROR = makeNodeError(Error, "ERR_UNHANDLED_ERROR", (error = undefined) => {
  const message = "Unhandled error.";
  return error === undefined ? message : `${message} (${error})`;
});

export const ERR_MISSING_ARGS = makeNodeError(TypeError, "ERR_MISSING_ARGS", (...names) => {
  const quoted = names.map(name => `"${name}"`);
  let list;
  if (quoted.length === 1) {
    list = `${quoted[0]} argument`;
  } else if (quoted.length === 2) {
    list = `${quoted[0]} and ${quoted[1]} arguments`;
  } else {
    list = `${quoted.slice(0, -1).join(", ")}, and ${quoted[quoted.length - 1]} arguments`;
  }
  return `The ${list} must be specified`;
});
export const ERR_INVALID_THIS = makeNodeError(TypeError, "ERR_INVALID_THIS", type => `Value of "this" must be of type ${type}`);
export const ERR_ILLEGAL_CONSTRUCTOR = makeNodeError(TypeError, "ERR_ILLEGAL_CONSTRUCTOR", () => "Illegal constructor");
export const ERR_ENCODING_NOT_SUPPORTED = makeNodeError(RangeError, "ERR_ENCODING_NOT_SUPPORTED", encoding => `The "${encoding}" encoding is not supported`);
export const ERR_ENCODING_INVALID_ENCODED_DATA = makeNodeError(TypeError, "ERR_ENCODING_INVALID_ENCODED_DATA", encoding => `The encoded data was not valid for encoding ${encoding}`);
export const ERR_FALSY_VALUE_REJECTION = makeNodeError(Error, "ERR_FALSY_VALUE_REJECTION", () => "Promise was rejected with falsy value");
export const ERR_INVALID_MIME_SYNTAX = makeNodeError(TypeError, "ERR_INVALID_MIME_SYNTAX", (production, str, invalidIndex) => {
  const at = invalidIndex !== -1 ? ` at ${invalidIndex}` : "";
  return `The MIME syntax for a ${production} in "${str}" is invalid` + at;
});
export const ERR_PARSE_ARGS_INVALID_OPTION_VALUE = makeNodeError(TypeError, "ERR_PARSE_ARGS_INVALID_OPTION_VALUE", message => message);
export const ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL = makeNodeError(TypeError, "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", argument => `Unexpected argument '${argument}'. This command does not take positional arguments`);
export const ERR_PARSE_ARGS_UNKNOWN_OPTION = makeNodeError(TypeError, "ERR_PARSE_ARGS_UNKNOWN_OPTION", (option, allowPositionals) => {
  const suggestDashDash = allowPositionals ? ". To specify a positional " +
    "argument starting with a '-', place it at the end of the command after " +
    `'--', as in '-- ${JSON.stringify(option)}` : "";
  return `Unknown option '${option}'${suggestDashDash}`;
});
export const ERR_THROTTLED = makeNodeError(Error, "ERR_THROTTLED", () => "The call was dropped by the throttled function");
export const ERR_BUFFER_OUT_OF_BOUNDS = makeNodeError(RangeError, "ERR_BUFFER_OUT_OF_BOUNDS", (name = undefined) => {
  if (name) {
    return `"${name}" is outside of buffer bounds`;
  }
  return "Attempt to access memory outside buffer bounds";
});
export const ERR_INVALID_BUFFER_SIZE = makeNodeError(RangeError, "ERR_INVALID_BUFFER_SIZE", size => `Buffer size must be a multiple of ${size}`);
export const ERR_INVALID_STATE = makeNodeError(Error, "ERR_INVALID_STATE", state => `Invalid state: ${state}`);
ERR_INVALID_STATE.TypeError = makeNodeError(TypeError, "ERR_INVALID_STATE", state => `Invalid state: ${state}`);
ERR_INVALID_STATE.RangeError = makeNodeError(RangeError, "ERR_INVALID_STATE", state => `Invalid state: ${state}`);

// node's genericNodeError: an Error with the given message and extra properties.
export function genericNodeError(message, errorProperties) {
  const error = new Error(message);
  Object.assign(error, errorProperties);
  return error;
}

export function validateBuffer(buffer, name = "buffer") {
  if (!ArrayBuffer.isView(buffer)) {
    throw new ERR_INVALID_ARG_TYPE(name, ["Buffer", "TypedArray", "DataView"], buffer);
  }
}
export const ERR_UNKNOWN_ENCODING = makeNodeError(TypeError, "ERR_UNKNOWN_ENCODING", encoding => `Unknown encoding: ${encoding}`);

// node's AbortError, which an aborted operation rejects or throws with.
export class AbortError extends Error {
  constructor(message = "The operation was aborted", options = undefined) {
    if (options !== undefined && typeof options !== "object") {
      throw new ERR_INVALID_ARG_TYPE("options", "Object", options);
    }
    super(message, options);
    this.code = "ABORT_ERR";
    this.name = "AbortError";
  }
}

// node's validators, which throw the errors above.
export function validateNumber(value, name, min = undefined, max = undefined) {
  if (typeof value !== "number") {
    throw new ERR_INVALID_ARG_TYPE(name, "number", value);
  }
  if ((min != null && value < min) || (max != null && value > max) || ((min != null || max != null) && Number.isNaN(value))) {
    const range = `${min != null ? `>= ${min}` : ""}${min != null && max != null ? " && " : ""}${max != null ? `<= ${max}` : ""}`;
    throw new ERR_OUT_OF_RANGE(name, range, value);
  }
}

export function validateInteger(value, name, min = Number.MIN_SAFE_INTEGER, max = Number.MAX_SAFE_INTEGER) {
  if (typeof value !== "number") {
    throw new ERR_INVALID_ARG_TYPE(name, "number", value);
  }
  if (!Number.isInteger(value)) {
    throw new ERR_OUT_OF_RANGE(name, "an integer", value);
  }
  if (value < min || value > max) {
    throw new ERR_OUT_OF_RANGE(name, `>= ${min} && <= ${max}`, value);
  }
}

export function validateString(value, name) {
  if (typeof value !== "string") {
    throw new ERR_INVALID_ARG_TYPE(name, "string", value);
  }
}

export function validateOneOf(value, name, oneOf) {
  if (!oneOf.includes(value)) {
    const allowed = oneOf.map(choice => (typeof choice === "string" ? `'${choice}'` : String(choice))).join(", ");
    throw new ERR_INVALID_ARG_VALUE(name, value, "must be one of: " + allowed);
  }
}

export function validateArray(value, name, minLength = 0) {
  if (!Array.isArray(value)) {
    throw new ERR_INVALID_ARG_TYPE(name, "Array", value);
  }
  if (value.length < minLength) {
    throw new ERR_INVALID_ARG_VALUE(name, value, `must have a length of at least ${minLength}`);
  }
}

export function validateStringArray(value, name) {
  validateArray(value, name);
  for (let i = 0; i < value.length; ++i) {
    if (typeof value[i] !== "string") {
      throw new ERR_INVALID_ARG_TYPE(`${name}[${i}]`, "string", value[i]);
    }
  }
}

export function validateBooleanArray(value, name) {
  validateArray(value, name);
  for (let i = 0; i < value.length; ++i) {
    if (value[i] !== true && value[i] !== false) {
      throw new ERR_INVALID_ARG_TYPE(`${name}[${i}]`, "boolean", value[i]);
    }
  }
}

export function validateUnion(value, name, union) {
  if (!union.includes(value)) {
    throw new ERR_INVALID_ARG_TYPE(name, `('${union.join("|")}')`, value);
  }
}

export function validateBoolean(value, name) {
  if (typeof value !== "boolean") {
    throw new ERR_INVALID_ARG_TYPE(name, "boolean", value);
  }
}

export function validateFunction(value, name) {
  if (typeof value !== "function") {
    throw new ERR_INVALID_ARG_TYPE(name, "Function", value);
  }
}

// node's validateObject options: which values besides a plain object it accepts.
export const kValidateObjectNone = 0;
export const kValidateObjectAllowNullable = 1 << 0;
export const kValidateObjectAllowArray = 1 << 1;
export const kValidateObjectAllowFunction = 1 << 2;
export const kValidateObjectAllowObjects = kValidateObjectAllowArray | kValidateObjectAllowFunction;

export function validateObject(value, name, options = kValidateObjectNone) {
  if ((value === null && (options & kValidateObjectAllowNullable) === 0) ||
    (Array.isArray(value) && (options & kValidateObjectAllowArray) === 0) ||
    (value !== null && typeof value !== "object" && (typeof value !== "function" || (options & kValidateObjectAllowFunction) === 0))) {
    throw new ERR_INVALID_ARG_TYPE(name, "Object", value);
  }
}

// An AbortSignal, or anything that reads as one: what node's validateAbortSignal accepts.
export function validateAbortSignal(signal, name) {
  if (signal !== undefined && (signal === null || typeof signal !== "object" || !("aborted" in signal))) {
    throw new ERR_INVALID_ARG_TYPE(name, "AbortSignal", signal);
  }
}

export const inspect = native.inspect;

//
// node:util, node's utilities. Most of them are node's own code from v26.15.0's lib/util.js and
// lib/internal/util.js, in the modules under node:internal/util. util.format and util.inspect
// are jsn's own inspect in src/runtime/inspect.zig, the one console.log uses, reached through
// import.meta.jsn: util.inspect takes node's depth option and calls a value's
// util.inspect.custom method, and the other options keep their defaults. Node's deprecated
// isArray, the other is* functions, _extend, toUSVString (DEP0044 to DEP0060, DEP0175) and
// util.types.isNativeError (DEP0197) are left out. jsn has no process object yet, so
// util.debuglog never logs, util.styleText gives text without colors unless its validateStream
// option is false, and the functions that need process or libuv, such as getSystemErrorName,
// getCallSites and parseEnv, are not here yet. docs/node-modules.md explains how built-in
// modules work.
//

import {
  AbortError,
  ERR_FALSY_VALUE_REJECTION,
  ERR_INVALID_ARG_TYPE,
  ERR_INVALID_ARG_VALUE,
  kValidateObjectAllowArray,
  validateAbortSignal,
  validateBoolean,
  validateFunction,
  validateObject,
  validateOneOf,
  validateString,
} from "node:internal/errors";
import { emitWarning } from "node:internal/warnings";
import types from "node:util/types";
import { isDeepStrictEqual as deepStrictEqual, isPartialStrictEqual } from "node:internal/util/comparisons";
import debounce from "node:internal/util/debounce";
import throttle from "node:internal/util/throttle";
import { MIMEType, MIMEParams } from "node:internal/mime";
import { parseArgs } from "node:internal/util/parse_args/parse_args";
import { diff } from "node:internal/util/diff";
import "node:timers";

const native = import.meta.jsn;

const kCustomInspectSymbol = Symbol.for("nodejs.util.inspect.custom");
const kCustomPromisifiedSymbol = Symbol.for("nodejs.util.promisify.custom");
const kCustomPromisifyArgsSymbol = Symbol("customPromisifyArgs");

const inspectDefaultOptions = Object.seal({
  showHidden: false,
  depth: 2,
  colors: false,
  customInspect: true,
  showProxy: false,
  maxArrayLength: 100,
  maxStringLength: 10000,
  breakLength: 80,
  compact: 3,
  sorted: false,
  getters: false,
  numericSeparator: false,
});

// The depth native.inspect takes for an inspect depth option: null means every level, as in node.
function nativeDepth(depth) {
  return depth === null ? Infinity : depth;
}

// Indents every line after the first of a custom inspect method's text by `indentation`, as node
// does when it puts that text inside another value's.
function formatCustom(ctx, value, recurseTimes) {
  const maybeCustom = value?.[kCustomInspectSymbol];
  if (ctx.customInspect && typeof maybeCustom === "function" && maybeCustom !== inspect) {
    const depth = ctx.depth === null ? null : ctx.depth - recurseTimes;
    const options = { ...ctx, ...ctx.userOptions };
    delete options.userOptions;
    options.stylize = stylizeNoColor;
    const result = maybeCustom.call(value, depth, options, inspect);
    if (result !== value) {
      if (typeof result !== "string") {
        return formatCustom(ctx, result, recurseTimes);
      }
      return result;
    }
  }
  return native.inspect(value, nativeDepth(ctx.depth));
}

function stylizeNoColor(text) {
  return text;
}

export function inspect(value, opts) {
  const ctx = {
    budget: {},
    indentationLvl: 0,
    seen: [],
    currentDepth: 0,
    stylize: stylizeNoColor,
    ...inspectDefaultOptions,
  };
  if (arguments.length > 1) {
    if (arguments.length > 2) {
      if (arguments[2] !== undefined) {
        ctx.depth = arguments[2];
      }
      if (arguments.length > 3 && arguments[3] !== undefined) {
        ctx.colors = arguments[3];
      }
    }
    if (typeof opts === "boolean") {
      ctx.showHidden = opts;
    } else if (opts) {
      for (const key of Object.keys(opts)) {
        if (Object.hasOwn(inspectDefaultOptions, key) || key === "stylize") {
          ctx[key] = opts[key];
        } else if (ctx.userOptions === undefined) {
          ctx.userOptions = opts;
        }
      }
    }
  }
  return formatCustom(ctx, value, 0);
}

inspect.custom = kCustomInspectSymbol;

Object.defineProperty(inspect, "defaultOptions", {
  get() {
    return inspectDefaultOptions;
  },
  set(options) {
    validateObject(options, "options");
    return Object.assign(inspectDefaultOptions, options);
  },
});

const defaultFG = 39;
const defaultBG = 49;
inspect.colors = {
  __proto__: null,
  reset: [0, 0],
  bold: [1, 22],
  dim: [2, 22],
  italic: [3, 23],
  underline: [4, 24],
  blink: [5, 25],
  inverse: [7, 27],
  hidden: [8, 28],
  strikethrough: [9, 29],
  doubleunderline: [21, 24],
  black: [30, defaultFG],
  red: [31, defaultFG],
  green: [32, defaultFG],
  yellow: [33, defaultFG],
  blue: [34, defaultFG],
  magenta: [35, defaultFG],
  cyan: [36, defaultFG],
  white: [37, defaultFG],
  bgBlack: [40, defaultBG],
  bgRed: [41, defaultBG],
  bgGreen: [42, defaultBG],
  bgYellow: [43, defaultBG],
  bgBlue: [44, defaultBG],
  bgMagenta: [45, defaultBG],
  bgCyan: [46, defaultBG],
  bgWhite: [47, defaultBG],
  framed: [51, 54],
  overlined: [53, 55],
  gray: [90, defaultFG],
  redBright: [91, defaultFG],
  greenBright: [92, defaultFG],
  yellowBright: [93, defaultFG],
  blueBright: [94, defaultFG],
  magentaBright: [95, defaultFG],
  cyanBright: [96, defaultFG],
  whiteBright: [97, defaultFG],
  bgGray: [100, defaultBG],
  bgRedBright: [101, defaultBG],
  bgGreenBright: [102, defaultBG],
  bgYellowBright: [103, defaultBG],
  bgBlueBright: [104, defaultBG],
  bgMagentaBright: [105, defaultBG],
  bgCyanBright: [106, defaultBG],
  bgWhiteBright: [107, defaultBG],
};

function defineColorAlias(target, alias) {
  Object.defineProperty(inspect.colors, alias, {
    get() {
      return this[target];
    },
    set(value) {
      this[target] = value;
    },
    configurable: true,
    enumerable: false,
  });
}

defineColorAlias("gray", "grey");
defineColorAlias("gray", "blackBright");
defineColorAlias("bgGray", "bgGrey");
defineColorAlias("bgGray", "bgBlackBright");
defineColorAlias("dim", "faint");
defineColorAlias("strikethrough", "crossedout");
defineColorAlias("strikethrough", "strikeThrough");
defineColorAlias("strikethrough", "crossedOut");
defineColorAlias("hidden", "conceal");
defineColorAlias("inverse", "swapColors");
defineColorAlias("inverse", "swapcolors");
defineColorAlias("doubleunderline", "doubleUnderline");

// node colors a regular expression's groups when it inspects with colors; jsn's inspect has no
// colors, so this style leaves the text as it is.
function highlightRegExp(regexpString) {
  return regexpString;
}

inspect.styles = Object.assign({ __proto__: null }, {
  special: "cyan",
  number: "yellow",
  bigint: "yellow",
  boolean: "yellow",
  undefined: "grey",
  null: "bold",
  string: "green",
  symbol: "green",
  date: "magenta",
  regexp: highlightRegExp,
  module: "underline",
});
inspect.styles.regexp.colors = ["green", "red", "yellow", "cyan", "magenta"];

export function format(...args) {
  return native.format(...args);
}

export function formatWithOptions(inspectOptions, ...args) {
  validateObject(inspectOptions, "inspectOptions", kValidateObjectAllowArray);
  return native.format(...args);
}

// From node's lib/internal/util/inspect.js.
const ansi = new RegExp(
  "(?:\\u001B\\][\\s\\S]*?(?:\\u0007|\\u001B\\u005C|\\u009C))" +
  "|[\\u001B\\u009B][[\\]()#;?]*" +
  "(?:\\d{1,4}(?:[;:]\\d{0,4})*)?" +
  "[\\dA-PR-TZcf-nq-uy=><~]", "g",
);

export function stripVTControlCharacters(str) {
  validateString(str, "str");
  if (str.indexOf("\u001B") === -1 && str.indexOf("\u009B") === -1) {
    return str;
  }
  return str.replace(ansi, "");
}

// From node's lib/util.js.
const kEscape = "\u001b[";
const kEscapeEnd = "m";
const kDimCode = 2;
const kBoldCode = 1;
const kHexCloseSeq = kEscape + "39" + kEscapeEnd;
const hexColorRegExp = /^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$/;

function codesToStyle(codes) {
  const openNum = codes[0];
  return {
    __proto__: null,
    openSeq: kEscape + openNum + kEscapeEnd,
    closeSeq: kEscape + codes[1] + kEscapeEnd,
    keepClose: openNum === kDimCode || openNum === kBoldCode,
  };
}

function replaceCloseCode(str, closeSeq, openSeq, keepClose) {
  const closeLen = closeSeq.length;
  let index = str.indexOf(closeSeq);
  if (index === -1) return str;
  let result = "";
  let lastIndex = 0;
  const replacement = keepClose ? closeSeq + openSeq : openSeq;
  do {
    const afterClose = index + closeLen;
    if (afterClose < str.length) {
      result += str.slice(lastIndex, index) + replacement;
      lastIndex = afterClose;
    } else {
      break;
    }
    index = str.indexOf(closeSeq, lastIndex);
  } while (index !== -1);
  return result + str.slice(lastIndex);
}

function hexToRgb(hex) {
  const digits = hex.length === 4 ? hex[1] + hex[1] + hex[2] + hex[2] + hex[3] + hex[3] : hex.slice(1);
  return [0, 2, 4].map(start => Number.parseInt(digits.slice(start, start + 2), 16));
}

// node's styleText. With validateStream, node colors the text only for a stream that shows
// colors, which jsn cannot tell yet, so it gives the text as it is, as node does when the output
// is not a terminal.
export function styleText(format, text, options) {
  const validateStream = options?.validateStream ?? true;
  validateString(text, "text");
  if (options !== undefined) {
    validateObject(options, "options");
  }
  validateBoolean(validateStream, "options.validateStream");
  const skipColorize = validateStream;

  const formatArray = Array.isArray(format) ? format : [format];
  const colors = inspect.colors;
  let openCodes = "";
  let closeCodes = "";
  let processedText = text;

  for (const key of formatArray) {
    if (key === "none") continue;
    if (typeof key === "string" && key[0] === "#") {
      if (!hexColorRegExp.test(key)) {
        throw new ERR_INVALID_ARG_VALUE("format", key, "must be a valid hex color (#RGB or #RRGGBB)");
      }
      if (skipColorize) continue;
      const [r, g, b] = hexToRgb(key);
      const hexOpenSeq = kEscape + `38;2;${r};${g};${b}` + kEscapeEnd;
      openCodes += hexOpenSeq;
      closeCodes = kHexCloseSeq + closeCodes;
      processedText = replaceCloseCode(processedText, kHexCloseSeq, hexOpenSeq, false);
      continue;
    }
    const codes = colors[key];
    if (!codes) {
      validateOneOf(key, "format", Object.getOwnPropertyNames(inspect.colors));
    }
    const { openSeq, closeSeq, keepClose } = codesToStyle(codes);
    openCodes += openSeq;
    closeCodes = closeSeq + closeCodes;
    processedText = replaceCloseCode(processedText, closeSeq, openSeq, keepClose);
  }

  if (skipColorize) return text;
  return `${openCodes}${processedText}${closeCodes}`;
}

export function inherits(ctor, superCtor) {
  if (ctor === undefined || ctor === null) {
    throw new ERR_INVALID_ARG_TYPE("ctor", "Function", ctor);
  }
  if (superCtor === undefined || superCtor === null) {
    throw new ERR_INVALID_ARG_TYPE("superCtor", "Function", superCtor);
  }
  if (superCtor.prototype === undefined) {
    throw new ERR_INVALID_ARG_TYPE("superCtor.prototype", "Object", superCtor.prototype);
  }
  Object.defineProperty(ctor, "super_", {
    value: superCtor,
    writable: true,
    configurable: true,
  });
  Object.setPrototypeOf(ctor.prototype, superCtor.prototype);
}

const callbackifyOnRejected = (reason, cb) => {
  if (!reason) {
    const error = new ERR_FALSY_VALUE_REJECTION();
    error.reason = reason;
    reason = error;
  }
  return cb(reason);
};

export function callbackify(original) {
  validateFunction(original, "original");

  function callbackified(...args) {
    const maybeCb = args.pop();
    validateFunction(maybeCb, "last argument");
    const cb = maybeCb.bind(this);
    // node calls the callback on process.nextTick; jsn has no process yet, so it is a microtask.
    Reflect.apply(original, this, args)
      .then(ret => queueMicrotask(() => cb(null, ret)),
        rej => queueMicrotask(() => callbackifyOnRejected(rej, cb)));
  }

  const descriptors = Object.getOwnPropertyDescriptors(original);
  if (typeof descriptors.length.value === "number") {
    descriptors.length.value++;
  }
  if (typeof descriptors.name.value === "string") {
    descriptors.name.value += "Callbackified";
  }
  for (const descriptor of Object.values(descriptors)) {
    Object.setPrototypeOf(descriptor, null);
  }
  Object.defineProperties(callbackified, descriptors);
  return callbackified;
}

export function promisify(original) {
  validateFunction(original, "original");

  if (original[kCustomPromisifiedSymbol]) {
    const fn = original[kCustomPromisifiedSymbol];
    validateFunction(fn, "util.promisify.custom");
    return Object.defineProperty(fn, kCustomPromisifiedSymbol, {
      value: fn, enumerable: false, writable: false, configurable: true,
    });
  }

  const argumentNames = original[kCustomPromisifyArgsSymbol];

  function fn(...args) {
    return new Promise((resolve, reject) => {
      args.push((err, ...values) => {
        if (err) {
          return reject(err);
        }
        if (argumentNames !== undefined && values.length > 1) {
          const obj = {};
          for (let i = 0; i < argumentNames.length; i++) {
            obj[argumentNames[i]] = values[i];
          }
          resolve(obj);
        } else {
          resolve(values[0]);
        }
      });
      if (types.isPromise(Reflect.apply(original, this, args))) {
        emitWarning("Calling promisify on a function that returns a Promise is likely a mistake.",
          "DeprecationWarning", "DEP0174");
      }
    });
  }

  Object.setPrototypeOf(fn, Object.getPrototypeOf(original));
  Object.defineProperty(fn, kCustomPromisifiedSymbol, {
    value: fn, enumerable: false, writable: false, configurable: true,
  });
  const descriptors = Object.getOwnPropertyDescriptors(original);
  for (const descriptor of Object.values(descriptors)) {
    Object.setPrototypeOf(descriptor, null);
  }
  return Object.defineProperties(fn, descriptors);
}

promisify.custom = kCustomPromisifiedSymbol;

// Codes of the deprecations already warned about, as each warns once.
const codesWarned = new Set();

export function deprecate(fn, msg, code, { modifyPrototype = true } = {}) {
  if (code !== undefined) {
    validateString(code, "code");
  }
  let warned = false;
  function deprecated(...args) {
    if (!warned) {
      warned = true;
      if (code !== undefined) {
        if (!codesWarned.has(code)) {
          codesWarned.add(code);
          emitWarning(msg, "DeprecationWarning", code);
        }
      } else {
        emitWarning(msg, "DeprecationWarning");
      }
    }
    if (new.target) {
      return Reflect.construct(fn, args, new.target);
    }
    return Reflect.apply(fn, this, args);
  }
  if (modifyPrototype) {
    Object.setPrototypeOf(deprecated, fn);
    if (fn.prototype) {
      deprecated.prototype = fn.prototype;
    }
    Object.defineProperty(deprecated, "length", {
      ...Object.getOwnPropertyDescriptor(fn, "length"),
    });
  }
  return deprecated;
}

// node's debuglog logs when the NODE_DEBUG environment variable names its section; jsn cannot
// read the environment yet, so its logger is never enabled.
export function debuglog(set, cb) {
  function logger(...args) {}
  Object.defineProperty(logger, "enabled", {
    get() {
      return false;
    },
    configurable: true,
    enumerable: true,
  });
  return logger;
}

export const debug = debuglog;

export function isDeepStrictEqual(a, b, skipPrototype) {
  return deepStrictEqual(a, b, skipPrototype);
}

export function isPartialDeepStrictEqual(a, b) {
  return isPartialStrictEqual(a, b);
}

export function markPromiseAsHandled(promise) {
  if (!types.isPromise(promise)) {
    throw new ERR_INVALID_ARG_TYPE("promise", "Promise", promise);
  }
  promise.then(undefined, () => {});
}

// node's aborted, from lib/internal/abort_controller.js: a promise that settles once `signal`
// aborts.
export async function aborted(signal, resource) {
  if (signal === undefined) {
    throw new ERR_INVALID_ARG_TYPE("signal", "AbortSignal", signal);
  }
  validateAbortSignal(signal, "signal");
  validateObject(resource, "resource", kValidateObjectAllowArray | 4);
  if (signal.aborted) {
    return;
  }
  const { promise, resolve } = Promise.withResolvers();
  signal.addEventListener("abort", resolve, { once: true });
  return promise;
}

// node marks these for transfer to a worker; jsn has no workers, so they are the ordinary ones.
export function transferableAbortSignal(signal) {
  if (signal?.constructor !== AbortSignal && !(signal instanceof AbortSignal)) {
    throw new ERR_INVALID_ARG_TYPE("signal", "AbortSignal", signal);
  }
  return signal;
}

export function transferableAbortController() {
  return new AbortController();
}

const { TextEncoder, TextDecoder } = globalThis;

export {
  types, debounce, throttle, MIMEType, MIMEParams, parseArgs, diff, TextEncoder, TextDecoder,
};

export default {
  callbackify,
  debug,
  debuglog,
  deprecate,
  format,
  styleText,
  formatWithOptions,
  inherits,
  inspect,
  isDeepStrictEqual,
  isPartialDeepStrictEqual,
  markPromiseAsHandled,
  promisify,
  stripVTControlCharacters,
  transferableAbortSignal,
  transferableAbortController,
  aborted,
  types,
  parseArgs,
  TextDecoder,
  TextEncoder,
  MIMEType,
  MIMEParams,
  diff,
  debounce,
  throttle,
};

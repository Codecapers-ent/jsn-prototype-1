//
// node:internal/globals/process: the process global, and node:process's default export. It is an
// EventEmitter, as node's is, with the process's facts (platform, arch, pid, version), its
// clocks, its memory use, the standard output and error streams, exit and exitCode with the
// 'beforeExit' and 'exit' events, nextTick and emitWarning. The runtime runs the tick queue and
// the two events through the hooks this module gives it with setProcessHooks, from the natives in
// src/runtime/builtins/node-process.zig. docs/node-modules.md explains the process global.
//

import { EventEmitter } from "node:events";
import {
  ERR_INVALID_ARG_TYPE,
  ERR_OUT_OF_RANGE,
  validateFunction,
  validateInteger,
  validateString,
} from "node:internal/errors";
import { writeWarning } from "node:internal/warnings";

const native = import.meta.jsn;

// The version of node whose behaviour jsn follows.
const nodeVersion = "26.15.0";

const process = Object.create(EventEmitter.prototype);
EventEmitter.call(process);
Object.defineProperty(process, Symbol.toStringTag, { value: "process", writable: false, enumerable: false, configurable: true });

let exitCode;
let exiting = false;

function define(name, value) {
  Object.defineProperty(process, name, { value, writable: true, enumerable: true, configurable: true });
}

define("title", "node");
define("version", `v${nodeVersion}`);
define("versions", Object.freeze({ __proto__: null, node: nodeVersion }));
define("arch", native.arch);
define("platform", native.platform);
define("release", Object.freeze({ __proto__: null, name: "node" }));
define("execArgv", []);
define("features", Object.freeze({
  __proto__: null,
  inspector: false,
  ipv6: true,
  tls_alpn: false,
  tls_sni: false,
  tls_ocsp: false,
  tls: false,
  cached_builtins: true,
  require_module: true,
  typescript: false,
}));
define("pid", native.pid());

// node's validation of an exit code: undefined, null, an integer or a string of one.
function validateExitCode(code) {
  if (code === undefined || code === null) return;
  if (typeof code === "string" && code !== "" && Number.isInteger(+code)) return;
  validateInteger(code, "code");
}

Object.defineProperty(process, "exitCode", {
  get() {
    return exitCode;
  },
  set(code) {
    validateExitCode(code);
    exitCode = code;
  },
  enumerable: true,
  configurable: false,
});

// The code the program ends with: process.exitCode as a number, or `fallback`.
function finalCode(fallback) {
  return exitCode === undefined || exitCode === null ? fallback : +exitCode | 0;
}

define("cwd", function cwd() {
  return native.cwd();
});

define("exit", function exit(code) {
  validateExitCode(code);
  if (code !== undefined) exitCode = code;
  if (!exiting) {
    exiting = true;
    process.emit("exit", finalCode(0));
  }
  native.exit(finalCode(0));
});

function hrtime(time) {
  const [seconds, nanoseconds] = native.hrtime();
  if (time === undefined) return [seconds, nanoseconds];
  if (!Array.isArray(time)) throw new ERR_INVALID_ARG_TYPE("time", "Array", time);
  if (time.length !== 2) throw new ERR_OUT_OF_RANGE("time", 2, time.length);
  let sec = seconds - time[0];
  let nsec = nanoseconds - time[1];
  if (nsec < 0) {
    sec -= 1;
    nsec += 1e9;
  }
  return [sec, nsec];
}
hrtime.bigint = function bigint() {
  const [seconds, nanoseconds] = native.hrtime();
  return BigInt(seconds) * 1000000000n + BigInt(nanoseconds);
};
define("hrtime", hrtime);

define("uptime", function uptime() {
  return native.uptime();
});

function memoryUsage() {
  const [rss, heapTotal, heapUsed] = native.memoryUsage();
  return { rss, heapTotal, heapUsed, external: 0, arrayBuffers: 0 };
}
memoryUsage.rss = function rss() {
  return native.memoryUsage()[0];
};
define("memoryUsage", memoryUsage);

// The tick queue: process.nextTick's callbacks, which the runtime runs through the tick hook
// before the microtasks, after the entry module and after every timer and immediate.
const tickQueue = [];

define("nextTick", function nextTick(callback, ...args) {
  validateFunction(callback, "callback");
  if (exiting) return;
  tickQueue.push({ callback, args });
});

function runTicks() {
  if (tickQueue.length === 0) return false;
  while (tickQueue.length > 0) {
    const { callback, args } = tickQueue.shift();
    Reflect.apply(callback, undefined, args);
  }
  return true;
}

function emitBeforeExit() {
  process.emit("beforeExit", finalCode(0));
}

function emitExit(status) {
  if (status !== 0) exitCode = status;
  exiting = true;
  process.emit("exit", finalCode(status));
  return finalCode(status);
}

native.setProcessHooks(runTicks, emitBeforeExit, emitExit, consoleWriteFailed);

// node's process.emitWarning: makes the warning an Error and emits it as 'warning' on the next
// tick. node's own 'warning' listener, which a program can remove, writes it on standard error.
define("emitWarning", function emitWarning(warning, type, code, ctor) {
  let detail;
  if (type !== null && typeof type === "object" && !Array.isArray(type)) {
    ctor = type.ctor;
    code = type.code;
    if (typeof type.detail === "string") detail = type.detail;
    type = type.type || "Warning";
  } else if (typeof type === "function") {
    ctor = type;
    code = undefined;
    type = "Warning";
  }
  if (type !== undefined) validateString(type, "type");
  if (typeof code === "function") {
    ctor = code;
    code = undefined;
  } else if (code !== undefined) {
    validateString(code, "code");
  }
  if (typeof warning === "string") {
    warning = new Error(warning);
    warning.name = String(type || "Warning");
    if (code !== undefined) warning.code = code;
    if (detail !== undefined) warning.detail = detail;
  } else if (!(warning instanceof Error)) {
    throw new ERR_INVALID_ARG_TYPE("warning", ["Error", "string"], warning);
  }
  process.nextTick(() => process.emit("warning", warning));
});

process.on("warning", writeWarning);

// The standard output and error streams: EventEmitters with node's write, which takes a string
// in an encoding or a Buffer and calls its callback on the next tick. A write that fails passes
// the error to its callback, and the writes that fail in one turn of the program emit one 'error'
// event after their callbacks; with nothing listening, the program ends as node's does.
function noop() {}

function makeStream(fd) {
  const stream = Object.create(EventEmitter.prototype);
  EventEmitter.call(stream);
  let failed = null;
  let errorEmitted = false;

  function writeError() {
    const error = new Error("ENOSPC: no space left on device, write");
    error.errno = -28;
    error.syscall = "write";
    error.code = "ENOSPC";
    return error;
  }

  // Records a failed write, with its callback, and queues the turn that reports the failures.
  function fail(callback) {
    if (failed === null) {
      failed = { error: writeError(), callbacks: [] };
      process.nextTick(reportFailure);
    }
    if (typeof callback === "function") failed.callbacks.push(callback);
  }

  // Writes that fail before the error is emitted, also from its callbacks, join it.
  function reportFailure() {
    const { error, callbacks } = failed;
    for (let i = 0; i < callbacks.length; i++) callbacks[i](error);
    failed = null;
    errorEmitted = true;
    if (stream.listenerCount("error") === 0) {
      native.reportWriteError();
      native.exit(emitExit(1));
    }
    stream.emit("error", error);
  }

  // A failed console.log: node's console listens with a no-op for the first error only.
  stream[kConsoleWriteFailed] = function consoleWriteFailed() {
    if (stream.listenerCount("error") === 0 && !errorEmitted) stream.once("error", noop);
    fail(undefined);
  };

  stream.fd = fd;
  stream.writable = true;
  stream.write = function write(chunk, encoding, callback) {
    if (typeof encoding === "function") {
      callback = encoding;
      encoding = undefined;
    }
    if (typeof chunk === "string") {
      if (encoding !== undefined && encoding !== "utf8" && encoding !== "utf-8" && typeof Buffer === "function") {
        chunk = Buffer.from(chunk, encoding);
      }
    } else if (!ArrayBuffer.isView(chunk)) {
      throw new ERR_INVALID_ARG_TYPE("chunk", ["string", "Buffer", "TypedArray", "DataView"], chunk);
    }
    if (native.writeStream(fd, chunk)) {
      if (typeof callback === "function") process.nextTick(callback, null);
    } else {
      fail(callback);
    }
    return true;
  };
  stream.end = function end(chunk, encoding, callback) {
    if (typeof chunk === "function") {
      callback = chunk;
      chunk = undefined;
    }
    if (chunk !== undefined && chunk !== null) stream.write(chunk, encoding);
    if (typeof callback === "function") process.nextTick(callback);
    return stream;
  };
  return stream;
}

const kConsoleWriteFailed = Symbol("kConsoleWriteFailed");

define("stdout", makeStream(1));
define("stderr", makeStream(2));

function consoleWriteFailed() {
  process.stdout[kConsoleWriteFailed]();
}

Object.defineProperty(globalThis, "process", { value: process, writable: true, enumerable: false, configurable: true });

export default process;

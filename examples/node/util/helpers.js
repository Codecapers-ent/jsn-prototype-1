// The smaller helpers of node:util: inherits, debounce, throttle, aborted, debuglog,
// convertProcessSignalToExitCode, the system error functions, getCallSites,
// setTraceSigInt and the text encoders it shares with the globals.
import util from "node:util";

function Animal() {}
Animal.prototype.speak = () => "...";
function Dog() {}
util.inherits(Dog, Animal);
console.log(Object.getPrototypeOf(Dog.prototype) === Animal.prototype, Dog.super_ === Animal, new Dog().speak());
try {
  util.inherits(Dog, null);
} catch (error) {
  console.log(error.code, error.message);
}

const debounced = util.debounce((value) => console.log("debounced", value), 5);
debounced(1);
debounced(2);
debounced(3);
await new Promise((resolve) => setTimeout(resolve, 40));

const throttled = util.throttle((value) => {
  console.log("throttled", value);
  return value * 10;
}, 2, 20);
console.log(await Promise.all([throttled(1), throttled(2), throttled(3), throttled(4)]));

const controller = new AbortController();
const resource = {};
const whenAborted = util.aborted(controller.signal, resource);
controller.abort();
await whenAborted;
console.log("aborted");

const log = util.debuglog("example");
log("never shown unless NODE_DEBUG names it");
console.log(typeof log, log.enabled);
console.log(util.TextEncoder === TextEncoder, util.TextDecoder === TextDecoder, util.styleText("red", "plain", { validateStream: false }) === "\u001b[31mplain\u001b[39m");

console.log(util.convertProcessSignalToExitCode("SIGINT"), util.convertProcessSignalToExitCode("SIGTERM"));
try {
  util.convertProcessSignalToExitCode("SIGNOTASIGNAL");
} catch (error) {
  console.log(error.code, error.message);
}

const errorMap = util.getSystemErrorMap();
const [noEntryCode] = [...errorMap].find(([, [name]]) => name === "ENOENT");
console.log(errorMap.size, errorMap === util.getSystemErrorMap(), errorMap.get(noEntryCode));
console.log(util.getSystemErrorName(noEntryCode), util.getSystemErrorMessage(noEntryCode));
console.log(util.getSystemErrorName(-4095), util.getSystemErrorMessage(-4095), util.getSystemErrorName(-1234), util.getSystemErrorMessage(-1234));
for (const value of [0, -1.5, "x"]) {
  try {
    util.getSystemErrorName(value);
  } catch (error) {
    console.log(error.code, error.message);
  }
}

const errnoError = util._errnoException(noEntryCode, "open", "/tmp/x");
console.log(errnoError.message, errnoError.errno, errnoError.code, errnoError.syscall, Object.keys(errnoError));
const hostPortError = util._exceptionWithHostPort(noEntryCode, "connect", "127.0.0.1", 1234, "10.0.0.1");
console.log(hostPortError.message, hostPortError.address, hostPortError.port, Object.keys(hostPortError));
console.log(util._exceptionWithHostPort(noEntryCode, "connect", "127.0.0.1", 0).message);
try {
  util._exceptionWithHostPort(null, "connect", "127.0.0.1", 80);
} catch (error) {
  console.log(error.name, error.message);
}

console.log(typeof util.getCallSites, Array.isArray(util.getCallSites(1)), Array.isArray(util.getCallSites({ sourceMap: true })));
for (const value of [0, 201, 1.5, "1"]) {
  try {
    util.getCallSites(value);
  } catch (error) {
    console.log(error.code, error.message);
  }
}
try {
  util.getCallSites(1, { sourceMap: "x" });
} catch (error) {
  console.log(error.code, error.message);
}
console.log(typeof util.setTraceSigInt, util.setTraceSigInt(true), util.setTraceSigInt(false));

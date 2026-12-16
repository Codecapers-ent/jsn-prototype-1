// DOMException: its name, message and code, read through getters, the legacy code constants,
// the cause option, how it converts to a string and the error for a getter on another object.

const error = new DOMException("boom", "AbortError");
console.log(error.name, error.message, error.code, error instanceof Error, Object.keys(error), String(error));
console.log(error.stack.split("\n")[0]);
const empty = new DOMException();
console.log(empty.name, JSON.stringify(empty.message), empty.code, DOMException.ABORT_ERR, empty.TIMEOUT_ERR);
const caused = new DOMException("m", { name: "DataCloneError", cause: 5 });
console.log(caused.name, caused.code, caused.cause, Object.prototype.toString.call(empty));
console.log(new DOMException("x", "SomethingElse").code, DOMException.DATA_CLONE_ERR);
try {
  DOMException.prototype.name;
} catch (thrown) {
  console.log(thrown.name, thrown.code, thrown.message);
}
console.log(Object.keys(DOMException.prototype).length);

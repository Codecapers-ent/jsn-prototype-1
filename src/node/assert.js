//
// node:assert, node's assertion functions. This increment gives AssertionError and fail, which
// the other assertion functions throw through; calling assert itself and the other methods,
// such as equal and deepStrictEqual, are not here yet, as docs/scope.md lists. The code follows
// node's lib/assert.js and lib/internal/assert/assertion_error.js from v26.15.0, with node's
// require lines turned into imports. docs/node-modules.md explains how built-in modules work.
//

// Copyright Joyent, Inc. and other Node contributors.
//
// Permission is hereby granted, free of charge, to any person obtaining a
// copy of this software and associated documentation files (the
// "Software"), to deal in the Software without restriction, including
// without limitation the rights to use, copy, modify, merge, publish,
// distribute, sublicense, and/or sell copies of the Software, and to permit
// persons to whom the Software is furnished to do so, subject to the
// following conditions:
//
// The above copyright notice and this permission notice shall be included
// in all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
// OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
// MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN
// NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM,
// DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
// OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE
// USE OR OTHER DEALINGS IN THE SOFTWARE.

import { validateObject } from "node:internal/errors";
import { myersDiff, printMyersDiff } from "node:internal/assert/myers_diff";

const native = import.meta.jsn;

// A value as node's assertion messages write it: every level of it, without calling a custom
// inspect method the value carries. jsn's inspect reads only the depth and customInspect
// options so far, so an object is written in jsn's compact form and in key order, where node
// writes it over several lines with its keys sorted, as docs/node-modules.md explains.
function inspectValue(value) {
  return native.inspect(value, {
    depth: null,
    customInspect: false,
  });
}

// The message an AssertionError with no message of its own carries, from the actual and
// expected values and the operator that compared them, as node writes it: a diff of the two
// values for the strict operators, the two values for the loose deep operators, and
// "<actual> <operator> <expected>" for every other operator, fail among them.
function createMessage(actual, expected, operator) {
  if (operator === "deepEqual" || operator === "notDeepEqual") {
    const not = operator === "notDeepEqual" ? "not " : "";
    return `Expected values ${not}to be loosely deep-equal:\n\n${inspectValue(actual)}\n\n` +
      `should ${not}loosely deep-equal\n\n${inspectValue(expected)}`;
  }
  if (operator === "notDeepStrictEqual") {
    return `Expected "actual" not to be strictly deep-equal to: ${inspectValue(actual)}`;
  }
  if (operator === "notStrictEqual") {
    return `Expected "actual" to be strictly unequal to: ${inspectValue(actual)}`;
  }
  const headers = {
    deepStrictEqual: "Expected values to be strictly deep-equal:",
    strictEqual: "Expected values to be strictly equal:",
    partialDeepStrictEqual: "Expected values to be partially and strictly deep-equal:",
  };
  const header = headers[operator];
  if (header === undefined) {
    return `${inspectValue(actual)} ${operator} ${inspectValue(expected)}`;
  }
  const actualText = inspectValue(actual);
  const expectedText = inspectValue(expected);
  const actualIsPrimitive = actual === null || typeof actual !== "object" &&
    typeof actual !== "function";
  const expectedIsPrimitive = expected === null || typeof expected !== "object" &&
    typeof expected !== "function";
  if (actualIsPrimitive && expectedIsPrimitive && actualText !== expectedText) {
    return `${header}\n\n${actualText} !== ${expectedText}\n`;
  }
  const diff = myersDiff(actualText.split("\n"), expectedText.split("\n"), true);
  const printed = printMyersDiff(diff, operator);
  return `${header}\n+ actual - expected\n${printed.message}\n`;
}

// The error every assertion function throws when its check fails. The options carry the actual
// and expected values, the operator that compared them, a message of the caller's own or none
// for a generated one, the diff form, and the function the stack starts below. Its code is
// ERR_ASSERTION, and generatedMessage records whether the message was generated: it is true
// when the message given is falsy, also when a falsy message such as 0 or "" is kept as it is.
export class AssertionError extends Error {
  constructor(options) {
    validateObject(options, "options");
    const message = options.message ??
      createMessage(options.actual, options.expected, options.operator);
    // A Symbol message becomes its text, as node's Error constructor gives it; jsn's Error
    // constructor throws for a Symbol, as the language's conversion to a string does.
    super(typeof message === "symbol" ? String(message) : message);
    this.generatedMessage = !options.message;
    this.code = "ERR_ASSERTION";
    this.actual = options.actual;
    this.expected = options.expected;
    this.operator = options.operator;
    this.diff = options.diff === undefined ? "simple" : options.diff;
    Object.defineProperty(this, "name", {
      value: "AssertionError",
      writable: true,
      enumerable: false,
      configurable: true,
    });
    if (typeof options.stackStartFn === "function") {
      Error.captureStackTrace(this, options.stackStartFn);
    }
  }

  // The error as one line, "AssertionError [ERR_ASSERTION]: <message>", as node's is.
  toString() {
    return `${this.name} [${this.code}]: ${this.message}`;
  }
}

// Throws an AssertionError with the given message, or "Failed" with no message, and with the
// operator "fail" and no actual or expected value. An Error given as the message is thrown as
// it is. Arguments after the message are ignored, as node ignores them.
export function fail(message) {
  if (message instanceof Error) {
    throw message;
  }
  const error = new AssertionError({
    message,
    operator: "fail",
    stackStartFn: fail,
  });
  if (message === undefined) {
    error.message = "Failed";
    error.generatedMessage = true;
  }
  throw error;
}

// The assert function itself, which node gives as an alias of assert.ok. That check is not in
// jsn yet, so calling this throws an Error that names the missing piece, rather than passing a
// check it did not run. AssertionError and fail hang off it, as they hang off node's assert.
function assert(...args) {
  throw new Error("assert() is not implemented in jsn yet");
}

assert.AssertionError = AssertionError;
assert.fail = fail;

export default assert;

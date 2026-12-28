//
// V8's stack trace API in an ES module: Error.prepareStackTrace receives an error and the call
// sites of the frames that were running when it was made, and the stack is what it returns.
// Error.captureStackTrace(target, fn) leaves out the frames above the call of fn. Only the frames
// of this file are printed, with its URL shortened, so the output is the same wherever it runs.
//

const here = import.meta.url

function describe(site) {
  return [
    site.getFunctionName(),
    site.getLineNumber(),
    site.getColumnNumber(),
    site.isToplevel(),
    site.isConstructor(),
    site.getTypeName(),
    site.getMethodName(),
    String(site).replace(here, "<here>"),
  ].join(" ")
}

Error.prepareStackTrace = (error, sites) =>
  [`${error.message} ${Array.isArray(sites)}`]
    .concat(sites.filter((site) => site.getFileName() === here).map(describe))
    .join("\n")

function inner() {
  return new Error("inner").stack
}
function outer() {
  return inner()
}
console.log(outer())

class Point {
  constructor() {
    this.made = new Error("constructor").stack
  }
  where() {
    return new Error("method").stack
  }
}
const point = new Point()
console.log(point.made)
console.log(point.where())

const holder = {}
function capture() {
  Error.captureStackTrace(holder, capture)
  return holder.stack
}
function callsCapture() {
  return capture()
}
console.log(callsCapture())

const early = new Error("made before")
Error.prepareStackTrace = (error, sites) => sites.filter((site) => site.getFileName() === here).length
console.log(early.stack)
Error.prepareStackTrace = undefined
console.log(new Error("made after").stack.split("\n")[0])

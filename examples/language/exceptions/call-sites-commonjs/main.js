//
// V8's call sites in a CommonJS module: a method's call site names the property that holds it,
// and a plain function called from the module is top level. Only the frames of this file's
// functions are printed, with its path shortened: the module's own frame is left out, as jsn runs
// a module's code with undefined as `this` where node, which deprecates it (DEP0092), passes
// module.exports.
//

Error.prepareStackTrace = (error, sites) =>
  sites
    .filter((site) => site.getFileName() === __filename && site.getFunctionName() !== null)
    .map((site) => [
      site.getFunctionName(),
      site.getLineNumber(),
      site.getColumnNumber(),
      site.isToplevel(),
      site.getTypeName(),
      site.getMethodName(),
      String(site).replace(__filename, "<here>"),
    ].join(" "))
    .join("\n")

const tools = {
  find() {
    return new Error("find").stack
  },
}
console.log(new Error("top").stack)
console.log(tools.find())
function loose() {
  return new Error("loose").stack
}
console.log(loose())

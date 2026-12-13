//
// The other console methods: info and debug write to standard output like log, error, warn, trace
// and failed asserts write to standard error, group indents, count counts calls per label, and dir
// inspects any value.
//

console.info("info goes to standard output")
console.debug("debug goes to standard output")
console.error("error goes to standard error")
console.warn("warn goes to standard error")
console.assert(true, "a passing assert prints nothing")
console.assert(false, "a failing assert goes to standard error")
console.group("Group title")
console.log("indented once")
console.group()
console.log({
  multi: "line",
  object: ["with", "an", "array", "that", "is", "long", "enough", "to", "wrap", "here"],
})
console.groupEnd()
console.log("back to one level")
console.groupEnd()
console.groupEnd()
console.log("not indented")
console.count()
console.count()
console.count("label")
console.countReset()
console.count()
console.dir("a string from dir")
console.dir({ dir: { depth: { two: { three: 1 } } } })
console.log(typeof console.log, typeof console.table)

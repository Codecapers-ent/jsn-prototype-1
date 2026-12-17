//
// The console methods beyond log: counts, groups, tables, asserts, dir and the
// inspector methods the global console holds.
//

console.count("calls")
console.count("calls")
console.countReset("calls")
console.count("calls")
console.group("group")
console.log("indented")
console.groupEnd()
console.table([{ a: 1, b: "x" }, { a: 2, b: "y" }])
console.table({ first: { a: 1 }, second: { a: 2 } }, ["a"])
console.assert(1 === 2, "assertion message")
console.assert(true, "a passing assert prints nothing")
console.dir({ nested: { deeper: { deepest: {} } } }, { depth: 0 })
console.dir("a string from dir")
console.info("info goes to standard output")
console.debug("debug goes to standard output")
console.warn("warn goes to standard error")
console.error("error goes to standard error")
console.dirxml({ xml: true })
console.clear()
console.profile("profile")
console.profileEnd("profile")
console.timeStamp("stamp")
console.log(typeof console.profile, typeof console.timeStamp, typeof console.context)
const task = console.createTask("job")
console.log(task.run(() => "task ran"))
try {
  console.createTask("")
} catch (error) {
  console.log(error.constructor.name, error.message)
}

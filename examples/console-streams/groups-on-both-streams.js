//
// console.group indents the lines of every console method, so error and warn lines on standard
// error get the same indent as log lines on standard output. groupCollapsed indents like group,
// and groupEnd at the top level does nothing.
//

console.log("top level")
console.group("outer group")
console.error("error inside the outer group")
console.log("log inside the outer group")
console.group()
console.warn("warn two levels deep")
console.info("info two levels deep")
console.error("an error with\nseveral lines\nindents each one")
console.groupEnd()
console.groupCollapsed("collapsed group")
console.assert(false, "a failed assert inside the collapsed group")
console.debug("debug inside the collapsed group")
console.groupEnd()
console.groupEnd()
console.groupEnd()
console.warn("warn back at the top level")
console.log("log back at the top level")

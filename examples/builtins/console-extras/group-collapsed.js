//
// console.groupCollapsed indents the lines after it the same way console.group does, and
// console.groupEnd removes one level for either. Groups of both kinds nest.
//

console.groupCollapsed("Collapsed title")
console.log("indented once")
console.groupCollapsed()
console.log("indented twice")
console.group("Plain group inside")
console.log("indented three times")
console.groupEnd()
console.groupEnd()
console.log({ object: "indented once", list: [1, 2, 3] })
console.groupEnd()
console.log("not indented")
console.groupCollapsed("Title", "with", 2, "more values")
console.info("info is indented too")
console.groupEnd()
console.groupEnd()
console.log("an extra groupEnd does nothing")

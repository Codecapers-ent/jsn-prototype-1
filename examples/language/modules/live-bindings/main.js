// Imports a let binding and watches it change when the exporting module changes it.
import { count, lastAction, increment, reset, hoistedLater } from "./counter.js"
import * as counter from "./counter.js"
import { readCount } from "./reader.js"

console.log(count, lastAction)
increment()
increment()
console.log(count, lastAction, counter.count, readCount())
reset()
console.log(count, lastAction, readCount())
const snapshot = count
increment()
console.log("a copy keeps its value:", snapshot, "the binding moves on:", count)
console.log(hoistedLater)

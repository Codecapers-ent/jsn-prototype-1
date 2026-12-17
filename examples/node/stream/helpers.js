// Iterator helpers and stream consumers.

import { Readable } from "node:stream"
import { json, text } from "node:stream/consumers"

const doubled = Readable.from([1, 2, 3, 4]).map((value) => value * 2)
console.log("mapped", await doubled.toArray())

const evens = Readable.from([1, 2, 3, 4]).filter((value) => value % 2 === 0)
console.log("filtered", await evens.toArray())

console.log("taken", await Readable.from([1, 2, 3]).take(2).toArray())
console.log("sum", await Readable.from([1, 2, 3]).reduce((total, value) => total + value, 0))
console.log("every", await Readable.from([2, 4]).every((value) => value % 2 === 0))
console.log("text", await text(Readable.from(["he", "llo"])))
console.log("json", (await json(Readable.from(['{"a":', "1}"]))).a)

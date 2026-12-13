//
// flat, flatMap, concat and join: flat removes nesting to a depth, flatMap maps then flattens one
// level, concat spreads arrays and objects marked with Symbol.isConcatSpreadable, and join turns
// null and undefined into empty strings.
//

const nested = [1, [2, [3, [4, [5]]]], , 6]
console.log(JSON.stringify(nested.flat()))
console.log(JSON.stringify(nested.flat(2)))
console.log(JSON.stringify(nested.flat(Infinity)))
console.log(JSON.stringify(nested.flat(0)))

console.log(JSON.stringify(["one two", "three"].flatMap((text) => text.split(" "))))
console.log(JSON.stringify([1, 2, 3].flatMap((value) => (value === 2 ? [] : [value, [value]]))))

console.log(JSON.stringify([1].concat(2, [3, 4], [[5]])))
const spreadable = { length: 2, 0: "x", 1: "y", [Symbol.isConcatSpreadable]: true }
console.log(JSON.stringify([0].concat(spreadable)))
const notSpread = [7, 8]
notSpread[Symbol.isConcatSpreadable] = false
console.log([0].concat(notSpread).length)

console.log([1, null, 2, undefined, 3].join("-"))
console.log(
  [[1, 2], [3]].join(";"),
  [].join(),
  [1, 2].join(undefined),
  ["a"].join("long separator"),
)
console.log(String([1, [2, [3]]]), [1, 2].toString())

const cyclic = [1, 2]
cyclic.push(cyclic)
console.log(cyclic.join(","))

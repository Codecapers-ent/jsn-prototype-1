// let, const, destructuring with types and default values
//
// Variable Declaration: annotations on destructuring patterns are erased.

const { a, b = 1001 }: { a: string; b?: number } = { a: "baz" }
const [first, ...rest]: [number, ...number[]] = [1, 2, 3]
function keepWholeObject({ a, b = 1001 }: { a: string; b?: number }): string {
  return a + b
}
let counter: number
counter = first
for (let index: number = 0; index < 2; index++) counter += index
console.log(a, b, first, rest.length, keepWholeObject({ a: "x" }), counter)

//
// console.log with Map, Set, the weak collections, typed arrays, ArrayBuffer, DataView, promises,
// boxed primitives, dates and regular expressions.
//

console.log(
  new Map([
    ["key", "value"],
    [{ object: "key" }, [1, 2]],
  ]),
  new Map(),
)
console.log(new Set([1, "two", [3]]), new Set())
console.log(new WeakMap(), new WeakSet(), new WeakRef({}))
console.log(
  new Uint8Array([1, 2, 3]),
  new Float64Array(2),
  new BigInt64Array([1n, -1n]),
  new Int16Array(0),
)
console.log(new ArrayBuffer(4), new DataView(new ArrayBuffer(2)))
console.log(
  Promise.resolve(42),
  Promise.reject("not an error").catch(() => {}),
  new Promise(() => {}),
)
const rejected = Promise.reject("reason")
rejected.catch(() => {})
console.log(rejected)
console.log(new Number(3), new String("boxed"), new Boolean(false), Object(Symbol("s")), Object(5n))
console.log(new Date(Date.UTC(2026, 11, 13, 1, 2, 3, 4)), new Date(NaN))
console.log(/pattern/gi, new RegExp("a/b", "y"), [/in array/])
console.log({ map: new Map([[1, new Map([[2, new Map([[3, new Map()]])]])]]) })
console.log(new Set(Array.from({ length: 105 }, (_, index) => index)))
console.log(
  new Map([
    [NaN, -0],
    [undefined, null],
  ]),
)
console.log([new Map([["a", 1]]).entries(), new Set([5]).values(), [1, 2][Symbol.iterator]()])
console.log(Math, JSON, globalThis.Reflect === Reflect)

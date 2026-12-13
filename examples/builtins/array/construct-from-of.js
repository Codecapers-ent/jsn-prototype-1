//
// Array, Array.of, Array.from and Array.isArray: Array with one number makes an empty array of that
// length, Array.from reads any iterable or array-like object, with an optional map function.
//

console.log(new Array(3).length, Array(3).length, 0 in new Array(3))
console.log(JSON.stringify(new Array(1, 2)), JSON.stringify(Array("3")))
console.log(JSON.stringify(Array.of(3)), JSON.stringify(Array.of(1, 2, 3)), Array.of().length)
try {
  new Array(-1)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  new Array(1.5)
} catch (error) {
  console.log(error.constructor.name)
}

console.log(JSON.stringify(Array.from("héllo")))
console.log(JSON.stringify(Array.from("a😀b")))
console.log(JSON.stringify(Array.from(new Set([1, 1, 2]))))
console.log(JSON.stringify(Array.from(new Map([["k", "v"]]))))
console.log(JSON.stringify(Array.from({ length: 3 })))
console.log(JSON.stringify(Array.from({ length: 4 }, (_, index) => index * index)))
console.log(JSON.stringify(Array.from({ length: 2, 0: "a", 1: "b", 2: "ignored" })))
console.log(
  JSON.stringify(
    Array.from(
      [1, 2],
      function (value) {
        return value * this.factor
      },
      { factor: 3 },
    ),
  ),
)

function* countdown() {
  yield 3
  yield 2
  yield 1
}
console.log(Array.from(countdown()).join(","))

console.log(Array.isArray([]), Array.isArray(new Array()), Array.isArray({ length: 0 }))
console.log(Array.isArray(Array.prototype), Array.isArray(new Proxy([], {})), Array.isArray("[]"))

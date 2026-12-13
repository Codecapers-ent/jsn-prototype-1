//
// The built-in [Symbol.species] getters of Array, %TypedArray%, Map, Set, Promise, ArrayBuffer and
// RegExp: each is an accessor with no setter, named "get [Symbol.species]", and returns the this
// value it is called with, so a subclass sees itself.
//

const TypedArray = Object.getPrototypeOf(Int8Array)
const constructors = [
  ["Array", Array],
  ["TypedArray", TypedArray],
  ["Map", Map],
  ["Set", Set],
  ["Promise", Promise],
  ["ArrayBuffer", ArrayBuffer],
  ["RegExp", RegExp],
]

for (const [label, constructor] of constructors) {
  const descriptor = Object.getOwnPropertyDescriptor(constructor, Symbol.species)
  console.log(
    label,
    JSON.stringify(descriptor.get.name),
    descriptor.get.length,
    descriptor.set,
    descriptor.enumerable,
    descriptor.configurable,
    constructor[Symbol.species] === constructor,
  )
}

const getters = constructors.map(
  ([, constructor]) => Object.getOwnPropertyDescriptor(constructor, Symbol.species).get,
)
const marker = {}
console.log(getters.every((getter) => getter.call(marker) === marker))
console.log(getters[0].call(42), getters[0].call("text"), getters[0].call(undefined))

class List extends Array {}
class Bytes extends Uint8Array {}
console.log(List[Symbol.species] === List, Bytes[Symbol.species] === Bytes)
console.log(Int8Array[Symbol.species] === Int8Array, Float64Array[Symbol.species] === Float64Array)
console.log(List.from([1, 2, 3]).map((n) => n * 2) instanceof List)
console.log(Bytes.of(1, 2, 3).filter((n) => n > 1) instanceof Bytes)

//
// The constructors that have no global name, reached through Object.getPrototypeOf: %TypedArray%,
// the parent of every typed array constructor, and the constructors of generator functions, async
// functions and async generator functions. Each prints its length, its name and the flags of its
// prototype property.
//

function flags(descriptor) {
  return [
    descriptor.writable ? "writable" : "read-only",
    descriptor.enumerable ? "enumerable" : "hidden",
    descriptor.configurable ? "configurable" : "fixed",
  ].join(" ")
}

function describe(label, constructor) {
  const descriptor = Object.getOwnPropertyDescriptor(constructor, "prototype")
  console.log(`${label}: name ${constructor.name}, length ${constructor.length}, ${flags(descriptor)}`)
}

const TypedArray = Object.getPrototypeOf(Int8Array)
const GeneratorFunction = Object.getPrototypeOf(function* () {}).constructor
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor
const AsyncGeneratorFunction = Object.getPrototypeOf(async function* () {}).constructor

describe("%TypedArray%", TypedArray)
describe("GeneratorFunction", GeneratorFunction)
describe("AsyncFunction", AsyncFunction)
describe("AsyncGeneratorFunction", AsyncGeneratorFunction)

console.log(Object.getPrototypeOf(Float64Array) === TypedArray, TypedArray.prototype === Object.getPrototypeOf(Int8Array.prototype))
console.log(Object.getPrototypeOf(GeneratorFunction) === Function, Object.getPrototypeOf(AsyncFunction) === Function)
console.log(Object.getPrototypeOf(AsyncGeneratorFunction) === Function)

try {
  new TypedArray()
} catch (error) {
  console.log(error instanceof TypeError)
}

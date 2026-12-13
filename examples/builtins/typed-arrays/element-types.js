//
// Every typed array element type, and what each does with a value it cannot hold: integer types
// wrap around, Uint8ClampedArray clamps and rounds half to even, float types round, and BigInt
// types wrap at 64 bits.
//

const inputs = [0, 1.7, -1.5, 255.5, 256, -129, 65537, 2 ** 31, NaN, Infinity]
for (const Type of [
  Int8Array,
  Uint8Array,
  Uint8ClampedArray,
  Int16Array,
  Uint16Array,
  Int32Array,
  Uint32Array,
  Float32Array,
  Float64Array,
]) {
  const array = Type.from(inputs)
  console.log(Type.name.padEnd(18) + Type.BYTES_PER_ELEMENT + " " + Array.from(array).join(","))
}
console.log(Uint8ClampedArray.from([0.5, 1.5, 2.5, 3.5, -0.5, 254.5, 300]).join(","))

const bigSigned = BigInt64Array.from([0n, -1n, 2n ** 63n, 2n ** 64n + 5n])
const bigUnsigned = BigUint64Array.from([0n, -1n, 2n ** 63n, 2n ** 64n + 5n])
console.log(bigSigned.join(","), BigInt64Array.BYTES_PER_ELEMENT)
console.log(bigUnsigned.join(","), BigUint64Array.BYTES_PER_ELEMENT)
try {
  BigInt64Array.from([1])
} catch (error) {
  console.log("number into BigInt64Array: " + error.constructor.name)
}
try {
  Int32Array.from([1n])
} catch (error) {
  console.log("BigInt into Int32Array: " + error.constructor.name)
}

const float = new Float32Array([0.1, 16777217, 3.4e38, 3.5e38, 1e-46])
console.log(Array.from(float).join(","))
console.log(
  Object.getPrototypeOf(Int8Array) === Object.getPrototypeOf(Float64Array),
  Object.getPrototypeOf(Int8Array).name,
)

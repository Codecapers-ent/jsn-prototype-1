//
// A growable SharedArrayBuffer: growable and maxByteLength report the limit set at construction,
// grow only ever makes the buffer longer and keeps its bytes, and the [Symbol.species] getter
// returns the constructor it is read on.
//

const fixed = new SharedArrayBuffer(4)
console.log(fixed.growable, fixed.byteLength, fixed.maxByteLength)

const shared = new SharedArrayBuffer(4, { maxByteLength: 16 })
console.log(shared.growable, shared.byteLength, shared.maxByteLength)

const tracking = new Uint8Array(shared)
tracking.set([1, 2, 3, 4])
console.log(shared.grow(8), shared.byteLength, tracking.length, tracking.join(","))
shared.grow(8)
console.log(shared.byteLength, Object.prototype.toString.call(shared))

for (const [label, action] of [
  ["shrink", () => shared.grow(2)],
  ["past max", () => shared.grow(17)],
  ["fixed", () => fixed.grow(8)],
]) {
  try {
    action()
    console.log(label, "grew")
  } catch (error) {
    console.log(label, error.constructor.name)
  }
}
console.log(shared.byteLength)

const species = Object.getOwnPropertyDescriptor(SharedArrayBuffer, Symbol.species)
console.log(species.get.name, species.set, SharedArrayBuffer[Symbol.species] === SharedArrayBuffer)
class Pool extends SharedArrayBuffer {}
console.log(Pool[Symbol.species] === Pool, new Pool(8).slice(0, 2) instanceof Pool)

//
// ArrayBuffer: slice copies bytes, resizable buffers grow and shrink up to maxByteLength with
// length-tracking views following them, and transfer moves the bytes to a new buffer and detaches
// the old one.
//

const buffer = new ArrayBuffer(8)
new Uint8Array(buffer).set([1, 2, 3, 4, 5, 6, 7, 8])
const part = buffer.slice(2, 5)
console.log(part.byteLength, new Uint8Array(part).join(","), buffer.slice(-2).byteLength)
console.log(
  ArrayBuffer.isView(new Uint8Array(1)),
  ArrayBuffer.isView(new DataView(buffer)),
  ArrayBuffer.isView(buffer),
)
console.log(buffer.resizable, buffer.maxByteLength, buffer.detached)

const resizable = new ArrayBuffer(4, { maxByteLength: 16 })
const tracking = new Uint8Array(resizable)
const fixed = new Uint8Array(resizable, 0, 2)
console.log(resizable.resizable, resizable.maxByteLength, tracking.length, fixed.length)
resizable.resize(12)
tracking[11] = 42
console.log(resizable.byteLength, tracking.length, tracking[11], fixed.length)
resizable.resize(1)
console.log(tracking.length, fixed.length, fixed.byteLength)
try {
  resizable.resize(17)
} catch (error) {
  console.log("over maxByteLength: " + error.constructor.name)
}

const source = new ArrayBuffer(4)
new Uint8Array(source).set([9, 8, 7, 6])
const sourceView = new Uint8Array(source)
const moved = source.transfer()
console.log(
  source.detached,
  source.byteLength,
  sourceView.length,
  moved.byteLength,
  new Uint8Array(moved).join(","),
)
try {
  source.slice(0)
} catch (error) {
  console.log("detached slice: " + error.constructor.name)
}
const longer = moved.transfer(6)
console.log(longer.byteLength, new Uint8Array(longer).join(","), moved.detached)
const fixedCopy = new ArrayBuffer(2, { maxByteLength: 8 }).transferToFixedLength()
console.log(fixedCopy.resizable, fixedCopy.byteLength)
console.log(new ArrayBuffer(0).byteLength, Object.prototype.toString.call(buffer))
try {
  new ArrayBuffer(-1)
} catch (error) {
  console.log(error.constructor.name)
}

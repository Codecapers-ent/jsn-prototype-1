//
// DataView reads and writes numbers of every type at any byte offset, big-endian unless the last
// argument is true for little-endian, so the program prints the bytes each write leaves behind.
//

const buffer = new ArrayBuffer(16)
const view = new DataView(buffer)
const bytes = new Uint8Array(buffer)
const hex = (start, end) =>
  Array.from(bytes.slice(start, end), (byte) => byte.toString(16).padStart(2, "0")).join(" ")

view.setUint16(0, 0x1234)
view.setUint16(2, 0x1234, true)
console.log(
  hex(0, 4),
  view.getUint16(0),
  view.getUint16(0, true).toString(16),
  view.getInt16(2, true),
)

view.setInt32(4, -2)
console.log(hex(4, 8), view.getInt32(4), view.getUint32(4), view.getInt32(4, true))

view.setFloat64(8, Math.PI)
console.log(hex(8, 16), view.getFloat64(8))
view.setFloat64(8, Math.PI, true)
console.log(hex(8, 16), view.getFloat64(8, true))

view.setFloat32(0, 1.5)
console.log(hex(0, 4), view.getFloat32(0), view.getFloat32(0, true))

view.setBigInt64(8, -2n)
console.log(hex(8, 16), view.getBigInt64(8), view.getBigUint64(8))
view.setBigUint64(8, 0x0102030405060708n, true)
console.log(hex(8, 16), view.getBigUint64(8, true).toString(16), view.getBigUint64(8).toString(16))

view.setInt8(0, -1)
view.setUint8(1, 300)
console.log(view.getInt8(0), view.getUint8(0), view.getUint8(1))

const window = new DataView(buffer, 4, 8)
console.log(window.byteOffset, window.byteLength, window.getUint8(0) === bytes[4])
for (const action of [
  () => view.getUint32(14),
  () => window.getUint8(8),
  () => new DataView(buffer, 17),
  () => view.setUint8(-1, 0),
]) {
  try {
    action()
  } catch (error) {
    console.log(error.constructor.name)
  }
}
console.log(
  new Uint32Array(new Uint8Array([1, 0, 0, 0]).buffer)[0] === 1
    ? "little-endian platform"
    : "big-endian platform",
)

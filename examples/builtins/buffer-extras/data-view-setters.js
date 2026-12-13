//
// DataView setInt16 and setUint32 in both byte orders: each write is shown as the bytes it leaves
// behind and read back with the matching getter in each order. Values out of range wrap.
//

const buffer = new ArrayBuffer(12)
const view = new DataView(buffer)
const bytes = new Uint8Array(buffer)
const hex = (start, end) =>
  Array.from(bytes.slice(start, end), (byte) => byte.toString(16).padStart(2, "0")).join(" ")

view.setInt16(0, -2)
view.setInt16(2, -2, true)
console.log(hex(0, 4), view.getInt16(0), view.getInt16(2, true), view.getInt16(0, true))

view.setInt16(0, 0x12345)
console.log(hex(0, 2), view.getInt16(0), view.getUint16(0).toString(16))

view.setUint32(4, 0xdeadbeef)
view.setUint32(8, 0xdeadbeef, true)
console.log(hex(4, 12))
console.log(view.getUint32(4).toString(16), view.getUint32(8, true).toString(16))
console.log(view.getUint32(4, true).toString(16), view.getUint32(8).toString(16))

view.setUint32(4, -1)
console.log(view.getUint32(4), view.getInt32(4))
console.log(view.setInt16(0, 1), view.setUint32(4, 1, true))

for (const action of [() => view.setInt16(11, 1), () => view.setUint32(9, 1, true)]) {
  try {
    action()
  } catch (error) {
    console.log(error.constructor.name)
  }
}

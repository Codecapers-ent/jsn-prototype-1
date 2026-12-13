//
// The ES2025 half-precision float support: Float16Array, Math.f16round and the DataView
// getFloat16 and setFloat16 methods, which round to the nearest 16-bit float. Node v22 lacks
// them, so node v24 printed the .out file.
//

const halves = new Float16Array([1.5, 0.1, 65504, 65520, 1e-8, -0, 2049])
console.log(Array.from(halves).join(","), Float16Array.BYTES_PER_ELEMENT)
console.log(
  Math.f16round(0.1),
  Math.f16round(65519),
  Math.f16round(65520),
  Math.f16round(5.960464477539063e-8),
)

const view = new DataView(new ArrayBuffer(2))
view.setFloat16(0, 1.5)
console.log(view.getUint16(0).toString(16), view.getFloat16(0))
view.setFloat16(0, -2, true)
console.log(view.getUint16(0, true).toString(16), view.getFloat16(0, true))

// Behaviour: zlib compression
//
// Compresses and decompresses with gzip, deflate and Brotli, synchronously and with callbacks.
//

import zlib from "node:zlib"

const text = "compress me ".repeat(50)
const gzipped = zlib.gzipSync(text)
console.log(gzipped.length < text.length, zlib.gunzipSync(gzipped).toString() === text)
console.log(zlib.inflateSync(zlib.deflateSync(text)).toString() === text)
console.log(zlib.brotliDecompressSync(zlib.brotliCompressSync(text)).toString() === text)
zlib.deflateRaw(text, (error, compressed) => {
  zlib.inflateRaw(compressed, (error2, plain) => console.log(error, error2, plain.length))
})

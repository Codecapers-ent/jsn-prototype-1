// Behaviour: Bun's gzip, deflate and zstd functions
//
// Compresses and decompresses the same text with each pair of functions.
//

const text = "compress me ".repeat(50)
const decoder = new TextDecoder()
const gzip = Bun.gzipSync(text)
console.log(gzip[0], gzip[1], gzip.length < text.length, decoder.decode(Bun.gunzipSync(gzip)) === text)
console.log(decoder.decode(Bun.inflateSync(Bun.deflateSync(text, { level: 9 }))) === text)
const zstd = Bun.zstdCompressSync(text, { level: 3 })
console.log(zstd.length < text.length, Bun.zstdDecompressSync(zstd).toString() === text)
console.log((await Bun.zstdDecompress(await Bun.zstdCompress(text))).toString() === text)
try {
  Bun.gunzipSync(new Uint8Array([1, 2, 3]))
} catch (error) {
  console.log(error.constructor.name)
}

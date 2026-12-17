import zlib from "node:zlib";

const text = "compress me ".repeat(50);
const gzipped = zlib.gzipSync(text);
console.log(gzipped.length < text.length, zlib.gunzipSync(gzipped).toString() === text);
console.log(zlib.inflateSync(zlib.deflateSync(text)).toString() === text);
console.log(zlib.inflateRawSync(zlib.deflateRawSync(text)).toString() === text);
console.log(zlib.unzipSync(gzipped).toString() === text);
console.log(zlib.unzipSync(zlib.deflateSync(text)).toString() === text);
console.log(zlib.brotliDecompressSync(zlib.brotliCompressSync(text)).toString() === text);
console.log(zlib.zstdDecompressSync(zlib.zstdCompressSync(text)).toString() === text);
console.log(zlib.crc32("hello"), zlib.crc32c("hello"));
console.log(zlib.constants.Z_BEST_COMPRESSION, zlib.constants.BROTLI_DEFAULT_QUALITY);
console.log(zlib.codes.Z_DATA_ERROR, zlib.codes["-3"]);
const info = zlib.gzipSync(text, { info: true });
console.log(Buffer.isBuffer(info.buffer), info.engine instanceof zlib.Gzip);
zlib.deflate(text, (error, compressed) => {
  zlib.inflate(compressed, (error2, plain) => {
    console.log(error, error2, plain.toString() === text);
  });
});

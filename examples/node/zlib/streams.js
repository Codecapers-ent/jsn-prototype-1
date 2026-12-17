import zlib from "node:zlib";
import { pipeline } from "node:stream/promises";
import { Readable, Writable } from "node:stream";

const text = "streaming text ".repeat(20);
const chunks = [];
await pipeline(
  Readable.from([text.slice(0, 100), text.slice(100)]),
  zlib.createGzip(),
  zlib.createGunzip(),
  new Writable({
    write(chunk, encoding, callback) {
      chunks.push(chunk);
      callback();
    },
  }),
);
console.log(Buffer.concat(chunks).toString() === text);

const brotli = zlib.createBrotliCompress();
const out = [];
brotli.on("data", (chunk) => out.push(chunk));
const done = new Promise((resolve) => brotli.on("end", resolve));
brotli.end(text);
await done;
console.log(zlib.brotliDecompressSync(Buffer.concat(out)).toString() === text);
console.log(brotli.bytesWritten, brotli instanceof zlib.BrotliCompress);

const gzip = zlib.createGzip({ level: 9 });
console.log(gzip instanceof zlib.Gzip, typeof gzip.flush, typeof gzip.params);
gzip.destroy();

//
// CompressionStream and DecompressionStream: each format node gives
// round-trips through a Blob stream, and a format node does not give
// is refused with its error. The results print in one write at the
// end.
//

const lines = [];
const text = "web compression ".repeat(20);
for (const format of ["gzip", "deflate", "deflate-raw", "brotli"]) {
  const compressed = new Blob([text]).stream().pipeThrough(new CompressionStream(format));
  const restored = compressed.pipeThrough(new DecompressionStream(format));
  const chunks = [];
  for await (const chunk of restored) {
    chunks.push(chunk);
  }
  const joined = Buffer.concat(chunks.map((chunk) => Buffer.from(chunk)));
  lines.push(`${format} ${joined.toString() === text}`);
}
try {
  new CompressionStream("zstd");
} catch (error) {
  lines.push(`${error.code} ${error.message}`);
}
lines.push(`${typeof CompressionStream} ${typeof DecompressionStream}`);
console.log(lines.join("\n"));

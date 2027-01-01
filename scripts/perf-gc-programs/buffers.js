// Long program for scripts/perf-gc-flat-heap.sh: each round makes ArrayBuffers, typed arrays,
// DataViews, Buffers and encoded text, whose memory outside the heap goes with their objects,
// so memory must stay the same however many rounds run.
const rounds = Number(process.argv.at(-1)) || 20;
const encoder = new TextEncoder();
const decoder = new TextDecoder();
let checksum = 0;
for (let round = 0; round < rounds; round += 1) {
  const kept = [];
  for (let i = 0; i < 200; i += 1) {
    const buffer = new ArrayBuffer(16 * 1024);
    const bytes = new Uint8Array(buffer);
    bytes.fill(i & 255);
    const view = new DataView(buffer, 8);
    view.setFloat64(0, round + i);
    const floats = new Float64Array(512).map((_, index) => index * i);
    const node = Buffer.alloc(4096, i & 255);
    const text = decoder.decode(encoder.encode(`round ${round} item ${i} `.repeat(20)));
    kept.push(bytes[1] + view.getFloat64(0) + floats[511] + node[4095] + text.length);
  }
  checksum += kept.reduce((sum, value) => sum + value, 0);
}
console.log("done", checksum > 0);

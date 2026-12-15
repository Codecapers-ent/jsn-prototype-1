// Behaviour: Buffer reads, writes, slices and comparisons
//
// Reads and writes numbers at offsets, and slices, concatenates and compares buffers.
//

import { Buffer } from "node:buffer"

const buffer = Buffer.alloc(8)
buffer.writeUInt32LE(0xdeadbeef, 0)
buffer.writeInt16BE(-2, 4)
console.log(buffer.readUInt32LE(0).toString(16), buffer.readInt16BE(4), buffer.toString("hex"))
const joined = Buffer.concat([Buffer.from("ab"), Buffer.from("cd")])
console.log(joined.toString(), joined.subarray(1, 3).toString(), joined.indexOf("c"))
console.log(Buffer.compare(Buffer.from("a"), Buffer.from("b")), joined.equals(Buffer.from("abcd")))
console.log(Buffer.isBuffer(joined), joined instanceof Uint8Array)
console.log(JSON.stringify(Buffer.from("hi")))

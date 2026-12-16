// Reading and writing numbers at offsets, in both byte orders.
const buffer = Buffer.alloc(16);
buffer.writeUInt8(255, 0);
buffer.writeInt16LE(-2, 1);
buffer.writeUInt32BE(0xdeadbeef, 3);
buffer.writeFloatLE(1.5, 7);
console.log(buffer, buffer.readUInt8(0), buffer.readInt16LE(1), buffer.readUInt32BE(3).toString(16), buffer.readFloatLE(7));
buffer.writeDoubleBE(Math.PI, 8);
console.log(buffer.readDoubleBE(8), buffer.readUIntBE(3, 3), buffer.readIntLE(1, 2), buffer.readUint16BE(3));
buffer.writeBigInt64LE(-5n, 0);
buffer.writeBigUInt64BE(2n ** 63n, 8);
console.log(buffer.readBigInt64LE(0), buffer.readBigUInt64BE(8), buffer.writeUIntLE(0x123456, 0, 3), buffer.readUIntLE(0, 3).toString(16));
for (const call of [() => buffer.readUInt8(16), () => buffer.writeUInt8(256, 0), () => buffer.readInt32LE(14), () => buffer.writeIntBE(1, 0, 7)]) {
  try {
    call();
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}

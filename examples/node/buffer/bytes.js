// Making, comparing, searching, copying and filling buffers.
const a = Buffer.from("abcabc");
console.log(a.indexOf("bc"), a.lastIndexOf("bc"), a.indexOf(99, 3), a.includes("ca"), a.indexOf("c", 0, 2), a.indexOf(Buffer.from("cab")));
console.log(Buffer.compare(Buffer.from("a"), Buffer.from("b")), a.compare(Buffer.from("bc"), 0, 2, 1, 3), a.equals(Buffer.from("abcabc")));
console.log(Buffer.concat([Buffer.from("ab"), Buffer.from("cd")], 3), Buffer.concat([]));
const target = Buffer.alloc(8);
console.log(Buffer.from("abcdef").copy(target, 2, 1, 4), target);
console.log(Buffer.alloc(7).fill("xyz", 1), Buffer.alloc(4).fill(0x101), Buffer.alloc(4).fill("Ȣ"), Buffer.alloc(3, 7));
console.log(Buffer.from("abcdefgh").swap16(), Buffer.from("abcdefgh").swap32(), Buffer.from("abcdefgh").swap64());
console.log(a.subarray(1, 3), a.subarray(-2), Buffer.allocUnsafe(4).length, Buffer.allocUnsafeSlow(2).length);
console.log(Buffer.from(new Uint16Array([1, 256]).buffer), Buffer.from([257, -1, 3.7]), Buffer.copyBytesFrom(new Uint16Array([1, 2]), 1));
console.log(Buffer.isBuffer(a), Buffer.isBuffer(new Uint8Array(2)), a instanceof Uint8Array, Buffer.poolSize);
for (const call of [() => a.fill("zz", "hex"), () => Buffer.from({}), () => a.copy(target, -1)]) {
  try {
    call();
  } catch (error) {
    console.log(error.name, error.code, error.message.split("\n")[0]);
  }
}

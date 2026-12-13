// Uses bitwise operators and shifts as a program that packs flags into an integer would.
const READ = 1 << 0
const WRITE = 1 << 1
const EXECUTE = 1 << 2

let permissions = READ | WRITE
console.log("permissions:", permissions)
console.log("can write:", (permissions & WRITE) !== 0)
console.log("can execute:", (permissions & EXECUTE) !== 0)
permissions |= EXECUTE
permissions &= ~WRITE
console.log("after change:", permissions)
permissions ^= READ
console.log("after toggle:", permissions)

console.log("not:", ~5, ~-1, ~0)
console.log("xor swap:", 6 ^ 3, (6 ^ 3) ^ 3)
console.log("left shift:", 1 << 31, 1 << 32, 5 << 2)
console.log("signed right shift:", -16 >> 2, 16 >> 2, -1 >> 31)
console.log("unsigned right shift:", -16 >>> 2, -1 >>> 0, -1 >>> 28)
console.log("truncation to 32 bits:", 2 ** 32 + 5 | 0, 3.9 | 0, -3.9 | 0)
console.log("NaN and Infinity become 0:", NaN | 0, Infinity | 0)

function countBits(value) {
  let count = 0
  let remaining = value >>> 0
  while (remaining !== 0) {
    count += remaining & 1
    remaining >>>= 1
  }
  return count
}
console.log("bits set in 255, 1023, -1:", countBits(255), countBits(1023), countBits(-1))

let shifting = 1
shifting <<= 4
shifting >>= 1
console.log("compound shifts:", shifting)

function toBinary(value) {
  let text = ""
  for (let bit = 7; bit >= 0; bit--) {
    text += (value >> bit) & 1
  }
  return text
}
console.log("binary of 37:", toBinary(37), "and of 200:", toBinary(200))

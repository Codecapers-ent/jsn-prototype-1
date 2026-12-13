//
// BigInt.prototype.toLocaleString formats a BigInt for a locale. With "en-US" it groups the digits
// in threes with commas, at any size, since a BigInt has no fraction and no limit on its digits.
// The examples pass "en-US" so the output stays the same on every machine.
//

console.log((0n).toLocaleString("en-US"), (42n).toLocaleString("en-US"))
console.log((1000n).toLocaleString("en-US"), (1234567n).toLocaleString("en-US"))
console.log((-1234567n).toLocaleString("en-US"), (-999n).toLocaleString("en-US"))
console.log((2n ** 64n).toLocaleString("en-US"))
console.log((-(10n ** 30n)).toLocaleString("en-US"))
console.log((123456789012345678901234567890n).toLocaleString("en-US"))

// A BigInt wrapper object formats the same way as the primitive it holds.
console.log(Object(5000000n).toLocaleString("en-US"))

// The result is a string, and the grouping keeps every digit of a value past 2 ** 53.
const big = 9007199254740993n
const text = big.toLocaleString("en-US")
console.log(typeof text, text, BigInt(text.replaceAll(",", "")) === big)

// The method reads its receiver as a BigInt, so a Number receiver throws a TypeError.
try {
  BigInt.prototype.toLocaleString.call(5, "en-US")
} catch (error) {
  console.log(error instanceof TypeError)
}

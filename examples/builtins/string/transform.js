//
// The String.prototype methods that build new strings: case changes, trimming, padding, repeat,
// concat and replace with string patterns.
//

console.log("Hello World".toUpperCase(), "Hello World".toLowerCase())
console.log("straße".toUpperCase(), "İ".toLowerCase().length, "ΣΑΣ".toLowerCase())
console.log(
  JSON.stringify("  \t padded \n ".trim()),
  JSON.stringify("  x  ".trimStart()),
  JSON.stringify("  x  ".trimEnd()),
)
console.log(JSON.stringify(" ﻿x ".trim()))
console.log("5".padStart(3, "0"), "abc".padEnd(6, "12"), "abc".padStart(2), "x".padStart(5), "|")
console.log("abc".padStart(10, "123"), JSON.stringify("abc".padEnd(5, "")))
console.log("ab".repeat(3), JSON.stringify("ab".repeat(0)))
try {
  "x".repeat(-1)
} catch (error) {
  console.log(error.constructor.name)
}
console.log("a".concat("b", 1, null, [2, 3]))
console.log("a-b-c".replace("-", "+"), "a-b-c".replaceAll("-", "+"))
console.log("aaa".replace("", "_"), "aaa".replaceAll("", "_"))
console.log("price: $1".replace("$1", "$$1 and $& and $` and $'"))
console.log(
  "one two".replace(
    "two",
    (match, offset, whole) => `${match.toUpperCase()}@${offset} in "${whole}"`,
  ),
)
console.log("x.y.z".replaceAll(".", () => "/"))
try {
  "abc".replaceAll(/b/, "x")
} catch (error) {
  console.log(error.constructor.name)
}
console.log("abc".replaceAll(/b/g, "x"))

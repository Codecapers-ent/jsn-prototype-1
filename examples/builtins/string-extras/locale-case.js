//
// Locale case mapping: toLocaleLowerCase and toLocaleUpperCase with no locale and with 'en-US'
// map the same way as toLowerCase and toUpperCase, including the full mappings that change the
// length (sharp s to SS) and a final sigma. They convert a non-string this value with String().
//

console.log("Hello World".toLocaleLowerCase(), "Hello World".toLocaleUpperCase())
console.log("Hello World".toLocaleLowerCase("en-US"), "Hello World".toLocaleUpperCase("en-US"))
console.log("straße".toLocaleUpperCase(), "straße".toLocaleUpperCase().length)
console.log(
  "ΟΔΟΣ".toLocaleLowerCase("en-US"),
  "ÀÉÎ".toLocaleLowerCase(),
  "àéî".toLocaleUpperCase("en-US"),
)
console.log("Mixed 123 !?".toLocaleUpperCase() === "Mixed 123 !?".toUpperCase())
console.log("Mixed 123 !?".toLocaleLowerCase("en-US") === "Mixed 123 !?".toLowerCase())
console.log("abc".toLocaleUpperCase(["en-US"]), "ABC".toLocaleLowerCase(undefined))
console.log(
  String.prototype.toLocaleUpperCase.call(true),
  String.prototype.toLocaleLowerCase.call(42),
)
console.log(String.prototype.toLocaleLowerCase.name, String.prototype.toLocaleLowerCase.length)
console.log(String.prototype.toLocaleUpperCase.name, String.prototype.toLocaleUpperCase.length)
try {
  String.prototype.toLocaleUpperCase.call(null)
} catch (error) {
  console.log(error instanceof TypeError)
}

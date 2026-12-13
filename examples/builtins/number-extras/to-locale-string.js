//
// Number.prototype.toLocaleString formats a number for a locale. With "en-US" it groups the
// integer digits in threes with commas, rounds to at most three fraction digits and writes a minus
// sign for negatives. The examples pass "en-US" so the output stays the same on every machine.
//

console.log((0).toLocaleString("en-US"), (7).toLocaleString("en-US"), (999).toLocaleString("en-US"))
console.log((1000).toLocaleString("en-US"), (1234567).toLocaleString("en-US"))
console.log((-1234567).toLocaleString("en-US"), (-0).toLocaleString("en-US"))
console.log((3.5).toLocaleString("en-US"), (1234.5678).toLocaleString("en-US"))
console.log((0.1 + 0.2).toLocaleString("en-US"), (2.0005).toLocaleString("en-US"))
console.log((-0.25).toLocaleString("en-US"), (1e21).toLocaleString("en-US"))
console.log((Number.MAX_SAFE_INTEGER).toLocaleString("en-US"))
console.log(NaN.toLocaleString("en-US"), Infinity.toLocaleString("en-US"))
console.log((-Infinity).toLocaleString("en-US"))

// A Number wrapper object formats the same way as the primitive it holds.
console.log(new Number(98765.4321).toLocaleString("en-US"))

// The method reads its receiver as a Number, so a non-number receiver throws a TypeError.
try {
  Number.prototype.toLocaleString.call("12", "en-US")
} catch (error) {
  console.log(error instanceof TypeError)
}

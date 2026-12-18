//
// Number.prototype.toFixed, toPrecision, toExponential and toString turn numbers into text with an
// exact, specified rounding. toString picks the shortest text that reads back as the same number.
//

console.log(
  (1.005).toFixed(2),
  (1.45).toFixed(1),
  (2.5).toFixed(0),
  (-2.5).toFixed(0),
  (0).toFixed(2),
)
console.log((123.456).toFixed(10), (1e21).toFixed(2), (0.000001).toFixed(7), (-0).toFixed(1))
console.log(
  (123.456).toPrecision(4),
  (0.00012345).toPrecision(2),
  (123456).toPrecision(2),
  (1).toPrecision(3),
)
console.log(
  (123.456).toExponential(2),
  (0).toExponential(),
  (12345).toExponential(),
  (-0.5).toExponential(3),
)
console.log(
  (255).toString(16),
  (255).toString(2),
  (-255).toString(36),
  (0.5).toString(2),
  (35).toString(36),
)
console.log(0.1 + 0.2, 1 / 3, 2 ** 53, 2 ** 53 + 1, 1e21, 1e-7, 123e-20, 100, 1.5e300 * 1.5e10)
console.log(5e-324, 1.7976931348623157e308, 0.000001, 1e300 * 10, -1e300 * 10)
console.log(String(-0), (-0).toString(), `${-0}`, [-0] + "", JSON.stringify(-0))
console.log((25).toString(undefined), (1e21).toString(36))
for (const digits of [0, 1, 20, 100]) {
  console.log(Math.PI.toFixed(digits))
}
try {
  ;(1).toFixed(101)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  ;(1).toString(1)
} catch (error) {
  console.log(error.constructor.name)
}
console.log(NaN.toFixed(2), Infinity.toPrecision(3), (-Infinity).toExponential(1))

// 1e-21 is stored a little below the power of ten, which enough digits show.
console.log((1e-21).toPrecision(7), (1e-21).toPrecision(16), (1e-21).toExponential(20))

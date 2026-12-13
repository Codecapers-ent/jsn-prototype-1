// Shows how NaN, the infinities and negative zero behave in arithmetic and comparisons.
const notANumber = 0 / 0
console.log("0 / 0 is", notANumber)
console.log("NaN === NaN:", notANumber === notANumber)
console.log("Number.isNaN:", Number.isNaN(notANumber), Number.isNaN("text"))
console.log("isNaN coerces:", isNaN("text"))
console.log("NaN + 1:", notANumber + 1)

console.log("1 / 0:", 1 / 0, "and -1 / 0:", -1 / 0)
console.log("Infinity - Infinity:", Infinity - Infinity)
console.log("Infinity * 0:", Infinity * 0)
console.log("Infinity > 1e308:", Infinity > 1e308)
console.log("overflow:", 1e308 * 10)

const negativeZero = -0
console.log("negative zero prints as", negativeZero)
console.log("String(-0) is", String(negativeZero), "and template gives", `${negativeZero}`)
console.log("-0 === 0:", negativeZero === 0)
console.log("Object.is(-0, 0):", Object.is(negativeZero, 0))
console.log("1 / -0:", 1 / negativeZero)
console.log("0 * -5:", 0 * -5)
console.log("Math.round(-0.4):", Math.round(-0.4))
console.log("Object.is(NaN, NaN):", Object.is(notANumber, NaN))

//
// Parses and formats amounts of money held as BigInt cents. BigInt keeps every cent exact,
// however large the amount, where a Number would round amounts above 2 ** 53 cents.
//

//
// The number of cents in one unit, as a BigInt for arithmetic with cents.
//
export const centsPerUnit = 100n

//
// Parses text such as "1234.5", "-0.07" or "1,000,000.00" into BigInt cents. Throws a SyntaxError
// for text that is not an amount with at most two decimals.
//
export function parseCents(text) {
  const match = /^(-?)(\d{1,3}(?:,\d{3})*|\d+)(?:\.(\d{1,2}))?$/.exec(text.trim())
  if (match === null) {
    throw new SyntaxError(`"${text}" is not an amount`)
  }
  const [, sign, whole, fraction = ""] = match
  const cents = BigInt(whole.replaceAll(",", "")) * centsPerUnit + BigInt(fraction.padEnd(2, "0"))
  if (sign === "-") {
    return -cents
  }
  return cents
}

//
// Formats BigInt cents with a thousands separator and two decimals, such as -1,234.05.
//
export function formatCents(cents) {
  let sign = ""
  let magnitude = cents
  if (cents < 0n) {
    sign = "-"
    magnitude = -cents
  }
  const whole = (magnitude / centsPerUnit).toString()
  const fraction = (magnitude % centsPerUnit).toString().padStart(2, "0")
  const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",")
  return `${sign}${grouped}.${fraction}`
}

//
// Divides two BigInts and rounds half to even, the way banks round interest, since BigInt
// division alone rounds toward zero.
//
export function divideRoundingHalfEven(numerator, denominator) {
  if (denominator <= 0n) {
    throw new RangeError("the denominator must be positive")
  }
  let quotient = numerator / denominator
  const remainder = numerator % denominator
  const twiceRemainder = 2n * remainder
  let sign = 1n
  if (numerator < 0n) {
    sign = -1n
  }
  const twiceMagnitude = twiceRemainder * sign
  if (twiceMagnitude > denominator) {
    quotient += sign
  } else {
    if (twiceMagnitude === denominator && quotient % 2n !== 0n) {
      quotient += sign
    }
  }
  return quotient
}

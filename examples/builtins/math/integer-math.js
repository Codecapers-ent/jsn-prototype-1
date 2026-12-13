//
// Integer arithmetic on doubles: results stay exact up to 2 ** 53, and Math functions combine into
// common integer algorithms such as the greatest common divisor and integer square roots.
//

function gcd(a, b) {
  while (b !== 0) {
    ;[a, b] = [b, a % b]
  }
  return Math.abs(a)
}
console.log(gcd(1071, 462), gcd(-48, 18), gcd(17, 5))

function integerSquareRoot(n) {
  return Math.floor(Math.sqrt(n))
}
console.log(integerSquareRoot(99), integerSquareRoot(100), integerSquareRoot(2 ** 52))

const primes = []
for (let candidate = 2; primes.length < 15; candidate++) {
  if (primes.every((prime) => candidate % prime !== 0)) {
    primes.push(candidate)
  }
}
console.log(primes.join(" "))

let power = 1
for (let exponent = 0; exponent <= 60; exponent += 10) {
  console.log(exponent, power, Number.isSafeInteger(power))
  power *= 1024
}
console.log(Math.max(...primes), Math.min.apply(null, primes))
console.log(Math.round(1234.5678 * 100) / 100, Math.trunc(-0.9), Math.floor(-0))

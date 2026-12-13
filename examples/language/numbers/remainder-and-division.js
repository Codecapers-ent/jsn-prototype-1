// Computes remainders, including the sign rules for negative operands and fractions.
const pairs = [[17, 5], [-17, 5], [17, -5], [-17, -5], [5.5, 2], [-5.5, 2], [1, 0], [0, 3]]
for (const [dividend, divisor] of pairs) {
  console.log(`${dividend} % ${divisor} = ${dividend % divisor}`)
}

console.log("negative zero remainder:", -4 % 2)
console.log("Infinity % 3:", Infinity % 3, "and 3 % Infinity:", 3 % Infinity)

function isEven(value) {
  return value % 2 === 0
}
const numbers = [0, 1, 2, 7, 10, -3, -8]
console.log("even:", numbers.filter(isEven).join(", "))

function wrapAround(value, size) {
  return ((value % size) + size) % size
}
console.log("wrapped:", wrapAround(-1, 7), wrapAround(15, 7), wrapAround(-15, 7))

console.log("integer division:", Math.trunc(17 / 5), Math.floor(-17 / 5), Math.trunc(-17 / 5))

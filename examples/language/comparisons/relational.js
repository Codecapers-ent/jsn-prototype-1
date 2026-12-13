// Compares numbers, strings and mixed values with the relational operators.
console.log(3 < 5, 5 <= 5, 7 > 9, 9 >= 10)
console.log("apple" < "banana", "Zebra" < "apple", "abc" < "abcd", "" < "a")
console.log("10" < "9", 10 < 9, "10" < 9, "abc" < 5, "abc" > 5)
console.log(null < 1, null >= 0, undefined < 1, undefined >= 0)
console.log(NaN < 1, NaN >= 1, NaN == NaN)
console.log(true > false, true >= 1, [2] > 1, [1, 2] > 0)
console.log(-0 < 0, -Infinity < -1e308, Infinity > Infinity)

function compareVersions(left, right) {
  const leftParts = left.split(".").map(Number)
  const rightParts = right.split(".").map(Number)
  for (let index = 0; index < Math.max(leftParts.length, rightParts.length); index++) {
    const leftPart = leftParts[index] ?? 0
    const rightPart = rightParts[index] ?? 0
    if (leftPart !== rightPart) {
      return leftPart < rightPart ? -1 : 1
    }
  }
  return 0
}
console.log(compareVersions("1.10.0", "1.9.3"), compareVersions("2.0", "2.0.0"), compareVersions("0.9", "1"))

const scores = [72, 95, 88, 61, 100]
for (const score of scores) {
  const grade = score >= 90 ? "A" : score >= 80 ? "B" : score >= 70 ? "C" : "F"
  console.log(score, grade)
}

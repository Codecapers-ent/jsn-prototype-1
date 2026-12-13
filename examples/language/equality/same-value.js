// Compares Object.is, === and the SameValueZero rule that includes and Set use.
const candidates = [NaN, 0, -0, "0", null]
for (const left of candidates) {
  const row = candidates.map(right => (Object.is(left, right) ? "S" : left === right ? "=" : "."))
  console.log(String(Object.is(left, -0) ? "-0" : left).padEnd(5), row.join(" "))
}
console.log("includes finds NaN:", [1, NaN].includes(NaN), "indexOf does not:", [1, NaN].indexOf(NaN))
const set = new Set([0, -0, NaN, NaN])
console.log("set size:", set.size)
const map = new Map([[-0, "zero"]])
console.log("map lookup with +0:", map.get(0))

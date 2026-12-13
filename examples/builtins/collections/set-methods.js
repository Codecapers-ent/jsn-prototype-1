//
// The ES2025 Set methods: union, intersection, difference, symmetricDifference, isSubsetOf,
// isSupersetOf and isDisjointFrom. They take any set-like argument with size, has and keys.
//

const odds = new Set([1, 3, 5, 7, 9])
const primes = new Set([2, 3, 5, 7])
const show = (set) => "{" + [...set].join(",") + "}"

console.log(show(odds.union(primes)))
console.log(show(odds.intersection(primes)))
console.log(show(primes.intersection(odds)))
console.log(show(odds.difference(primes)))
console.log(show(odds.symmetricDifference(primes)))
console.log(new Set([3, 5]).isSubsetOf(odds), primes.isSubsetOf(odds), new Set().isSubsetOf(odds))
console.log(odds.isSupersetOf(new Set([1, 9])), odds.isSupersetOf(primes))
console.log(odds.isDisjointFrom(new Set([2, 4])), odds.isDisjointFrom(primes))
console.log(show(odds), show(primes))

const setLike = {
  size: 2,
  has: (value) => value === 1 || value === 2,
  keys: () => [1, 2][Symbol.iterator](),
}
console.log(show(new Set([2, 3]).union(setLike)), show(new Set([2, 3]).intersection(setLike)))
console.log(show(new Set([1, 2, 3]).difference(new Map([[1, "one"]]))))

try {
  odds.union([1, 2])
} catch (error) {
  console.log(error.constructor.name)
}

//
// Iterator.concat: one iterator over several iterables in turn, opening each one only when the
// one before it runs out. Every argument must be an iterable object when concat is called, so a string is refused.
//

function* letters() {
  console.log("opening letters")
  yield "a"
  yield "b"
}

const all = Iterator.concat([1, 2], letters(), new Set([3]), new Map([["k", "v"]]).keys())
console.log(all.next())
console.log([...all])

const taken = Iterator.concat([1, 2, 3], [4, 5]).map((n) => n * 10).take(4)
console.log(taken.toArray())

try {
  Iterator.concat([1], "not an object")
} catch (error) {
  console.log(`${error.name}: ${error.message}`)
}

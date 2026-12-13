// Takes values lazily from infinite generators and combines them into pipelines.
function* naturals() {
  let value = 0
  while (true) {
    yield value++
  }
}

function* take(count, iterable) {
  if (count <= 0) {
    return
  }
  for (const value of iterable) {
    yield value
    if (--count === 0) {
      return
    }
  }
}

function* map(transform, iterable) {
  for (const value of iterable) {
    yield transform(value)
  }
}

function* filter(keep, iterable) {
  for (const value of iterable) {
    if (keep(value)) {
      yield value
    }
  }
}

function* primes() {
  const found = []
  for (const candidate of naturals()) {
    if (candidate < 2) {
      continue
    }
    if (found.every(prime => candidate % prime !== 0)) {
      found.push(candidate)
      yield candidate
    }
  }
}

console.log([...take(5, naturals())].join(" "))
console.log([...take(10, primes())].join(" "))
console.log([...take(4, map(value => value * value, filter(value => value % 3 === 0, naturals())))].join(" "))

function* zip(...iterables) {
  const iterators = iterables.map(iterable => iterable[Symbol.iterator]())
  while (true) {
    const results = iterators.map(iterator => iterator.next())
    if (results.some(result => result.done)) {
      return
    }
    yield results.map(result => result.value)
  }
}
for (const [index, prime, letter] of zip(naturals(), primes(), "abc")) {
  console.log(index, prime, letter)
}

function* cycle(items) {
  while (true) {
    yield* items
  }
}
console.log([...take(7, cycle(["red", "amber", "green"]))].join(" "))

const ids = naturals()
ids.next()
const nextId = () => `id-${ids.next().value}`
console.log(nextId(), nextId(), nextId())

// Typed iterables, generators and for-of
//
// Iterators and Generators: Iterable, Generator and IterableIterator types are erased.

function* range(start: number, end: number): Generator<number, string, undefined> {
  for (let value = start; value < end; value++) yield value
  return "done"
}

class Countdown implements Iterable<number> {
  constructor(private from: number) {}
  *[Symbol.iterator](): IterableIterator<number> {
    for (let value = this.from; value > 0; value--) yield value
  }
}

const values: number[] = []
for (const value of range(1, 4)) values.push(value)
console.log(values.join(","), [...new Countdown(3)].join(","), range(0, 0).next().value)

//
// Well-known symbols let a program hook into the language: Symbol.iterator, asyncIterator,
// toPrimitive, toStringTag, hasInstance, species, isConcatSpreadable, match, replace, search and
// split.
//

class Range {
  constructor(start, end) {
    this.start = start
    this.end = end
  }
  *[Symbol.iterator]() {
    for (let value = this.start; value < this.end; value++) {
      yield value
    }
  }
  get [Symbol.toStringTag]() {
    return "Range"
  }
  [Symbol.toPrimitive](hint) {
    return hint === "number" ? this.end - this.start : `${this.start}..${this.end}`
  }
}
const range = new Range(2, 5)
console.log([...range].join(","), Object.prototype.toString.call(range), +range, `${range}`)

const ticker = {
  async *[Symbol.asyncIterator]() {
    yield "tick"
    yield "tock"
  },
}
for await (const sound of ticker) {
  console.log(sound)
}

class Even {
  static [Symbol.hasInstance](value) {
    return value % 2 === 0
  }
}
console.log(4 instanceof Even, 3 instanceof Even)

class TrackedArray extends Array {
  static get [Symbol.species]() {
    return Array
  }
}
const tracked = TrackedArray.from([1, 2, 3])
const mapped = tracked.map((value) => value * 2)
console.log(
  tracked instanceof TrackedArray,
  mapped instanceof TrackedArray,
  mapped instanceof Array,
)

const spreadable = { length: 2, 0: "a", 1: "b", [Symbol.isConcatSpreadable]: true }
console.log([0].concat(spreadable).join(","))

const vowels = {
  [Symbol.match](text) {
    return text.match(/[aeiou]/g)
  },
  [Symbol.replace](text, replacement) {
    return text.replace(/[aeiou]/g, replacement)
  },
  [Symbol.search](text) {
    return text.search(/[aeiou]/)
  },
  [Symbol.split](text) {
    return text.split(/[aeiou]/)
  },
}
console.log(
  "banana".match(vowels).join(""),
  "banana".replace(vowels, "_"),
  "xyzabc".search(vowels),
  "banana".split(vowels).join("|"),
)

console.log(typeof Symbol.iterator, Symbol.iterator.toString(), Symbol.asyncIterator.description)
console.log(Symbol.keyFor(Symbol.iterator))

//
// console.log with objects: nesting past depth 2 prints as [Object] or [Array], keys that are not
// identifiers are quoted, and getters, setters and null prototypes are marked.
//

console.log({})
console.log({ a: 1, b: "two", c: [3], d: { e: null } })
console.log({ level1: { level2: { level3: { level4: "hidden" } } }, list: [[[["deep"]]]] })
console.log({
  "needs-quotes": 1,
  valid_name: 2,
  $dollar: 3,
  42: "number key",
  "": "empty",
  "with space": 4,
})
console.log({
  get readOnly() {
    return 1
  },
  set writeOnly(value) {},
  get both() {
    return 2
  },
  set both(value) {},
})
console.log(Object.create(null), Object.assign(Object.create(null), { a: 1 }))
console.log({ undefinedValue: undefined, nullValue: null, nan: NaN, negativeZero: -0, big: 123n })
console.log({
  string: "it's",
  other: 'say "hi"',
  both: `it's "both"`,
  newline: "a\nb",
  backslash: "a\\b",
})
console.log([{ a: 1, b: { c: 2 } }, [1, { d: [2] }]])
console.log({
  fn() {},
  arrow: () => {},
  named: function named() {},
  anonymous: [function () {}][0],
})

const hidden = { visible: 1 }
Object.defineProperty(hidden, "hidden", { value: 2, enumerable: false })
console.log(hidden)
console.log({ nested: { a: 1, b: 2, c: 3, d: 4 }, shortArray: [1, 2, 3] })
console.log({
  longer: "a value that makes this object longer than the width of one line, so it breaks",
})
console.log({ a: { b: { c: {} } } }, { a: { b: { c: [] } } }, { a: { b: { c: { d: {} } } } })

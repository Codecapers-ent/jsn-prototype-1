//
// includes, indexOf and lastIndexOf search an array. includes uses SameValueZero, so it finds NaN,
// while indexOf and lastIndexOf use strict equality. The optional start position may be negative.
//

const values = [1, 2, NaN, 3, 2, -0]
console.log(values.includes(NaN), values.indexOf(NaN), values.lastIndexOf(NaN))
console.log(values.includes(0), values.indexOf(0), values.indexOf(+0))
console.log(
  values.indexOf(2),
  values.lastIndexOf(2),
  values.indexOf(2, 2),
  values.lastIndexOf(2, 3),
)
console.log(values.indexOf(2, -2), values.includes(1, -1), values.includes(1, -100))
console.log(
  values.indexOf("2"),
  values.includes(undefined),
  [, 1].includes(undefined),
  [, 1].indexOf(undefined),
)
console.log(values.at(0), values.at(-1), values.at(-3), values.at(10))

const items = [{ id: 1 }, { id: 2 }]
console.log(items.indexOf({ id: 1 }), items.indexOf(items[1]))

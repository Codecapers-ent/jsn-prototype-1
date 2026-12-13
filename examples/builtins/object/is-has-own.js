//
// Object.is compares with SameValue, which separates -0 from +0 and treats NaN as equal to
// itself, and Object.hasOwn checks for an own property without calling the object's own
// hasOwnProperty.
//

console.log(Object.is(NaN, NaN), NaN === NaN)
console.log(Object.is(0, -0), 0 === -0)
console.log(Object.is(-0, -0), Object.is("a", "a"), Object.is({}, {}))
console.log([NaN].includes(NaN), [NaN].indexOf(NaN))

const record = { own: undefined, hasOwnProperty: () => "overridden" }
console.log(Object.hasOwn(record, "own"), Object.hasOwn(record, "toString"))
console.log(record.hasOwnProperty("own"))
console.log(Object.prototype.hasOwnProperty.call(record, "own"))
console.log(Object.hasOwn([1, , 3], 1), Object.hasOwn([1, , 3], 2))
console.log(Object.hasOwn("abc", "length"), Object.hasOwn("abc", 0))

const sym = Symbol("s")
console.log(Object.hasOwn({ [sym]: 1 }, sym))
console.log({ a: 1 }.propertyIsEnumerable("a"), [].propertyIsEnumerable("length"))

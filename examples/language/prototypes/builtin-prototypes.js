// Looks up methods on built-in prototypes and borrows them for other objects.
console.log(Object.getPrototypeOf([]) === Array.prototype)
console.log(Object.getPrototypeOf(Array.prototype) === Object.prototype)
console.log(Object.getPrototypeOf(Object.prototype))
console.log(Object.getPrototypeOf(function () {}) === Function.prototype)
console.log(Object.getPrototypeOf(5) === Number.prototype, (5).constructor === Number)
console.log("a string has string methods:", "abc".toUpperCase === String.prototype.toUpperCase)

const arrayLike = { 0: "a", 1: "b", 2: "c", length: 3 }
console.log(Array.prototype.join.call(arrayLike, "-"))
console.log(Array.prototype.map.call(arrayLike, letter => letter.toUpperCase()))
console.log(Array.from(arrayLike).reverse())

console.log(Object.prototype.toString.call([]), Object.prototype.toString.call(null), Object.prototype.toString.call(new Date(0)))
console.log({}.toString(), [1, [2, 3]].toString(), String(Symbol("s")))

const tagged = { [Symbol.toStringTag]: "Custom" }
console.log(Object.prototype.toString.call(tagged))

const withValueOf = Object.create({ valueOf() { return 7 } })
console.log("inherited valueOf:", withValueOf * 6)

const proto = { greet() { return "hi" } }
const object = {}
Object.setPrototypeOf(object, proto)
console.log("after setPrototypeOf:", object.greet())
console.log(Object.getOwnPropertyNames(Object.getPrototypeOf(object)))

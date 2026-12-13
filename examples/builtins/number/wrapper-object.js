//
// The Number wrapper object and Number called as a function: new Number makes an object, Number()
// converts, and Number.prototype methods reject values that are not numbers.
//

const boxed = new Number(42)
console.log(typeof boxed, typeof Number(42), boxed == 42, boxed === 42, boxed + 1)
console.log(Number(), Number(12n), Number("12n"))
console.log(Number.prototype.valueOf.call(7))
try {
  Number.prototype.toFixed.call("7", 1)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  Number(Symbol("s"))
} catch (error) {
  console.log(error.constructor.name)
}
console.log(Number.prototype.toString.call(new Number(255), 16))
console.log((12.5).valueOf(), 5..toString(), 5 .toFixed(1), 0.5.toString())

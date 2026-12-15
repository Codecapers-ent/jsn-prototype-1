// Module code is strict
//
// this is undefined at the top level, and assigning an undeclared name throws.
//

console.log(this === undefined)
console.log((function () { return this })() === undefined)
try {
  undeclaredName = 1
} catch (error) {
  console.log(error.constructor.name)
}

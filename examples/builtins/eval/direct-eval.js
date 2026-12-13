//
// A direct call to eval runs code in the scope of the caller, so it reads and writes the caller's
// variables. Module code is strict, so eval keeps its own var and function declarations to itself.
//

const base = 10
let counter = 1
function compute(multiplier) {
  const local = 5
  return eval("local * multiplier + base")
}
console.log(compute(3))

eval("counter += 41")
console.log(counter)

console.log(
  eval("var declaredInEval = 'stays inside'; typeof declaredInEval"),
  typeof declaredInEval,
)
console.log(eval("function inside() { return 'inner function' } inside()"), typeof inside)

console.log(
  eval("1 + 1"),
  eval("'string'"),
  eval("[1, 2].map((x) => x * 2).join()"),
  eval(""),
  eval(),
)
console.log(eval(42), eval({ not: "code" }).not)
console.log(eval("let a = 1; const b = 2; a + b"))
console.log(eval("{ ({ object: 'literal' }).object }"))
console.log(eval("if (true) { 'last value of the if' } else { 'never' }"))

const object = {
  value: "from this",
  method() {
    return eval("this.value")
  },
}
console.log(object.method())

function closureFactory() {
  const secret = "captured"
  return eval("() => secret")
}
console.log(closureFactory()())

for (const bad of ["1 +", "let let = 1", "return 1", "with (Math) {}"]) {
  try {
    eval(bad)
  } catch (error) {
    console.log(JSON.stringify(bad) + ": " + error.constructor.name)
  }
}
try {
  eval("throw new RangeError('thrown inside eval')")
} catch (error) {
  console.log(error.constructor.name, error.message)
}

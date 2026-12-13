//
// The errors the language and its built-in functions throw on their own, such as calling a
// non-function, reading a property of null, using a variable before its declaration runs and
// assigning to a constant, each named by its error type.
//

const cases = {
  "call a number": () => 5(),
  "read from undefined": () => undefined.property,
  "read from null": () => null[0],
  "undeclared variable": () => notDeclaredAnywhere,
  "use before let": () => {
    const read = () => later
    read()
    let later = 1
  },
  "assign to const": () => {
    const fixed = 1
    fixed = 2
  },
  "assign to undeclared": () => {
    undeclaredInStrictCode = 1
  },
  "new on a non-constructor": () => new Math.max(),
  "bad array length": () => new Array(-5),
  "in on a primitive": () => "key" in "string",
  "instanceof a non-callable": () => ({}) instanceof {},
  "spread a non-iterable": () => [...{}],
  "destructure null": () => {
    const { property } = null
  },
  decodeURIComponent: () => decodeURIComponent("%"),
  "toFixed out of range": () => (1).toFixed(-1),
  "symbol to number": () => Symbol() * 2,
  "BigInt mix": () => 1n + 1,
  "push to a frozen array": () => Object.freeze([]).push(1),
}
for (const [label, action] of Object.entries(cases)) {
  try {
    action()
    console.log(label + ": no error")
  } catch (error) {
    console.log(label + ": " + error.constructor.name)
  }
}

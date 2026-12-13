// Captures loop variables in closures to show that let makes a new binding for each iteration.
const withVar = []
for (var varIndex = 0; varIndex < 3; varIndex++) {
  withVar.push(() => varIndex)
}
console.log("var:", withVar.map(read => read()).join(" "))

const withLet = []
for (let letIndex = 0; letIndex < 3; letIndex++) {
  withLet.push(() => letIndex)
}
console.log("let:", withLet.map(read => read()).join(" "))

const changedInBody = []
for (let index = 0; index < 6; index++) {
  changedInBody.push(() => index)
  index++
}
console.log("changed in the body:", changedInBody.map(read => read()).join(" "))

const fromForOf = []
for (const word of ["red", "green", "blue"]) {
  fromForOf.push(() => word)
}
console.log("for-of:", fromForOf.map(read => read()).join(" "))

const fromForIn = []
for (const key in { alpha: 1, beta: 2 }) {
  fromForIn.push(() => key)
}
console.log("for-in:", fromForIn.map(read => read()).join(" "))

const closuresInInitializer = []
for (let index = 0, read = () => index; index < 2; index++) {
  closuresInInitializer.push(read)
}
console.log("closure made in the initializer sees the first copy:", closuresInInitializer.map(read => read()).join(" "))

//
// Makes closures inside loops. A let in the head of a for loop gives each pass its own binding,
// so each closure keeps the value of its own pass. A var is one binding for the whole function,
// so every closure sees its last value. An immediately invoked function gives a var loop the same
// result as let.
//

const withLet = []
for (let index = 0; index < 3; index += 1) {
  withLet.push(() => index)
}
console.log("let:", withLet.map((read) => read()).join(" "))

const withVar = []
for (var position = 0; position < 3; position += 1) {
  withVar.push(() => position)
}
console.log("var:", withVar.map((read) => read()).join(" "))

const withInvoked = []
for (var slot = 0; slot < 3; slot += 1) {
  withInvoked.push((function (captured) {
    return () => captured
  })(slot))
}
const invokedValues = withInvoked.map((read) => read()).join(" ")
console.log("var with an immediately invoked function:", invokedValues)

const changedInBody = []
for (let index = 0; index < 6; index += 1) {
  changedInBody.push(() => index)
  index += 1
}
console.log("let changed in the body:", changedInBody.map((read) => read()).join(" "))

const forOf = []
for (const word of ["red", "green", "blue"]) {
  forOf.push(() => word)
}
console.log("for of with const:", forOf.map((read) => read()).join(" "))

const forIn = []
for (const key in { a: 1, b: 2 }) {
  forIn.push(() => key)
}
console.log("for in with const:", forIn.map((read) => read()).join(" "))

const whileBlock = []
let counter = 0
while (counter < 3) {
  const copy = counter
  whileBlock.push(() => `${copy}/${counter}`)
  counter += 1
}
console.log("while with a const in its block:", whileBlock.map((read) => read()).join(" "))

const shared = []
for (let index = 0; index < 3; index += 1) {
  shared.push({
    get: () => index,
    add: () => {
      index += 10
    },
  })
}
shared[1].add()
console.log("closures of one pass share its binding:", shared.map((pair) => pair.get()).join(" "))

const timers = []
for (let tick = 1; tick <= 3; tick += 1) {
  setTimeout(() => {
    timers.push(tick)
    if (timers.length === 3) {
      console.log("timers set in a let loop:", timers.join(" "))
    }
  }, 0)
}

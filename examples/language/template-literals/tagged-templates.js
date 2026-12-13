// Writes tag functions that see the literal parts and the values of a template separately.
function showParts(strings, ...values) {
  console.log("strings:", strings.length, JSON.stringify(strings))
  console.log("values:", values.length, JSON.stringify(values))
  return "done"
}

const first = 10
const second = 20
console.log(showParts`sum of ${first} and ${second} is ${first + second}.`)
console.log(showParts`no values`)
console.log(showParts`${first}${second}`)

function highlight(strings, ...values) {
  let result = strings[0]
  for (let index = 0; index < values.length; index++) {
    result += "[" + String(values[index]).toUpperCase() + "]" + strings[index + 1]
  }
  return result
}
const animal = "fox"
const color = "brown"
console.log(highlight`The ${color} ${animal} jumped.`)

function currency(strings, ...amounts) {
  return strings.reduce((text, part, index) => {
    const amount = index < amounts.length ? "$" + amounts[index].toFixed(2) : ""
    return text + part + amount
  }, "")
}
console.log(currency`Total: ${12.5} plus tax ${1.25}`)

function rawParts(strings) {
  return strings.raw.join("|") + " vs " + strings.join("|")
}
console.log(rawParts`a\tb${0}c\nd`)

function sameObject(strings) {
  return strings
}
const remembered = []
for (let round = 0; round < 2; round++) {
  remembered.push(sameObject`fixed`)
}
console.log("same strings object each time:", remembered[0] === remembered[1])
console.log("strings array is frozen:", Object.isFrozen(remembered[0]))

const tagObject = {
  prefix: ">> ",
  tag(strings, value) {
    return this.prefix + strings[0] + value + strings[1]
  },
}
console.log(tagObject.tag`member tag ${42}!`)

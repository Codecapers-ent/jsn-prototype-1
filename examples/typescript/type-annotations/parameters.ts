// Annotates the parameters of functions with their types: names, a default, a pattern and a
// function expression's parameters. The types are erased, so each call runs as the same
// JavaScript would.
function greet(person: string, date: Date) {
  return `Hello ${person}, today is ${date.getUTCFullYear()}!`
}

function scale(value: number, factor: number = 2) {
  return value * factor
}

function describe({ name, age }: any, unit: string) {
  return `${name} is ${age} ${unit} old`
}

function pair(first: any, second: unknown) {
  return [first, second]
}

const join = function (separator: string, left: string, right: string) {
  return [left, right].join(separator)
}

console.log(greet("Maddison", new Date(Date.UTC(2026, 0, 1))))
console.log(scale(21), scale(5, 3))
console.log(describe({ name: "Rex", age: 3 }, "years"))
console.log(pair("a", 1))
console.log(join("-", "x", "y"))

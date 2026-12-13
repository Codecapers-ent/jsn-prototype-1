// Passes functions to functions and returns functions from them, as a small data pipeline.
const orders = [
  { customer: "Ana", total: 120, paid: true },
  { customer: "Ben", total: 35, paid: false },
  { customer: "Cleo", total: 220, paid: true },
  { customer: "Dev", total: 80, paid: true },
]

function where(predicate) {
  return items => items.filter(predicate)
}
function select(field) {
  return items => items.map(item => item[field])
}
function pipe(...steps) {
  return input => steps.reduce((value, step) => step(value), input)
}

const paidCustomers = pipe(where(order => order.paid), select("customer"))
console.log(paidCustomers(orders))

const bigTotal = pipe(where(order => order.total > 50), select("total"), totals => totals.reduce((sum, total) => sum + total, 0))
console.log(bigTotal(orders))

function repeat(times, action) {
  for (let index = 0; index < times; index++) {
    action(index)
  }
}
repeat(3, index => console.log("repeat", index))

function applyTwice(apply, value) {
  return apply(apply(value))
}
console.log(applyTwice(value => value * 3, 2), applyTwice(text => text + "!", "hey"))

const operations = {
  add: (left, right) => left + right,
  subtract: (left, right) => left - right,
  multiply: (left, right) => left * right,
}
for (const name of Object.keys(operations)) {
  console.log(name, operations[name](12, 4))
}

console.log([5, 1, 4].map(String), ["1", "2", "3"].map(Number), ["a", "", "b"].filter(Boolean))

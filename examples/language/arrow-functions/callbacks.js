// Passes arrow functions as callbacks to sort, group and total a list of orders.
const orders = [
  { id: 3, customer: "Lee", items: 2, total: 40.5 },
  { id: 1, customer: "Ana", items: 5, total: 99.99 },
  { id: 4, customer: "Lee", items: 1, total: 12 },
  { id: 2, customer: "Oto", items: 3, total: 40.5 },
]

const byTotalThenId = [...orders].sort((first, second) => second.total - first.total || first.id - second.id)
console.log(byTotalThenId.map(order => order.id).join(" "))

const totals = orders.reduce((sums, { customer, total }) => ({ ...sums, [customer]: (sums[customer] ?? 0) + total }), {})
console.log(totals)

const bigOrders = orders.filter(order => order.items >= 2).map(({ id, customer }) => `${customer}#${id}`)
console.log(bigOrders.join(", "))

const average = (values => values.reduce((sum, value) => sum + value, 0) / values.length)(orders.map(order => order.total))
console.log("average total:", average.toFixed(2))

const makeMultiplier = factor => value => value * factor
const multipliers = [1, 2, 3].map(makeMultiplier)
console.log(multipliers.map(multiply => multiply(10)))

const isAscending = values => values.every((value, index) => index === 0 || values[index - 1] <= value)
console.log(isAscending([1, 2, 2, 5]), isAscending([3, 1]))

const runLater = []
for (const label of ["first", "second"]) {
  runLater.push(() => `ran ${label}`)
}
console.log(runLater.map(run => run()).join(", "))

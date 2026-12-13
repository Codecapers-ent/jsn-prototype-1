// Fills template literals with expressions, nested templates and several lines.
const item = "coffee"
const price = 3.5
const quantity = 3
console.log(`${quantity} x ${item} costs ${price * quantity}`)
console.log(`nested: ${`inner ${item.toUpperCase()}`} done`)
console.log(`conditional: ${quantity > 2 ? "bulk" : "single"} order`)
console.log(`values: ${null} ${undefined} ${true} ${[1, 2, 3]} ${{}}`)
console.log(`escaped: \${not interpolated} and a backtick \``)
const lines = `first line
  second line, indented
third line`
console.log(lines)
console.log(lines.split("\n").length)
const table = [["apples", 3], ["pears", 12], ["plums", 7]]
for (const [fruit, amount] of table) {
  console.log(`| ${fruit.padEnd(8)} | ${String(amount).padStart(3)} |`)
}
const object = { toString() { return "custom text" } }
console.log(`object with toString: ${object}`)
console.log(`empty: [${""}]`, `${1}${2}${3}`)

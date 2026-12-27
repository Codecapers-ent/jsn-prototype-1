// Behaviour: console as an async iterator, and console.write
//
// Reads the lines of an empty standard input, and writes without a newline.
//

console.write("a", "b", "\n")
let count = 0
for await (const line of console) {
  count++
}
console.log(count)

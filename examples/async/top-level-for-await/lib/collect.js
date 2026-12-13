//
// Runs a for await loop at the top level of the module over an async generator that waits for a
// timer before each value. The values print in order, then the line after the loop, and only then
// does the module finish.
//

//
// Yields each of the numbers after a timer of the same delay, one after another.
//
async function* numbersAfterTimers(numbers) {
  for (const number of numbers) {
    await new Promise((resolve) => {
      setTimeout(resolve, 5)
    })
    yield number
  }
}

export const values = []
export let total = 0

for await (const number of numbersAfterTimers([1, 2, 3])) {
  console.log(`for await got ${number}`)
  values.push(number)
  total += number
}

console.log("the line after the for await loop")

for await (const value of [Promise.resolve("a"), "b", Promise.resolve("c")]) {
  console.log(`for await over an array of promises and values got ${value}`)
}

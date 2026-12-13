//
// Timers and promises together: an await on a timer resumes in a later turn of the event loop,
// and the program ends when no timer or promise work is left.
//

const sleep = (milliseconds, label) =>
  new Promise((resolve) => {
    setTimeout(() => {
      console.log("timer " + label)
      resolve(label)
    }, milliseconds)
  })

console.log("start")
const first = await sleep(20, "A")
console.log("resumed after " + first)
const both = await Promise.all([sleep(150, "B"), sleep(10, "C")])
console.log("resumed after " + both.join(" and "))

let count = 0
await new Promise((resolve) => {
  const interval = setInterval(() => {
    count++
    if (count === 4) {
      clearInterval(interval)
      resolve()
    }
  }, 5)
})
console.log("interval ran " + count + " times")

setTimeout(() => console.log("the program waits for this timer"), 30)
console.log("end of module")

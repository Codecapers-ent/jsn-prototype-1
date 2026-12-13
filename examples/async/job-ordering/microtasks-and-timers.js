//
// Prints the order in which the event loop runs work: the synchronous code first, then every
// microtask (promise callbacks, the steps after each await and queueMicrotask callbacks, all in one
// queue in the order they were queued), and only then the timers, with the microtasks each timer
// queues running before the next timer.
//

console.log("1 synchronous start")

setTimeout(() => {
  console.log("10 first timer of delay 0")
  Promise.resolve().then(() => {
    console.log("11 microtask queued by the first timer runs before the second timer")
  })
  queueMicrotask(() => {
    console.log("12 queueMicrotask from the first timer")
  })
}, 0)

setTimeout(() => {
  console.log("13 second timer of delay 0")
}, 0)

queueMicrotask(() => {
  console.log("4 first queueMicrotask")
})

Promise.resolve()
  .then(() => {
    console.log("5 first then")
  })
  .then(() => {
    console.log("8 second then, queued when the first then returned")
  })

//
// Prints a line before its first await and lines after each await, to show that the code before
// the first await runs synchronously and each await waits one turn of the microtask queue.
//
async function countAwaits() {
  console.log("2 async function body before the first await")
  await undefined
  console.log("6 after the first await")
  await null
  console.log("9 after the second await")
}

countAwaits()

queueMicrotask(() => {
  console.log("7 second queueMicrotask, queued after the first then")
})

console.log("3 synchronous end")

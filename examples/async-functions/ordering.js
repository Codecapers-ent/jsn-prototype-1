//
// Prints the order in which the parts of an async function run against then callbacks,
// queueMicrotask and setTimeout. The body of an async function runs at once up to its first
// await. The rest of it runs as a microtask, in turn with then callbacks and queueMicrotask
// callbacks, and every microtask runs before the next timer.
//

//
// Prints its steps around two awaits.
//
async function worker(name) {
  console.log(`${name}: runs at once until its first await`)
  await undefined
  console.log(`${name}: resumes in a microtask`)
  await new Promise((resolve) => setTimeout(resolve, 0))
  console.log(`${name}: resumes after a timer`)
  return name
}

console.log("1 script starts")

setTimeout(() => {
  console.log("timer A runs after every microtask")
  queueMicrotask(() => {
    console.log("microtask queued by timer A runs before timer B")
  })
  Promise.resolve().then(() => {
    console.log("then queued by timer A runs before timer B")
  })
}, 0)

setTimeout(() => {
  console.log("timer B")
}, 0)

queueMicrotask(() => {
  console.log("queueMicrotask 1")
})

Promise.resolve().then(() => {
  console.log("then 1")
  queueMicrotask(() => {
    console.log("queueMicrotask from then 1 runs in this same turn of microtasks")
  })
})

worker("worker").then((name) => {
  console.log(`${name}: its promise fulfils last of all`)
})

queueMicrotask(() => {
  console.log("queueMicrotask 2")
})

Promise.resolve().then(() => {
  console.log("then 2")
  setTimeout(() => {
    console.log("timer set by then 2 runs after timers A and B")
  }, 0)
})

console.log("2 script ends")

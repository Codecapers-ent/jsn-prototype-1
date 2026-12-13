//
// The order in which promise reactions, queueMicrotask callbacks and await continuations run: all
// synchronous code first, then microtasks in the order they were queued, each queueing more.
//

console.log("script start")

setTimeout(() => console.log("timeout"), 0)

queueMicrotask(() => console.log("microtask 1"))

Promise.resolve()
  .then(() => console.log("promise 1"))
  .then(() => console.log("promise 2"))
  .then(() => console.log("promise 3"))

queueMicrotask(() => {
  console.log("microtask 2")
  queueMicrotask(() => console.log("microtask 2 inner"))
})

async function asyncWork() {
  console.log("async start")
  await undefined
  console.log("after first await")
  await new Promise((resolve) => resolve())
  console.log("after second await")
}
asyncWork()

new Promise((resolve) => {
  console.log("executor runs at once")
  resolve()
}).then(() => console.log("executor promise then"))

const thenable = {
  then(resolve) {
    console.log("thenable then called")
    resolve("thenable value")
  },
}
Promise.resolve(thenable).then((value) => console.log(value))

console.log("script end")

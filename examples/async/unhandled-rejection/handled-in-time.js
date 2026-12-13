//
// Rejects promises and adds their handlers a few microtasks later, while the microtask queue is
// still running. A rejection counts as handled when it has a handler by the time the queue
// empties, so the program ends with exit code 0.
//

const rejected = Promise.reject(new Error("handled a little later"))
console.log("rejected a promise with no handler yet")

Promise.resolve()
  .then(() => {
    console.log("one microtask later, still no handler")
  })
  .then(() => {
    rejected.catch((error) => {
      console.log(`the late handler got: ${error.message}`)
    })
  })

//
// Rejects inside an async function whose caller catches the rejection.
//
async function failAfterAwait() {
  await null
  throw new Error("thrown after an await")
}

failAfterAwait().catch((error) => {
  console.log(`the caller caught: ${error.message}`)
})

const rejectedInTimer = new Promise((resolve, reject) => {
  setTimeout(() => {
    reject(new Error("rejected in a timer"))
  }, 10)
})
rejectedInTimer.then(
  () => {
    console.log("not called")
  },
  (error) => {
    console.log(`the handler added up front got: ${error.message}`)
  },
)

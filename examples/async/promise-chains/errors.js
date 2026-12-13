//
// Sends errors down promise chains: a thrown error or a rejection skips the then callbacks to the
// next catch, a catch that returns recovers the chain, finally runs either way and keeps the
// value unless it throws itself.
//

//
// Returns a promise that rejects with an Error of the message after the delay in milliseconds.
//
function failLater(milliseconds, message) {
  return new Promise((resolve, reject) => {
    setTimeout(() => {
      reject(new Error(message))
    }, milliseconds)
  })
}

Promise.resolve("start")
  .then(() => {
    throw new Error("thrown in a then")
  })
  .then(() => {
    console.log("this then is skipped")
  })
  .catch((error) => {
    console.log(`catch got: ${error.message}`)
    return "recovered"
  })
  .then((value) => {
    console.log(`the chain goes on with: ${value}`)
  })

Promise.reject(new TypeError("rejected at the start"))
  .then(
    () => {
      console.log("not called")
    },
    (error) => {
      console.log(`the second argument of then got a ${error.name}: ${error.message}`)
    },
  )

Promise.resolve("value for finally")
  .finally(() => {
    console.log("finally runs after a fulfilment")
    return "ignored"
  })
  .then((value) => {
    console.log(`finally keeps the value: ${value}`)
  })

Promise.reject(new Error("rejection for finally"))
  .finally(() => {
    console.log("finally runs after a rejection")
  })
  .catch((error) => {
    console.log(`finally keeps the rejection: ${error.message}`)
  })

Promise.resolve("about to be replaced")
  .finally(() => {
    throw new Error("thrown in finally")
  })
  .catch((error) => {
    console.log(`an error thrown in finally replaces the value: ${error.message}`)
  })

failLater(5, "rejected by a timer")
  .catch((error) => {
    console.log(`catch after a timer got: ${error.message}`)
    throw new RangeError("thrown again from catch")
  })
  .catch((error) => {
    console.log(`the next catch got a ${error.name}: ${error.message}`)
  })

const rejectedWithValue = new Promise((resolve, reject) => {
  reject(404)
  resolve("too late")
  reject(500)
})
rejectedWithValue.catch((reason) => {
  console.log(`only the first settlement counts: ${reason}`)
})

const throwingExecutor = new Promise(() => {
  throw new Error("thrown in the executor")
})
throwingExecutor.catch((error) => {
  console.log(`an executor that throws rejects: ${error.message}`)
})

const resolvedWithItself = new Promise((resolve) => {
  setTimeout(() => {
    resolve(resolvedWithItself)
  }, 10)
})
resolvedWithItself.catch((error) => {
  console.log(`resolving a promise with itself rejects with a ${error.name}`)
})

const badThenable = {
  get then() {
    throw new Error("the then getter throws")
  },
}
Promise.resolve(badThenable).catch((error) => {
  console.log(`a thenable whose then getter throws rejects: ${error.message}`)
})

console.log("the synchronous code ends")

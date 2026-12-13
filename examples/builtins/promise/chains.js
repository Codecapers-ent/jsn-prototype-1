//
// Promise chains: then returns a new promise for its callback's result, a thrown error skips to the
// next catch, finally runs either way without changing the value, and a returned promise is
// followed.
//

Promise.resolve(1)
  .then((value) => value + 1)
  .then((value) => {
    console.log("then got " + value)
    throw new Error("broken at " + value)
  })
  .then(() => console.log("skipped"))
  .catch((error) => {
    console.log("catch got " + error.message)
    return "recovered"
  })
  .finally((...received) => {
    console.log("finally receives " + received.length + " arguments")
    return "ignored"
  })
  .then((value) => console.log("after finally " + value))
  .then(() => new Promise((resolve) => resolve("from inner promise")))
  .then((value) => console.log(value))
  .then(() => Promise.reject(new TypeError("inner rejection")))
  .catch((error) => console.log(error.name + ": " + error.message))
  .finally(() => {
    throw new RangeError("finally can throw")
  })
  .catch((error) => console.log(error.name))
  .then(() => console.log("chain done"))

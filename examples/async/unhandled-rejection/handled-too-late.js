//
// Rejects a promise and adds its handler only in a timer. The microtask queue empties first with
// the rejection still unhandled, so the program ends with exit code 1 and the timer never runs.
//

const rejected = Promise.reject(new Error("handled too late"))
console.log("rejected a promise")
setTimeout(() => {
  rejected.catch(() => {
    console.log("this handler is never added")
  })
}, 0)

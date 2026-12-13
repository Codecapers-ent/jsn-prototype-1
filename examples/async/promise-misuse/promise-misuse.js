//
// Shows the errors the Promise built-ins throw when they are misused: calling Promise without
// new, passing it an executor that is not a function or none at all, calling then or finally
// on something that is not a promise, and calling the static methods with a this value that
// is not a constructor. Each line prints a label and the name of the error thrown, not its
// message, since the wording of messages differs between engines. The last line shows that a
// promise resolved with itself is rejected with a TypeError.
//

//
// Runs the given function and prints the label with the name of the error it throws, or a
// note that it threw nothing.
//
function check(label, run) {
  try {
    run()
    console.log(`${label}: no error`)
  } catch (error) {
    console.log(`${label}: ${error.name}`)
  }
}

check("Promise() without new", () => Promise(() => {}))
check("new Promise(42)", () => new Promise(42))
check("new Promise()", () => new Promise())
check("Promise.prototype.then.call({})", () => Promise.prototype.then.call({}))
check("Promise.resolve.call(1)", () => Promise.resolve.call(1))
check("Promise.all.call(1, [])", () => Promise.all.call(1, []))
check("Promise.reject.call(undefined)", () => Promise.reject.call(undefined))
check("Promise.prototype.finally.call(1)", () => Promise.prototype.finally.call(1))

let resolveSelf
const self = new Promise((resolve) => {
  resolveSelf = resolve
})
resolveSelf(self)
self.then(
  () => console.log("promise resolved with itself: fulfilled"),
  (reason) => console.log(`promise resolved with itself: rejected with ${reason.name}`),
)

//
// Passes thenables, objects with a then method that are not promises, to Promise.all,
// Promise.allSettled, Promise.any and Promise.race. Each combinator calls then on every thenable,
// and the results keep the input order even when the thenables settle in another order.
//

//
// Returns a thenable that settles on a timer after the delay in milliseconds, fulfilled with the
// value, or rejected with an Error of the value when fails is true.
//
function thenableAfter(milliseconds, value, fails) {
  return {
    then(onFulfilled, onRejected) {
      setTimeout(() => {
        if (fails) {
          onRejected(new Error(value))
        } else {
          onFulfilled(value)
        }
      }, milliseconds)
    },
  }
}

const all = await Promise.all([thenableAfter(30, "slow"), thenableAfter(10, "fast"), "plain"])
console.log(`Promise.all: ${JSON.stringify(all)}`)

const settled = await Promise.allSettled([
  thenableAfter(20, "kept"),
  thenableAfter(10, "lost", true),
])
for (const entry of settled) {
  const detail = entry.status === "fulfilled" ? entry.value : entry.reason.message
  console.log(`Promise.allSettled: ${entry.status} ${detail}`)
}

const any = await Promise.any([thenableAfter(10, "first failure", true), thenableAfter(20, "won")])
console.log(`Promise.any: ${any}`)

try {
  await Promise.any([thenableAfter(20, "b", true), thenableAfter(10, "a", true)])
} catch (error) {
  const messages = error.errors.map((reason) => reason.message)
  console.log(`Promise.any rejected with ${error.name}: ${JSON.stringify(messages)}`)
}

const race = await Promise.race([thenableAfter(30, "slow"), thenableAfter(10, "fast")])
console.log(`Promise.race: ${race}`)

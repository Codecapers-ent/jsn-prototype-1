//
// Promise.all, allSettled, any and race combine promises. all rejects on the first rejection, any
// fulfils on the first fulfilment and rejects with an AggregateError, and race settles like the
// first promise to settle.
//

const delay = (milliseconds, value, fail = false) =>
  new Promise((resolve, reject) =>
    setTimeout(() => (fail ? reject(new Error(value)) : resolve(value)), milliseconds),
  )

const all = await Promise.all([delay(60, "slow"), delay(10, "fast"), "plain", Promise.resolve(4)])
console.log("all: " + all.join(","))

try {
  await Promise.all([delay(60, "ok"), delay(10, "all failed", true)])
} catch (error) {
  console.log("all rejected: " + error.message)
}

const settled = await Promise.allSettled([delay(10, "kept"), delay(5, "lost", true), 3])
for (const result of settled) {
  console.log(result.status, result.value ?? result.reason.message)
}

console.log(
  "any: " +
    (await Promise.any([
      delay(5, "first fail", true),
      delay(250, "second ok"),
      delay(120, "third ok"),
    ])),
)
try {
  await Promise.any([delay(5, "a", true), Promise.reject(new Error("b"))])
} catch (error) {
  console.log(error.constructor.name, error.errors.map((inner) => inner.message).join(","))
}

console.log("race: " + (await Promise.race([delay(150, "slow"), delay(5, "quick")])))
try {
  await Promise.race([delay(150, "slow"), delay(5, "quick failure", true)])
} catch (error) {
  console.log("race rejected: " + error.message)
}

console.log((await Promise.all([])).length, (await Promise.allSettled([])).length)
try {
  await Promise.any([])
} catch (error) {
  console.log("any of nothing: " + error.constructor.name + " " + error.errors.length)
}
const forever = Promise.race([])
console.log(forever instanceof Promise)

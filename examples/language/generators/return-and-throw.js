// Ends generators early with return and throw, and shows finally blocks running inside them.
function* resource() {
  console.log("  opened")
  try {
    yield 1
    yield 2
    yield 3
  } finally {
    console.log("  closed")
  }
}

const early = resource()
console.log(early.next())
console.log(early.return("stopped"))
console.log(early.next())

for (const value of resource()) {
  if (value === 2) {
    break
  }
}

function* recovering() {
  let attempts = 0
  while (true) {
    try {
      yield `attempt ${attempts}`
    } catch (error) {
      attempts++
      console.log("  generator caught", error.message)
    }
  }
}
const retry = recovering()
console.log(retry.next().value)
console.log(retry.throw(new Error("network down")).value)
console.log(retry.throw(new Error("still down")).value)
console.log(retry.return("gave up"))

const fresh = resource()
try {
  fresh.throw(new Error("thrown before start"))
} catch (error) {
  console.log("a generator that has not started rethrows:", error.message)
}
console.log("and is finished:", fresh.next())

function* finallyYields() {
  try {
    yield "body"
  } finally {
    yield "from finally"
  }
}
const stubborn = finallyYields()
stubborn.next()
console.log(stubborn.return("ignored for now"))
console.log(stubborn.next())

function* selfCall() {
  try {
    console.log(generatorRef.next())
  } catch (error) {
    yield `running generator cannot resume itself: ${error.name}`
  }
}
const generatorRef = selfCall()
console.log(generatorRef.next().value)

//
// Puts try, catch and finally around await: an awaited rejection throws at the await, finally
// runs after a return, a throw and a normal end, finally can await too, a return in finally
// replaces the result, and a rethrown error reaches the caller.
//

//
// Returns a promise that rejects with an Error of the message after one microtask.
//
function failSoon(message) {
  return Promise.reject(new Error(message))
}

//
// Catches the rejection of the awaited promise.
//
async function catchRejection() {
  try {
    await failSoon("lost connection")
    console.log("  not printed")
  } catch (error) {
    console.log("  caught:", error.message)
  }
  return "recovered"
}

//
// Returns from inside try, so finally runs before the promise fulfils.
//
async function returnThroughFinally() {
  try {
    return await Promise.resolve("value from try")
  } finally {
    console.log("  finally runs before the caller sees the value")
  }
}

//
// Awaits inside finally, which delays the rejection until the cleanup ends.
//
async function awaitInFinally() {
  try {
    await failSoon("write failed")
  } finally {
    console.log("  cleanup starts")
    await new Promise((resolve) => setTimeout(resolve, 5))
    console.log("  cleanup ends")
  }
}

//
// Returns from finally, which replaces the error thrown in try.
//
async function returnFromFinally() {
  try {
    throw new Error("thrown away")
  } finally {
    return "finally wins"
  }
}

//
// Catches, logs and rethrows with the first error as the cause.
//
async function rethrow() {
  try {
    await failSoon("disk full")
  } catch (error) {
    throw new Error("save failed", { cause: error })
  }
}

//
// Catches without a binding, and nests one try inside another.
//
async function nested() {
  const steps = []
  try {
    try {
      await failSoon("inner")
    } catch {
      steps.push("inner catch")
      await null
      throw new TypeError("from the inner catch")
    } finally {
      steps.push("inner finally")
    }
  } catch (error) {
    steps.push(`outer catch ${error.name}`)
  } finally {
    steps.push("outer finally")
  }
  return steps.join(", ")
}

//
// Awaits inside a try in a loop and breaks out of the loop, and finally runs for every pass,
// the one that breaks included.
//
async function loopWithFinally() {
  const seen = []
  for (const value of [1, 2, 3, 4]) {
    try {
      if (value === 3) {
        break
      }
      seen.push(await value)
    } finally {
      seen.push(`finally ${value}`)
    }
  }
  return seen.join(", ")
}

//
// Runs each case and prints its outcome.
//
async function main() {
  console.log("catch:")
  console.log("  result:", await catchRejection())
  console.log("return through finally:")
  console.log("  result:", await returnThroughFinally())
  console.log("await in finally:")
  try {
    await awaitInFinally()
  } catch (error) {
    console.log("  the caller sees:", error.message)
  }
  console.log("return from finally:", await returnFromFinally())
  try {
    await rethrow()
  } catch (error) {
    console.log("rethrow:", error.message, "caused by", error.cause.message)
  }
  console.log("nested:", await nested())
  console.log("loop:", await loopWithFinally())
}

main()

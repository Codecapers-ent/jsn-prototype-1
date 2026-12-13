//
// Catches rejections with try and catch around await: an await of a rejected promise throws at
// the await, finally runs after both outcomes, an error thrown in an async function rejects its
// promise, and an error caught in one call does not stop the next.
//

//
// Returns a promise that settles after the delay in milliseconds: it rejects with an Error of the
// message when shouldFail is true and resolves to the message otherwise.
//
function settleLater(milliseconds, message, shouldFail) {
  return new Promise((resolve, reject) => {
    setTimeout(() => {
      if (shouldFail) {
        reject(new Error(message))
      } else {
        resolve(message)
      }
    }, milliseconds)
  })
}

//
// Loads a record by its id. Rejects for an id below zero, so the callers have a failure to catch.
//
async function loadRecord(id) {
  if (id < 0) {
    throw new RangeError(`no record has the id ${id}`)
  }
  const name = await settleLater(5, `record ${id}`, false)
  return {
    id,
    name,
  }
}

//
// Tries each id and prints the record or the error, so one failure leaves the other ids loaded.
//
async function loadEach(ids) {
  for (const id of ids) {
    try {
      const record = await loadRecord(id)
      console.log(`loaded ${record.name}`)
    } catch (error) {
      console.log(`caught ${error.name}: ${error.message}`)
    } finally {
      console.log(`finished id ${id}`)
    }
  }
}

//
// Awaits a rejection inside nested try blocks and rethrows it with more context, so the caller's
// catch sees the wrapped error with the first one as its cause.
//
async function wrapFailure() {
  try {
    try {
      await settleLater(5, "the disk is full", true)
    } finally {
      console.log("the inner finally runs before the outer catch")
    }
  } catch (error) {
    throw new Error("saving failed", {
      cause: error,
    })
  }
}

//
// Returns from inside try, so the finally block runs after the value is chosen and before the
// caller gets it.
//
async function returnThroughFinally() {
  try {
    return await settleLater(5, "value from try", false)
  } finally {
    console.log("finally runs while the function returns")
  }
}

//
// Runs every case in turn.
//
async function main() {
  await loadEach([1, -2, 3])
  try {
    await wrapFailure()
  } catch (error) {
    console.log(`caught "${error.message}" caused by "${error.cause.message}"`)
  }
  console.log(`returned ${await returnThroughFinally()}`)
  const results = await Promise.all([
    loadRecord(-1).catch((error) => `fallback for ${error.name}`),
    loadRecord(7).then((record) => record.name),
  ])
  console.log(`with catch on each promise: ${results.join(" and ")}`)
  const rejected = loadRecord(-5)
  console.log(`an async function that throws returns a ${rejected.constructor.name}`)
  await rejected.catch((error) => {
    console.log(`the throw became a rejection: ${error.message}`)
  })
}

main()

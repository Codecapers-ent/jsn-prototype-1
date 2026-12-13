//
// Retries flaky simulated operations with exponential backoff: each failure waits twice as many
// ticks as the one before it, up to a limit of attempts, and a retry stops at once for an error
// that is marked as permanent.
//

//
// The length of one tick in milliseconds. Every timer of this program has this one delay, so the
// timers run in the order they were set and the output never depends on how busy the machine is.
//
const tickMilliseconds = 10

//
// Waits the number of ticks, one timer after another.
//
async function waitTicks(count) {
  for (let tick = 0; tick < count; tick += 1) {
    await new Promise((resolve) => {
      setTimeout(resolve, tickMilliseconds)
    })
  }
}

//
// An error that retrying cannot fix, so retry gives up at once.
//
class PermanentError extends Error {
  //
  // Creates the error with the message and the name PermanentError.
  //
  constructor(message) {
    super(message)
    this.name = "PermanentError"
  }
}

//
// Calls operation until it resolves, waiting baseTicks, then twice that, and so on between the
// attempts. Rejects with the last error after maxAttempts failures, or at once on a
// PermanentError.
//
async function retry(operation, maxAttempts, baseTicks) {
  let delay = baseTicks
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      const result = await operation(attempt)
      console.log(`  attempt ${attempt} succeeded`)
      return result
    } catch (error) {
      console.log(`  attempt ${attempt} failed: ${error.message}`)
      if (error instanceof PermanentError) {
        throw error
      }
      if (attempt === maxAttempts) {
        throw new Error(`gave up after ${maxAttempts} attempts`, {
          cause: error,
        })
      }
      console.log(`  waiting ${delay * tickMilliseconds} ms`)
      await waitTicks(delay)
      delay *= 2
    }
  }
  throw new RangeError("maxAttempts must be at least 1")
}

//
// Builds an operation that fails until the attempt numbered succeedOn, after a simulated network
// delay of one tick each time.
//
function flakyOperation(succeedOn) {
  return async (attempt) => {
    await waitTicks(1)
    if (attempt < succeedOn) {
      throw new Error(`timeout on attempt ${attempt}`)
    }
    return `response after ${attempt} attempts`
  }
}

//
// Runs the cases in turn, and two retries at the same time to show their waits interleave.
//
async function main() {
  console.log("succeeds on the third attempt:")
  console.log(await retry(flakyOperation(3), 5, 1))

  console.log("never succeeds:")
  try {
    await retry(flakyOperation(10), 3, 1)
  } catch (error) {
    console.log(`${error.message}, last error: ${error.cause.message}`)
  }

  console.log("permanent error:")
  try {
    await retry(
      async () => {
        throw new PermanentError("invalid credentials")
      },
      5,
      1,
    )
  } catch (error) {
    console.log(`stopped with ${error.name}: ${error.message}`)
  }

  console.log("no attempts:")
  try {
    await retry(flakyOperation(1), 0, 1)
  } catch (error) {
    console.log(`${error.name}: ${error.message}`)
  }

  console.log("two retries at once, one with a long backoff and one with a short one:")
  const results = await Promise.all([
    retry(flakyOperation(2), 3, 8).then((result) => `slow retry: ${result}`),
    retry(flakyOperation(3), 3, 1).then((result) => `fast retry: ${result}`),
  ])
  console.log(results.join("\n"))
}

main()

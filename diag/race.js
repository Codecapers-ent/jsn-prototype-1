let events = []
let lines = []
let start = Date.now()
//
// Combines promises that settle on timers with Promise.all, Promise.allSettled, Promise.any and
// Promise.race, including the empty list, plain values among the promises and every way each one
// can end. Where the first to settle decides the result, the timers are set shortest first, so a
// pause of the program between setting two timers can only make the longer one later.
//

//
// Returns a promise that resolves to the value after the delay in milliseconds.
//
function resolveAfter(milliseconds, value) {
  events.push(`set ${value}(${milliseconds}) ${Date.now() - start}`)
  return new Promise((resolve) => {
    setTimeout(() => {
      events.push(`${value} fired ${Date.now() - start}`)
      resolve(value)
    }, milliseconds)
  })
}

//
// Returns a promise that rejects with an Error of the message after the delay in milliseconds.
//
function rejectAfter(milliseconds, message) {
  events.push(`set ${message}(${milliseconds}) ${Date.now() - start}`)
  return new Promise((resolve, reject) => {
    setTimeout(() => {
      events.push(`${message} fired ${Date.now() - start}`)
      reject(new Error(message))
    }, milliseconds)
  })
}

//
// Formats one entry of the array Promise.allSettled resolves to.
//
function describeSettlement(settlement) {
  if (settlement.status === "fulfilled") {
    return `fulfilled with ${settlement.value}`
  }
  return `rejected with ${settlement.reason.message}`
}

//
// Runs each combinator in turn and prints what it settled with.
//
async function main() {
  const console = { log: (line) => { lines.push(String(line)); events.push(`log ${String(line).slice(0, 30)} ${Date.now() - start}`) } }
  const all = await Promise.all([resolveAfter(40, "slow"), resolveAfter(10, "fast"), "plain"])
  console.log(`all keeps the input order: ${all.join(", ")}`)

  try {
    await Promise.all([resolveAfter(60, "late"), rejectAfter(10, "all failed early")])
  } catch (error) {
    console.log(`all rejects with the first rejection: ${error.message}`)
  }

  const settled = await Promise.allSettled([
    resolveAfter(20, "good"),
    rejectAfter(10, "bad"),
    42,
  ])
  for (const settlement of settled) {
    console.log(`allSettled: ${describeSettlement(settlement)}`)
  }

  const any = await Promise.any([
    rejectAfter(10, "first failure"),
    resolveAfter(40, "second wins"),
    resolveAfter(80, "third"),
  ])
  console.log(`any takes the first fulfilment: ${any}`)

  try {
    await Promise.any([rejectAfter(20, "one"), rejectAfter(10, "two")])
  } catch (error) {
    console.log(`any rejects with an ${error.constructor.name} of ${error.errors.length} errors`)
    const messages = error.errors.map((reason) => reason.message)
    console.log(`its errors keep the input order: ${messages.join(", ")}`)
  }

  const hare = resolveAfter(10, "hare")
  const tortoise = resolveAfter(50, "tortoise")
  const race = await Promise.race([tortoise, hare])
  console.log(`race takes the first to settle: ${race}`)

  try {
    const failure = rejectAfter(10, "the race failed")
    await Promise.race([resolveAfter(50, "too slow"), failure])
  } catch (error) {
    console.log(`race rejects when the first to settle rejects: ${error.message}`)
  }

  const inTime = resolveAfter(5, "in time")
  const timeout = rejectAfter(30, "timed out")
  const withTimeout = await Promise.race([inTime, timeout]).catch(
    (error) => error.message,
  )
  console.log(`a race against a timeout: ${withTimeout}`)
  await timeout.catch(() => {
    console.log("the losing timeout still rejects later and is caught")
  })

  console.log(`all of nothing: ${JSON.stringify(await Promise.all([]))}`)
  console.log(`allSettled of nothing: ${JSON.stringify(await Promise.allSettled([]))}`)
  try {
    await Promise.any([])
  } catch (error) {
    console.log(`any of nothing rejects with an ${error.name}`)
  }
  const neverSettles = Promise.race([])
  const fallback = resolveAfter(5, "race of nothing never settles")
  const winner = await Promise.race([neverSettles, fallback])
  console.log(winner)

  const fromSet = await Promise.all(new Set([resolveAfter(5, "set member"), "another"]))
  console.log(`all takes any iterable: ${fromSet.join(", ")}`)
}


let wrong = 0
for (let i = 0; i < 100; i++) {
  events = []
  lines = []
  start = Date.now()
  await main()
  if (!lines.some((line) => line.startsWith("race rejects"))) {
    wrong++
    if (wrong <= 4) console.log(`run ${i}: ${events.join("; ")}`)
  }
}
console.log(`wrong: ${wrong} of 100`)

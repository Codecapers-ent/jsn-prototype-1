// Repeats the race of combinators.js that loses its rejection on Windows now and then, and logs
// when each timer was set and when it fired in every run whose outcome is wrong.
const start = Date.now()
const now = () => Date.now() - start
function resolveAfter(ms, value, log) {
  log.push(`set ${value}(${ms}) ${now()}`)
  return new Promise((resolve) => setTimeout(() => { log.push(`${value} fired ${now()}`); resolve(value) }, ms))
}
function rejectAfter(ms, value, log) {
  log.push(`set ${value}(${ms}) ${now()}`)
  return new Promise((resolve, reject) => setTimeout(() => { log.push(`${value} fired ${now()}`); reject(new Error(value)) }, ms))
}
let wrong = 0
for (let i = 0; i < 300; i++) {
  const log = []
  try {
    await Promise.any([rejectAfter(20, "one", log), rejectAfter(10, "two", log)])
  } catch {}
  const hare = resolveAfter(10, "hare", log)
  const tortoise = resolveAfter(50, "tortoise", log)
  await Promise.race([tortoise, hare])
  let outcome
  try {
    const failure = rejectAfter(10, "failure", log)
    outcome = await Promise.race([resolveAfter(50, "too slow", log), failure])
  } catch (error) {
    outcome = "rejected"
  }
  log.push(`settled ${now()}`)
  if (outcome !== "rejected") {
    wrong++
    if (wrong <= 5) console.log(`run ${i}: ${outcome}: ${log.join("; ")}`)
  }
}
console.log(`wrong outcomes: ${wrong} of 300`)

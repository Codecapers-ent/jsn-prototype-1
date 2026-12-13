//
// Runs the same three jobs one after another and then all at once, and prints when each starts
// and ends. Awaited one by one, each job starts after the last one ends. Started together and
// awaited with Promise.all, they all start first and end in the order of their delays, while the
// results keep the order of the jobs.
//

//
// Resolves with the value after the delay in milliseconds.
//
function wait(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => resolve(value), milliseconds)
  })
}

//
// Prints the start and the end of a job that takes the delay in milliseconds, and returns the
// name in capitals.
//
async function job(name, milliseconds) {
  console.log(`  start ${name}`)
  const result = await wait(milliseconds, name.toUpperCase())
  console.log(`  end ${name}`)
  return result
}

//
// The jobs, each with its delay. The delays lie hundreds of milliseconds apart, so the order in
// which they end never depends on how fast the machine runs.
//
const jobs = [
  ["slow", 400],
  ["fast", 1],
  ["medium", 200],
]

//
// Runs the jobs one after another and then all at once.
//
async function main() {
  console.log("sequential:")
  const sequential = []
  for (const [name, milliseconds] of jobs) {
    sequential.push(await job(name, milliseconds))
  }
  console.log("sequential results:", sequential.join(" "))

  console.log("parallel:")
  const parallel = await Promise.all(jobs.map(([name, milliseconds]) => job(name, milliseconds)))
  console.log("parallel results:", parallel.join(" "))

  console.log("started first, awaited later:")
  const first = job("first", 200)
  const second = job("second", 1)
  console.log("  both started")
  console.log("  awaited:", await first, await second)

  console.log("race:")
  const winner = await Promise.race([job("tortoise", 300), job("hare", 1)])
  console.log("race winner:", winner)
}

main()

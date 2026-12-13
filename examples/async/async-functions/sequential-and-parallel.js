//
// Awaits simulated slow jobs one after another and all at once. The sequential version starts
// each job after the one before it ends, and the parallel version starts every job first and then
// awaits them, so every job starts before the first one ends. The parallel jobs start shortest
// first, so a pause of the program between two starts can only make the longer job later.
//

//
// Starts a job that prints when it starts and when it ends and resolves to its result, so the
// lines show which jobs overlap.
//
function startJob(name, milliseconds) {
  console.log(`  start ${name}`)
  return new Promise((resolve) => {
    setTimeout(() => {
      console.log(`  end ${name}`)
      resolve(`${name} result`)
    }, milliseconds)
  })
}

//
// Runs the jobs one at a time and returns their results in order.
//
async function runSequentially() {
  const first = await startJob("A", 60)
  const second = await startJob("B", 20)
  const third = await startJob("C", 40)
  return [first, second, third]
}

//
// Starts every job before awaiting any, and returns their results in the order they were started.
//
async function runInParallel() {
  const first = startJob("A", 30)
  const second = startJob("B", 60)
  const third = startJob("C", 90)
  return [await first, await second, await third]
}

//
// Awaits the jobs of an array in a loop, one at a time, adding up the lengths of their results.
//
async function sumResultLengths(names) {
  let total = 0
  for (const name of names) {
    const result = await startJob(name, 10)
    total += result.length
  }
  return total
}

//
// Runs the three ways in turn and prints what each returned.
//
async function main() {
  console.log("sequential:")
  const sequential = await runSequentially()
  console.log(`sequential results: ${sequential.join(", ")}`)
  console.log("parallel:")
  const parallel = await runInParallel()
  console.log(`parallel results: ${parallel.join(", ")}`)
  console.log("loop:")
  const total = await sumResultLengths(["x", "yy", "zzz"])
  console.log(`loop total length: ${total}`)
  return "main finished"
}

main().then((message) => {
  console.log(message)
})
console.log("main returned a promise and the synchronous code goes on")

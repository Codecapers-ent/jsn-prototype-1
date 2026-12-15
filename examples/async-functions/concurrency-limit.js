//
// Runs a list of jobs with at most two running at once. Each worker is an async function that
// takes the next job from a shared queue whenever it finishes one, so the work stays spread over
// the workers without a lock, because only one function runs at a time between awaits.
//

//
// Resolves after the delay in milliseconds.
//
function wait(milliseconds) {
  return new Promise((resolve) => {
    setTimeout(resolve, milliseconds)
  })
}

//
// Runs every job with at most limit of them at once, and returns the results in the order of the
// jobs.
//
async function runAll(jobs, limit) {
  const results = new Array(jobs.length)
  let next = 0
  let running = 0
  let mostRunning = 0

  //
  // Takes jobs from the queue until none is left.
  //
  async function worker(id) {
    while (next < jobs.length) {
      const index = next
      next += 1
      running += 1
      mostRunning = Math.max(mostRunning, running)
      console.log(`worker ${id} starts ${jobs[index].name}`)
      results[index] = await jobs[index].run()
      running -= 1
      console.log(`worker ${id} ends ${jobs[index].name}`)
    }
  }

  const workers = []
  for (let id = 1; id <= limit; id += 1) {
    workers.push(worker(id))
  }
  await Promise.all(workers)
  console.log("most jobs running at once:", mostRunning)
  return results
}

//
// Makes a job that waits the delay in milliseconds and returns its name in capitals. Worker 2 runs
// resize, compress and upload one after another while worker 1 waits on download, and each of
// those timers starts only when the one before it fires, so a stall on a loaded machine pushes the
// whole chain later. Download waits well over a second longer than the chain, so the chain still
// ends first and the order the jobs end in never depends on how fast the machine runs.
//
function makeJob(name, milliseconds) {
  return {
    name,
    run: async () => {
      await wait(milliseconds)
      return name.toUpperCase()
    },
  }
}

const jobs = [
  makeJob("download", 2000),
  makeJob("resize", 200),
  makeJob("compress", 200),
  makeJob("upload", 1),
]

runAll(jobs, 2).then((results) => {
  console.log("results:", results.join(" "))
})

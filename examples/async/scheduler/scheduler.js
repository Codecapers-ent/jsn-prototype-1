//
// Simulates a cooperative task scheduler. Tasks are async functions with a priority. The
// scheduler runs at most a fixed number at once, always starts the waiting task of the highest
// priority next, and each task yields back by awaiting timers of its own. The order of the lines
// follows from the number of ticks each task waits.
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
// Runs submitted tasks with at most `limit` running at once. Waiting tasks start in order of
// priority, highest first, and in the order they were submitted when the priorities are equal.
//
class Scheduler {
  //
  // The tasks that have not started: entries of name, priority, run function, submission number
  // and the resolve and reject functions of the promise submit returned.
  //
  #waiting = []

  //
  // How many tasks are running now.
  //
  #running = 0

  //
  // The most tasks that may run at once.
  //
  #limit

  //
  // Counts submissions, so equal priorities keep their submission order.
  //
  #submitted = 0

  //
  // The names of the tasks in the order they finished, for the report at the end.
  //
  finished = []

  //
  // Creates a scheduler that runs at most `limit` tasks at once.
  //
  constructor(limit) {
    this.#limit = limit
  }

  //
  // Queues the task and returns a promise of its result, starting it at once when there is room.
  //
  submit(name, priority, run) {
    return new Promise((resolve, reject) => {
      this.#submitted += 1
      this.#waiting.push({
        name,
        priority,
        run,
        order: this.#submitted,
        resolve,
        reject,
      })
      this.#startWaiting()
    })
  }

  //
  // Starts waiting tasks while there is room, highest priority first.
  //
  #startWaiting() {
    while (this.#running < this.#limit && this.#waiting.length > 0) {
      this.#waiting.sort((left, right) => {
        if (left.priority !== right.priority) {
          return right.priority - left.priority
        }
        return left.order - right.order
      })
      const task = this.#waiting.shift()
      this.#running += 1
      console.log(`start ${task.name} (priority ${task.priority})`)
      this.#runTask(task)
    }
  }

  //
  // Runs one task, settles its promise and starts the next waiting task when it ends.
  //
  async #runTask(task) {
    try {
      const result = await task.run()
      console.log(`done ${task.name}`)
      task.resolve(result)
    } catch (error) {
      console.log(`failed ${task.name}: ${error.message}`)
      task.reject(error)
    } finally {
      this.finished.push(task.name)
      this.#running -= 1
      this.#startWaiting()
    }
  }
}

//
// Builds a task that works in steps, each the given number of ticks long, printing a line per step,
// and returns the number of steps.
//
function steppedTask(name, stepTicks) {
  return async () => {
    for (const [index, ticks] of stepTicks.entries()) {
      await waitTicks(ticks)
      console.log(`  ${name} step ${index + 1}`)
    }
    return stepTicks.length
  }
}

//
// Submits a mix of tasks and prints the results.
//
async function main() {
  const scheduler = new Scheduler(2)
  const results = [
    scheduler.submit("download", 1, steppedTask("download", [5, 5])),
    scheduler.submit("index", 1, steppedTask("index", [2])),
    scheduler.submit("backup", 0, steppedTask("backup", [1])),
    scheduler.submit("alert", 5, steppedTask("alert", [1])),
    scheduler.submit(
      "broken",
      3,
      async () => {
        await waitTicks(1)
        throw new Error("disk not found")
      },
    ),
    scheduler.submit("report", 3, steppedTask("report", [2, 2])),
  ]
  const settled = await Promise.allSettled(results)
  for (const [index, outcome] of settled.entries()) {
    if (outcome.status === "fulfilled") {
      console.log(`task ${index + 1} returned ${outcome.value}`)
    } else {
      console.log(`task ${index + 1} rejected with ${outcome.reason.message}`)
    }
  }
  console.log(`finish order: ${scheduler.finished.join(", ")}`)
}

main()

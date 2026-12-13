//
// Drives asynchronous work with plain generators: a runner resumes a generator with the value of
// each promise it yields and throws rejections back into it, the way async functions work. A
// second generator acts as a state machine that timers step through.
//

//
// Returns a promise that resolves to the value after the delay in milliseconds.
//
function resolveAfter(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => {
      resolve(value)
    }, milliseconds)
  })
}

//
// Runs the generator returned by makeGenerator to the end: each yielded promise is awaited and its
// value sent back in with next, and each rejection thrown back in with throw. Returns a promise of
// the generator's return value.
//
function run(makeGenerator) {
  return new Promise((resolve, reject) => {
    const generator = makeGenerator()

    //
    // Moves the generator one step with the given method and value, and schedules the next step
    // when it yields.
    //
    function step(method, input) {
      let result
      try {
        result = generator[method](input)
      } catch (error) {
        reject(error)
        return
      }
      if (result.done) {
        resolve(result.value)
        return
      }
      Promise.resolve(result.value).then(
        (value) => {
          step("next", value)
        },
        (error) => {
          step("throw", error)
        },
      )
    }

    step("next", undefined)
  })
}

//
// Loads a user and their orders with yields in place of awaits, and recovers from a failed load.
//
function* loadDashboard() {
  const user = yield resolveAfter(10, "ada")
  console.log(`loaded user ${user}`)
  const [messages, orders] = yield Promise.all([
    resolveAfter(5, ["hi"]),
    resolveAfter(20, ["order 1", "order 2"]),
  ])
  console.log(`loaded ${orders.length} orders and ${messages.length} message`)
  let settings
  try {
    settings = yield Promise.reject(new Error("settings service down"))
  } catch (error) {
    console.log(`recovered from: ${error.message}`)
    settings = "defaults"
  }
  const plain = yield "a plain value"
  console.log(`a plain value comes back as it is: ${plain}`)
  return `${user} has ${orders.join(" and ")} with ${settings} settings`
}

//
// Steps a traffic light through its states forever. Each next call returns how long to stay in
// the state now shown.
//
function* trafficLight() {
  while (true) {
    console.log("light: red")
    yield 30
    console.log("light: green")
    yield 20
    console.log("light: amber")
    yield 10
  }
}

//
// Steps the light with timers for the given number of changes, then stops it with return.
//
function runLight(changes) {
  return new Promise((resolve) => {
    const light = trafficLight()
    let remaining = changes

    //
    // Moves to the next state and sets a timer for how long it lasts.
    //
    function change() {
      const { value } = light.next()
      remaining -= 1
      if (remaining === 0) {
        light.return()
        resolve()
        return
      }
      setTimeout(change, value)
    }

    change()
  })
}

//
// Runs the dashboard, a generator that throws, and the traffic light.
//
async function main() {
  console.log(await run(loadDashboard))
  try {
    await run(function* failing() {
      yield resolveAfter(5, "first")
      throw new Error("the generator threw")
    })
  } catch (error) {
    console.log(`the runner rejected with: ${error.message}`)
  }
  await runLight(5)
  console.log("the light stopped")
}

main()

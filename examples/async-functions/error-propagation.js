//
// Passes an error up through several levels of async functions. Each level's finally runs on the
// way up, a level can catch the error and throw a new one with the first as its cause, and the
// top level prints the whole chain of causes.
//

//
// Reads a setting, and rejects after a wait when the name is not in the store.
//
async function readSetting(name) {
  console.log(`    readSetting ${name}`)
  await new Promise((resolve) => setTimeout(resolve, 1))
  const store = { port: "8080", host: "localhost" }
  if (!(name in store)) {
    throw new Error(`no setting named ${name}`)
  }
  return store[name]
}

//
// Reads every setting of the names, one after another.
//
async function readSettings(names) {
  console.log("  readSettings starts")
  try {
    const values = []
    for (const name of names) {
      values.push(await readSetting(name))
    }
    return values
  } finally {
    console.log("  readSettings finally")
  }
}

//
// Reads the settings and wraps any failure in an error of its own with the failure as the cause.
//
async function loadConfig(names) {
  console.log(" loadConfig starts")
  try {
    return await readSettings(names)
  } catch (error) {
    throw new Error("could not load the config", { cause: error })
  } finally {
    console.log(" loadConfig finally")
  }
}

//
// A custom error class for the top level.
//
class StartupError extends Error {
  //
  // Names the service that failed to start.
  //
  constructor(service, options) {
    super(`${service} did not start`, options)
    this.name = "StartupError"
  }
}

//
// Starts a service with its config, or throws a StartupError caused by the config failure.
//
async function startService(service, names) {
  console.log(`startService ${service}`)
  const config = await loadConfig(names).catch((error) => {
    throw new StartupError(service, { cause: error })
  })
  return `${service} listens on ${config.join(":")}`
}

//
// Prints the error and each cause under it.
//
function printChain(error) {
  let depth = 0
  for (let current = error; current !== undefined; current = current.cause) {
    console.log(`${"  ".repeat(depth)}${current.name}: ${current.message}`)
    depth += 1
  }
}

//
// Starts one service that works and one that fails, and prints the outcome of each.
//
async function main() {
  console.log(await startService("web", ["host", "port"]))
  try {
    await startService("mail", ["host", "smtp", "port"])
  } catch (error) {
    console.log("caught at the top:", error instanceof StartupError)
    printChain(error)
  }

  const outcomes = await Promise.allSettled([
    startService("queue", ["port"]),
    startService("cache", ["memory"]),
  ])
  for (const outcome of outcomes) {
    if (outcome.status === "fulfilled") {
      console.log("settled:", outcome.value)
    } else {
      console.log("settled:", outcome.reason.message, "<-", outcome.reason.cause.cause.message)
    }
  }
}

main()

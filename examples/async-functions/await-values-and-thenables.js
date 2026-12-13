//
// Awaits values that are not native promises: numbers, strings, undefined, null, objects,
// functions, and thenables, objects with a then method that resolve, reject, resolve later,
// resolve with another thenable or throw. Await treats a plain value as a fulfilled promise and
// calls the then method of a thenable to learn its value.
//

//
// A thenable that resolves with the value at once.
//
function resolvingThenable(value) {
  return {
    then(resolve) {
      console.log(`  then called for ${value}`)
      resolve(value)
    },
  }
}

//
// Awaits each kind of value and prints what it gave.
//
async function main() {
  console.log("number:", await 42)
  console.log("string:", await "text")
  console.log("undefined:", await undefined)
  console.log("null:", await null)
  const record = { id: 7 }
  console.log("same object:", (await record) === record)
  const plainFunction = () => "called"
  console.log("function:", (await plainFunction)())
  console.log("expression:", await (1 + 2), (await 10) * 2)

  console.log("thenable:", await resolvingThenable("ready"))

  const rejecting = {
    then(resolve, reject) {
      reject(new Error("thenable refused"))
    },
  }
  try {
    await rejecting
  } catch (error) {
    console.log("rejecting thenable:", error.message)
  }

  const throwing = {
    then() {
      throw new Error("then threw")
    },
  }
  try {
    await throwing
  } catch (error) {
    console.log("throwing thenable:", error.message)
  }

  const delayed = {
    then(resolve) {
      setTimeout(() => resolve("after a timer"), 5)
    },
  }
  console.log("delayed thenable:", await delayed)

  const nested = {
    then(resolve) {
      resolve(resolvingThenable("inner value"))
    },
  }
  console.log("thenable of a thenable:", await nested)

  const settlesTwice = {
    then(resolve, reject) {
      resolve("first")
      resolve("second")
      reject(new Error("too late"))
    },
  }
  console.log("only the first call counts:", await settlesTwice)

  let reads = 0
  const counted = {
    get then() {
      reads += 1
      return undefined
    },
  }
  const value = await counted
  console.log("then that is not a function:", value === counted, "read", reads, "time")

  class Lazy {
    //
    // Holds the value the then method resolves with.
    //
    constructor(value) {
      this.value = value
    }

    //
    // Resolves with the value twice over.
    //
    then(resolve) {
      resolve(this.value * 2)
    }
  }
  console.log("class with a then method:", await new Lazy(21))
  console.log("Promise.resolve of a thenable:", await Promise.resolve(resolvingThenable("adopted")))
}

main()

//
// async functions return promises, await suspends until a promise settles, and try and catch
// around await catch rejections. Top-level await in a module waits before the next statement.
//

async function add(a, b) {
  return a + b
}
console.log(add(1, 2) instanceof Promise)
console.log(await add(1, 2))

async function fails() {
  throw new Error("async failure")
}
try {
  await fails()
} catch (error) {
  console.log("caught " + error.message)
}

const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds))

async function worker(name, milliseconds) {
  await sleep(milliseconds)
  console.log(name + " done")
  return name
}
const results = await Promise.all([worker("slow", 210), worker("fast", 10), worker("medium", 110)])
console.log(results.join(","))

let sequence = ""
for (const name of ["a", "b", "c"]) {
  sequence += await Promise.resolve(name)
}
console.log(sequence)

const arrow = async (value) => (await value) * 2
console.log(await arrow(Promise.resolve(21)))

class Account {
  #balance = 0
  async deposit(amount) {
    await null
    this.#balance += amount
    return this.#balance
  }
}
const account = new Account()
console.log(await account.deposit(5), await account.deposit(7))

console.log(await 42, await { then: (resolve) => resolve("thenable") })

async function* countTo(limit) {
  for (let index = 1; index <= limit; index++) {
    await sleep(1)
    yield index
  }
}
const counted = []
for await (const value of countTo(3)) {
  counted.push(value)
}
console.log(counted.join(","))

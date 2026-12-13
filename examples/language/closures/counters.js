// Makes counters whose state lives in closures, each with its own private count.
function makeCounter(start = 0, step = 1) {
  let count = start
  return {
    increment() {
      count += step
      return count
    },
    decrement() {
      count -= step
      return count
    },
    get value() {
      return count
    },
  }
}

const byOne = makeCounter()
const byTen = makeCounter(100, 10)
byOne.increment()
byOne.increment()
byTen.increment()
byOne.decrement()
console.log(byOne.value, byTen.value)
console.log("count is private:", byOne.count)

function makeIdGenerator(prefix) {
  let next = 1
  return () => `${prefix}-${next++}`
}
const userIds = makeIdGenerator("user")
const orderIds = makeIdGenerator("order")
console.log(userIds(), userIds(), orderIds(), userIds())

function once(action) {
  let done = false
  let result
  return (...args) => {
    if (!done) {
      done = true
      result = action(...args)
    }
    return result
  }
}
const initialize = once(name => {
  console.log("initializing", name)
  return name.length
})
console.log(initialize("database"), initialize("ignored"))

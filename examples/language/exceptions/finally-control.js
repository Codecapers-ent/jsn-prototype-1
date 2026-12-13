// Shows finally overriding return and throw, and finally running for break and continue.
function returnOverridden() {
  try {
    return "from try"
  } finally {
    return "from finally"
  }
}
console.log(returnOverridden())

function throwSwallowed() {
  try {
    throw new Error("lost")
  } finally {
    return "finally returned, so the error is dropped"
  }
}
console.log(throwSwallowed())

function throwReplaced() {
  try {
    try {
      throw new Error("first")
    } finally {
      throw new Error("second")
    }
  } catch (error) {
    return `caught ${error.message}`
  }
}
console.log(throwReplaced())

function returnValueKept() {
  let value = "original"
  try {
    return value
  } finally {
    value = "changed in finally"
  }
}
console.log(returnValueKept())

const log = []
for (let index = 0; index < 4; index++) {
  try {
    if (index === 1) {
      continue
    }
    if (index === 3) {
      break
    }
    log.push(`body ${index}`)
  } finally {
    log.push(`finally ${index}`)
  }
}
console.log(log.join(", "))

function breakOverridesReturn() {
  for (const value of [1]) {
    try {
      return "returned"
    } finally {
      break
    }
  }
  return "the break in finally won"
}
console.log(breakOverridesReturn())

function nestedFinally() {
  const order = []
  outer: try {
    try {
      order.push("inner")
      break outer
    } finally {
      order.push("inner finally")
    }
  } finally {
    order.push("outer finally")
  }
  order.push("after")
  return order.join(" > ")
}
console.log(nestedFinally())

function countFinallyRuns() {
  let runs = 0
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      if (attempt < 2) {
        throw new Error(`attempt ${attempt}`)
      }
      return `succeeded on attempt ${attempt}, finally ran ${runs + 1} times`
    } catch (error) {
      continue
    } finally {
      runs++
    }
  }
}
console.log(countFinallyRuns())

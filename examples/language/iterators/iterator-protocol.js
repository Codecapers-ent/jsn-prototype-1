// Shows that for-of calls return on an iterator when the loop ends early, by break, return or throw.
function tracked(label) {
  let position = 0
  return {
    [Symbol.iterator]() {
      return this
    },
    next() {
      position++
      return { value: position, done: position > 5 }
    },
    return() {
      console.log(`${label}: return called at ${position}`)
      return { done: true }
    },
  }
}

for (const value of tracked("break")) {
  if (value === 2) {
    break
  }
}

function findFirstEven() {
  for (const value of tracked("return")) {
    if (value % 2 === 0) {
      return value
    }
  }
}
console.log("found", findFirstEven())

try {
  for (const value of tracked("throw")) {
    if (value === 3) {
      throw new Error("stop at 3")
    }
  }
} catch (error) {
  console.log("caught", error.message)
}

for (const value of tracked("completed")) {
}
console.log("a loop that runs to the end does not call return")

const [onlyOne] = tracked("destructuring")
console.log("destructured", onlyOne)

outer: for (const outerValue of tracked("outer")) {
  for (const innerValue of tracked("inner")) {
    if (innerValue === 2) {
      continue outer
    }
    if (outerValue === 2) {
      break outer
    }
  }
}

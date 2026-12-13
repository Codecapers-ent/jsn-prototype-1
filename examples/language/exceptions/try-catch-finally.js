// Throws and catches errors, runs finally blocks and shows the order everything happens in.
function divide(dividend, divisor) {
  if (divisor === 0) {
    throw new RangeError("cannot divide by zero")
  }
  return dividend / divisor
}

for (const divisor of [4, 0]) {
  try {
    console.log("result:", divide(12, divisor))
  } catch (error) {
    console.log("caught", error.name, "with message", error.message)
  } finally {
    console.log("finally runs for divisor", divisor)
  }
}

try {
  throw "a plain string"
} catch (thrown) {
  console.log("any value can be thrown:", typeof thrown, thrown)
}

try {
  throw { code: 42 }
} catch ({ code }) {
  console.log("thrown object code:", code)
}

try {
  null.property
} catch {
  console.log("catch without a binding")
}

const steps = []
try {
  steps.push("try")
} finally {
  steps.push("finally without catch")
}
console.log(steps.join(" -> "))

function cleanupOrder() {
  const order = []
  try {
    try {
      order.push("inner try")
      throw new Error("inner")
    } finally {
      order.push("inner finally")
    }
  } catch (error) {
    order.push(`outer catch ${error.message}`)
  } finally {
    order.push("outer finally")
  }
  return order.join(", ")
}
console.log(cleanupOrder())

const error = new Error("with a cause", { cause: "the cause" })
console.log(error.message, "|", error.cause, "|", error instanceof Error)
console.log(String(new TypeError("bad type")), "|", new Error().message === "")

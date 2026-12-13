// Shows that unbounded recursion throws a RangeError that a catch block can handle, and that the
// program carries on normally afterwards: the stack is unwound and ordinary recursion still works.
function grow() {
  return grow() + 1
}

let caught = null
try {
  grow()
  console.log("not reached")
} catch (error) {
  caught = error
}
console.log("caught:", caught !== null)
console.log("instanceof RangeError:", caught instanceof RangeError)
console.log("instanceof Error:", caught instanceof Error)
console.log("name:", caught.name)

function sumTo(count) {
  return count === 0 ? 0 : count + sumTo(count - 1)
}
console.log("sumTo(100) after the overflow:", sumTo(100))

function grows(label, log) {
  try {
    return grows(label, log)
  } finally {
    if (log.length === 0) {
      log.push(`finally ran in ${label}`)
    }
  }
}
const log = []
try {
  grows("grows", log)
} catch (error) {
  console.log("second overflow:", error.name, "|", log.join(", "))
}

const overflowing = {
  get value() {
    return this.value
  },
}
try {
  overflowing.value
} catch (error) {
  console.log("getter calling itself:", error instanceof RangeError)
}

console.log("the program carries on:", [1, 2, 3].map(value => value * 2).join(" "))

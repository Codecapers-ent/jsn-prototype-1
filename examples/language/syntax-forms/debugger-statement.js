// Runs `debugger` statements at the top level, inside a function, inside a loop, in both branches of an if and in try and catch blocks. With no debugger attached the program runs on past each one, so the values and the loop count match a program without them.
console.log("before")
debugger

function addOne(value) {
  debugger
  return value + 1
}
console.log("addOne(41):", addOne(41))

let count = 0
for (let i = 0; i < 3; i++) {
  debugger
  count++
}
console.log("loop count:", count)

const label = (() => {
  if (count === 3) debugger
  else debugger
  return "both branches of an if can hold a debugger statement"
})()
console.log(label)

try {
  debugger
  throw new Error("thrown after a debugger statement")
} catch (error) {
  debugger
  console.log("caught:", error.message)
}
console.log("after")

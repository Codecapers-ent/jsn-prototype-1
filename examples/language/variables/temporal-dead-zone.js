// Catches the ReferenceError a let binding throws when it is read before its declaration runs.
function makeGreeting(useEarly) {
  if (useEarly) {
    try {
      return greeting + "!"
    } catch (error) {
      return `caught ${error.name}`
    }
  }
  let greeting = "hello"
  return greeting + "!"
}
console.log(makeGreeting(false))

let value = "outer"
{
  try {
    console.log(value)
  } catch (error) {
    console.log("inner block value is in its dead zone:", error.name)
  }
  let value = "inner"
  console.log(value)
}
console.log(value)

try {
  let selfReference = selfReference + 1
  console.log(selfReference)
} catch (error) {
  console.log("using a let in its own initializer throws", error.name)
}

function defaultsSeeEarlierParameters(first, second = first * 2) {
  return [first, second]
}
console.log(defaultsSeeEarlierParameters(4))
try {
  ;(function (first = second, second = 1) {
    return first
  })()
} catch (error) {
  console.log("a later parameter in an earlier default throws", error.name)
}

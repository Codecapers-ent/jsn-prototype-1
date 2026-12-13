// Uses switch with fall-through, default in the middle, strict matching and expressions as cases.
function dayType(day) {
  switch (day) {
    case "Saturday":
    case "Sunday":
      return "weekend"
    case "Friday":
      return "almost weekend"
    default:
      return "weekday"
  }
}
for (const day of ["Monday", "Friday", "Sunday"]) {
  console.log(day, dayType(day))
}

function fallThrough(start) {
  const steps = []
  switch (start) {
    case 1:
      steps.push("one")
    case 2:
      steps.push("two")
    case 3:
      steps.push("three")
      break
    case 4:
      steps.push("four")
  }
  return steps.join(" ")
}
console.log(fallThrough(1), "|", fallThrough(2), "|", fallThrough(4), "|", fallThrough(9))

function defaultInMiddle(value) {
  const steps = []
  switch (value) {
    case "a":
      steps.push("a")
    default:
      steps.push("default")
    case "b":
      steps.push("b")
  }
  return steps.join(",")
}
console.log(defaultInMiddle("a"), defaultInMiddle("b"), defaultInMiddle("z"))

function strictMatch(value) {
  switch (value) {
    case 1:
      return "number one"
    case "1":
      return "string one"
    case NaN:
      return "never matches NaN"
    default:
      return "no match"
  }
}
console.log(strictMatch(1), strictMatch("1"), strictMatch(NaN))

function grade(score) {
  switch (true) {
    case score >= 90:
      return "A"
    case score >= 80:
      return "B"
    default:
      return "C"
  }
}
console.log(grade(95), grade(85), grade(50))

const evaluated = []
function caseValue(value) {
  evaluated.push(value)
  return value
}
switch (3) {
  case caseValue(1):
  case caseValue(2):
  case caseValue(3):
  case caseValue(4):
    break
}
console.log("cases evaluated until a match:", evaluated.join(","))

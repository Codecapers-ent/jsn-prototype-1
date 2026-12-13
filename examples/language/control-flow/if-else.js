// Classifies years and temperatures with if, else if and else chains.
function isLeapYear(year) {
  if (year % 400 === 0) {
    return true
  } else if (year % 100 === 0) {
    return false
  } else if (year % 4 === 0) {
    return true
  } else {
    return false
  }
}
for (const year of [1900, 2000, 2023, 2024]) {
  console.log(year, isLeapYear(year) ? "leap" : "common")
}

function describeTemperature(celsius) {
  let description
  if (celsius < 0) description = "freezing"
  else if (celsius < 15) description = "cold"
  else if (celsius < 25) description = "mild"
  else description = "hot"
  return description
}
console.log([-5, 10, 20, 30].map(describeTemperature).join(", "))

function nestedChecks(user) {
  if (user) {
    if (user.isAdmin) {
      return "admin"
    }
    if (user.age >= 18) {
      return "adult"
    }
    return "minor"
  }
  return "nobody"
}
console.log(nestedChecks({ isAdmin: true }), nestedChecks({ age: 30 }), nestedChecks({ age: 9 }), nestedChecks(null))

if (0) console.log("never")
if ("") {
  console.log("never")
} else console.log("empty string is falsy")

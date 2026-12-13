// Catches errors, adds context and rethrows them through several layers of calls.
function parseAge(text) {
  const age = Number(text)
  if (Number.isNaN(age)) {
    throw new TypeError(`"${text}" is not a number`)
  }
  return age
}

function loadPerson(record) {
  try {
    return { name: record.name, age: parseAge(record.age) }
  } catch (error) {
    throw new Error(`could not load ${record.name}`, { cause: error })
  }
}

function loadAll(records) {
  const people = []
  for (const record of records) {
    try {
      people.push(loadPerson(record))
    } catch (error) {
      console.log(error.message, "because", error.cause.message)
    }
  }
  return people
}
const people = loadAll([{ name: "Ida", age: "40" }, { name: "Max", age: "forty" }, { name: "Uma", age: "7" }])
console.log(people.map(person => `${person.name}:${person.age}`).join(" "))

function onlyHandleTypeErrors(action) {
  try {
    action()
  } catch (error) {
    if (!(error instanceof TypeError)) {
      throw error
    }
    console.log("handled the TypeError")
  }
}
onlyHandleTypeErrors(() => null.value)
try {
  onlyHandleTypeErrors(() => {
    throw new RangeError("out of range")
  })
} catch (error) {
  console.log("rethrown and caught outside:", error.name, error.message)
}

function depth(level) {
  if (level === 0) {
    throw new Error("bottom")
  }
  try {
    depth(level - 1)
  } catch (error) {
    error.message += ` < ${level}`
    throw error
  }
}
try {
  depth(4)
} catch (error) {
  console.log(error.message)
}

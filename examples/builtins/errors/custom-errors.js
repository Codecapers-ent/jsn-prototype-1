//
// Error subclasses: a class that extends Error keeps instanceof, the name it sets and extra
// fields, and catch picks errors apart by type.
//

class ValidationError extends Error {
  constructor(field, message) {
    super(message)
    this.name = "ValidationError"
    this.field = field
  }
}
class MissingFieldError extends ValidationError {
  constructor(field) {
    super(field, `${field} is required`)
    this.name = "MissingFieldError"
  }
}

function validate(user) {
  if (!user.name) {
    throw new MissingFieldError("name")
  }
  if (user.age < 0) {
    throw new ValidationError("age", "age must not be negative")
  }
  return "valid"
}

for (const user of [{ name: "Ada", age: 36 }, { age: 5 }, { name: "Bob", age: -1 }]) {
  try {
    console.log(validate(user))
  } catch (error) {
    if (error instanceof MissingFieldError) {
      console.log("missing: " + error.field)
    } else if (error instanceof ValidationError) {
      console.log("invalid: " + error.field + ": " + error.message)
    }
    console.log(String(error), error instanceof Error, error.constructor.name)
  }
}

function attempt() {
  try {
    return "try"
  } finally {
    console.log("finally runs before the return")
  }
}
console.log(attempt())

function overrides() {
  try {
    throw new Error("lost")
  } finally {
    return "finally wins"
  }
}
console.log(overrides())

try {
  throw { notAnError: true }
} catch (thrown) {
  console.log(typeof thrown, thrown.notAnError)
}
try {
  throw "a string"
} catch {
  console.log("caught without a binding")
}

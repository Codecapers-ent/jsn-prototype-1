// Defines Error subclasses with extra fields and picks a handler with instanceof.
class ValidationError extends Error {
  constructor(field, message) {
    super(message)
    this.name = "ValidationError"
    this.field = field
  }
}

class NotFoundError extends Error {
  name = "NotFoundError"
  constructor(resource) {
    super(`${resource} was not found`)
    this.resource = resource
  }
}

class DatabaseError extends Error {
  constructor(message, options) {
    super(message, options)
  }
  get name() {
    return "DatabaseError"
  }
}

function validate(user) {
  if (!user.email.includes("@")) {
    throw new ValidationError("email", "email needs an @")
  }
  if (user.age < 0) {
    throw new ValidationError("age", "age cannot be negative")
  }
  return "valid"
}

function find(id) {
  if (id !== 1) {
    throw new NotFoundError(`user ${id}`)
  }
  return { id }
}

const actions = [
  () => validate({ email: "kim@example.com", age: 30 }),
  () => validate({ email: "no-at-sign", age: 30 }),
  () => validate({ email: "a@b", age: -2 }),
  () => find(1).id,
  () => find(9),
  () => {
    throw new DatabaseError("connection lost", { cause: new Error("timeout") })
  },
]
for (const action of actions) {
  try {
    console.log("ok:", action())
  } catch (error) {
    if (error instanceof ValidationError) {
      console.log(`${error.name} on ${error.field}: ${error.message}`)
    } else if (error instanceof NotFoundError) {
      console.log(`${error.name}: ${error.message} (resource ${error.resource})`)
    } else {
      console.log(`${error.name}: ${error.message}, caused by ${error.cause.message}`)
    }
  }
}

const sample = new ValidationError("name", "too short")
console.log(sample instanceof ValidationError, sample instanceof Error, String(sample))
console.log(Object.prototype.toString.call(sample), typeof sample.stack)

//
// Wraps records in a Proxy that checks every write against a schema, refuses to delete required
// fields, and hides fields whose names start with an underscore from reads, `in`, Object.keys and
// JSON.stringify.
//

import { checkField } from "./schema.js"

//
// Returns whether the property is hidden: a string key that starts with an underscore.
//
function isHidden(property) {
  return typeof property === "string" && property.startsWith("_")
}

//
// Checks every field of the record against the schema and returns a Proxy over it that keeps
// checking. Throws a ValidationError when the record already breaks a rule.
//
export function createValidated(schema, record) {
  for (const field of Object.keys(schema)) {
    checkField(schema, field, record[field])
  }
  for (const field of Object.keys(record)) {
    if (!isHidden(field)) {
      checkField(schema, field, record[field])
    }
  }
  return new Proxy(record, {
    get(target, property, receiver) {
      if (isHidden(property)) {
        return undefined
      }
      return Reflect.get(target, property, receiver)
    },
    set(target, property, value, receiver) {
      if (!isHidden(property)) {
        checkField(schema, property, value)
      }
      return Reflect.set(target, property, value, receiver)
    },
    deleteProperty(target, property) {
      if (schema[property]?.required) {
        throw new TypeError(`${String(property)} is required and cannot be deleted`)
      }
      return Reflect.deleteProperty(target, property)
    },
    has(target, property) {
      if (isHidden(property)) {
        return false
      }
      return Reflect.has(target, property)
    },
    ownKeys(target) {
      return Reflect.ownKeys(target).filter((key) => !isHidden(key))
    },
    defineProperty(target, property, descriptor) {
      if (!isHidden(property) && "value" in descriptor) {
        checkField(schema, property, descriptor.value)
      }
      return Reflect.defineProperty(target, property, descriptor)
    },
  })
}

//
// Wraps the function in a Proxy whose apply trap writes each call and its result to the log, so
// the inventory can record its operations without changing them.
//
export function withAuditLog(operation, log) {
  return new Proxy(operation, {
    apply(target, thisArgument, args) {
      const call = `${target.name}(${args.map((argument) => JSON.stringify(argument)).join(", ")})`
      try {
        const result = Reflect.apply(target, thisArgument, args)
        log.push(`${call} ok`)
        return result
      } catch (error) {
        log.push(`${call} failed: ${error.message}`)
        throw error
      }
    },
  })
}

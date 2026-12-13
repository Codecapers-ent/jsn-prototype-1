//
// Describes the fields a product must have and checks a value against one field's rules, so the
// validating proxy can refuse a bad value before it is stored.
//

//
// The rules of each field of a product: its type, whether it is required, and limits or a
// pattern for its value.
//
export const productSchema = {
  sku: {
    type: "string",
    required: true,
    pattern: /^[A-Z]{3}-\d{3}$/,
  },
  name: {
    type: "string",
    required: true,
    minLength: 2,
  },
  priceCents: {
    type: "number",
    required: true,
    integer: true,
    minimum: 0,
  },
  quantity: {
    type: "number",
    required: true,
    integer: true,
    minimum: 0,
  },
  reorderLevel: {
    type: "number",
    required: false,
    integer: true,
    minimum: 0,
  },
  tags: {
    type: "object",
    required: false,
  },
}

//
// An error for a value a field's rules refuse, with the field's name.
//
export class ValidationError extends Error {
  //
  // Creates the error for the field with the message.
  //
  constructor(field, message) {
    super(`${field} ${message}`)
    this.name = "ValidationError"
    this.field = field
  }
}

//
// Throws a ValidationError when the value breaks a rule of the field, and returns otherwise.
//
export function checkField(schema, field, value) {
  const rules = schema[field]
  if (rules === undefined) {
    throw new ValidationError(field, "is not a field of this record")
  }
  if (value === undefined) {
    if (rules.required) {
      throw new ValidationError(field, "is required")
    }
    return
  }
  if (typeof value !== rules.type) {
    throw new ValidationError(field, `must be a ${rules.type}, not a ${typeof value}`)
  }
  if (rules.integer && !Number.isInteger(value)) {
    throw new ValidationError(field, `must be a whole number, not ${value}`)
  }
  if (rules.minimum !== undefined && value < rules.minimum) {
    throw new ValidationError(field, `must be at least ${rules.minimum}, not ${value}`)
  }
  if (rules.minLength !== undefined && value.length < rules.minLength) {
    throw new ValidationError(field, `must have at least ${rules.minLength} characters`)
  }
  if (rules.pattern !== undefined && !rules.pattern.test(value)) {
    throw new ValidationError(field, `must match ${rules.pattern.source}`)
  }
}

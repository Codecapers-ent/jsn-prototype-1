//
// Rewrites plain data recursively: renames keys between camelCase and snake_case, redacts fields,
// sorts keys for a canonical form, and compares two values deeply.
//

//
// Returns a copy of the value with every object key passed through rename. Arrays keep their
// order and other values stay as they are.
//
export function renameKeys(value, rename) {
  if (Array.isArray(value)) {
    return value.map((item) => renameKeys(item, rename))
  }
  const isPlainObject = value !== null && typeof value === "object"
  if (isPlainObject && Object.getPrototypeOf(value) === Object.prototype) {
    const entries = Object.entries(value)
    return Object.fromEntries(entries.map(([key, item]) => [rename(key), renameKeys(item, rename)]))
  }
  return value
}

//
// Converts a camelCase key to snake_case.
//
export function toSnakeCase(key) {
  return key.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`)
}

//
// Converts a snake_case key to camelCase.
//
export function toCamelCase(key) {
  return key.replace(/_([a-z])/g, (match, letter) => letter.toUpperCase())
}

//
// Returns JSON text of the value with the values of the named keys replaced by "[redacted]", at
// any depth.
//
export function redact(value, keys) {
  const hidden = new Set(keys)
  return JSON.stringify(value, (key, item) => {
    if (hidden.has(key)) {
      return "[redacted]"
    }
    return item
  })
}

//
// Returns JSON text of the value with the keys of every object in code unit order, so two equal
// values always give the same text.
//
export function canonicalJson(value) {
  return JSON.stringify(value, (key, item) => {
    if (item !== null && typeof item === "object" && !Array.isArray(item)) {
      const sorted = {}
      for (const name of Object.keys(item).sort()) {
        sorted[name] = item[name]
      }
      return sorted
    }
    return item
  })
}

//
// Returns the paths at which the two values differ, such as "orders[1].total", comparing Maps,
// Sets, Dates and BigInts by their contents.
//
export function differences(left, right, path = "") {
  if (Object.is(left, right)) {
    return []
  }
  if (left instanceof Date && right instanceof Date) {
    if (left.getTime() === right.getTime()) {
      return []
    }
    return [path]
  }
  if (left instanceof Map && right instanceof Map) {
    return differences(Object.fromEntries(left), Object.fromEntries(right), path)
  }
  if (left instanceof Set && right instanceof Set) {
    return differences([...left], [...right], path)
  }
  const bothObjects = typeof left === "object" && typeof right === "object"
  if (!bothObjects || left === null || right === null) {
    return [path || "(root)"]
  }
  if (Array.isArray(left) !== Array.isArray(right)) {
    return [path]
  }
  const keys = new Set([...Object.keys(left), ...Object.keys(right)])
  const found = []
  for (const key of keys) {
    let childPath = `${path}.${key}`
    if (Array.isArray(left)) {
      childPath = `${path}[${key}]`
    }
    found.push(...differences(left[key], right[key], childPath))
  }
  return found
}

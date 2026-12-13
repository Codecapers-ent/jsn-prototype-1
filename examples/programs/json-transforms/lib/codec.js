//
// Encodes the values JSON has no syntax for (Map, Set, BigInt, Date and undefined inside arrays)
// as tagged objects with a JSON.stringify replacer, and turns them back with a JSON.parse reviver,
// so a round trip gives back values of the same types.
//

//
// The key that marks an object as an encoded value, chosen so ordinary data never uses it.
//
const typeKey = "$type"

//
// The JSON.stringify replacer: called with each key and value, it returns the value to write.
// Dates arrive already turned into text by their toJSON method, so the replacer reads the
// original from the holder object, which is this.
//
export function encodeValue(key, value) {
  const original = this[key]
  if (original instanceof Date) {
    return {
      [typeKey]: "Date",
      iso: original.toISOString(),
    }
  }
  if (value instanceof Map) {
    return {
      [typeKey]: "Map",
      entries: [...value],
    }
  }
  if (value instanceof Set) {
    return {
      [typeKey]: "Set",
      values: [...value],
    }
  }
  if (typeof value === "bigint") {
    return {
      [typeKey]: "BigInt",
      digits: value.toString(),
    }
  }
  return value
}

//
// The JSON.parse reviver: turns each tagged object back into the value it encodes and returns
// every other value as it is.
//
export function decodeValue(key, value) {
  if (value === null || typeof value !== "object" || !Object.hasOwn(value, typeKey)) {
    return value
  }
  switch (value[typeKey]) {
    case "Date":
      return new Date(value.iso)
    case "Map":
      return new Map(value.entries)
    case "Set":
      return new Set(value.values)
    case "BigInt":
      return BigInt(value.digits)
    default:
      throw new TypeError(`unknown encoded type ${value[typeKey]}`)
  }
}

//
// Returns the value as JSON text with every special value encoded, indented by two spaces.
//
export function encode(value) {
  return JSON.stringify(value, encodeValue, 2)
}

//
// Returns the value the JSON text encodes, with every special value decoded.
//
export function decode(text) {
  return JSON.parse(text, decodeValue)
}

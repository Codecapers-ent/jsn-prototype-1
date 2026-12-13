// Writes a describe function that uses typeof, Array.isArray and instanceof to label values.
function describe(value) {
  if (value === null) {
    return "null"
  }
  if (Array.isArray(value)) {
    return `array of ${value.length}`
  }
  switch (typeof value) {
    case "number":
      return Number.isInteger(value) ? "integer" : Number.isNaN(value) ? "not a number" : "decimal"
    case "string":
      return value.length === 0 ? "empty string" : `string "${value}"`
    case "function":
      return `function ${value.name || "(anonymous)"}`
    case "object":
      return value instanceof Date ? "date" : value instanceof Error ? `error ${value.message}` : "object"
    default:
      return typeof value
  }
}

const samples = [null, [1, 2, 3], 7, 7.5, NaN, "", "hi", describe, () => 1, new Error("boom"), { a: 1 }, undefined, true, 5n]
for (const sample of samples) {
  console.log(describe(sample))
}

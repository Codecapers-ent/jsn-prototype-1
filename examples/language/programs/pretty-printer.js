// Prints nested values as indented JSON-like text with a hand-written recursive printer.
function quote(text) {
  let result = '"'
  for (const character of text) {
    const code = character.codePointAt(0)
    if (character === '"' || character === "\\") {
      result += "\\" + character
    } else if (character === "\n") {
      result += "\\n"
    } else if (character === "\t") {
      result += "\\t"
    } else if (code < 0x20) {
      result += "\\u" + code.toString(16).padStart(4, "0")
    } else {
      result += character
    }
  }
  return result + '"'
}

function prettyPrint(value, indent = "", seen = new Set()) {
  if (value === null) {
    return "null"
  }
  switch (typeof value) {
    case "string":
      return quote(value)
    case "number":
      return Number.isFinite(value) ? String(value) : "null"
    case "boolean":
      return String(value)
    case "undefined":
    case "function":
    case "symbol":
      return undefined
    case "bigint":
      throw new TypeError("cannot print a BigInt")
  }
  if (seen.has(value)) {
    throw new TypeError("cannot print a circular structure")
  }
  if (typeof value.toJSON === "function") {
    return prettyPrint(value.toJSON(), indent, seen)
  }
  seen.add(value)
  const inner = indent + "  "
  let text
  if (Array.isArray(value)) {
    const parts = value.map(item => prettyPrint(item, inner, seen) ?? "null")
    text = parts.length === 0 ? "[]" : `[\n${parts.map(part => inner + part).join(",\n")}\n${indent}]`
  } else {
    const parts = []
    for (const key of Object.keys(value)) {
      const printed = prettyPrint(value[key], inner, seen)
      if (printed !== undefined) {
        parts.push(`${inner}${quote(key)}: ${printed}`)
      }
    }
    text = parts.length === 0 ? "{}" : `{\n${parts.join(",\n")}\n${indent}}`
  }
  seen.delete(value)
  return text
}

const document = {
  name: "jsn",
  version: 1.5,
  tags: ["compiler", "native", 'with "quotes"'],
  nested: { empty: {}, list: [], deep: { deeper: [1, [2, [3]]] } },
  skipped: undefined,
  method() {},
  notFinite: [NaN, Infinity, -0],
  text: "line one\nline two\ttabbed \u0001",
  flags: { enabled: true, owner: null },
  when: { toJSON: () => "2024-01-01" },
}
const printed = prettyPrint(document)
console.log(printed)
console.log("matches JSON.stringify:", printed === JSON.stringify(document, null, 2))

const circular = { name: "loop" }
circular.self = circular
try {
  prettyPrint(circular)
} catch (error) {
  console.log(error.name + ": " + error.message)
}
const sharedChild = { shared: true }
console.log(prettyPrint([sharedChild, sharedChild]).split("\n").length, "lines for a repeated, non-circular child")

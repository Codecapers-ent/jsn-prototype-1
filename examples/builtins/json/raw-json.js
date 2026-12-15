//
// JSON.rawJSON makes an object JSON.stringify writes as the exact text it holds, such as a
// number too big or too precise for a double. The text must be one JSON primitive.
//

const big = JSON.rawJSON("12345678901234567890")
console.log(JSON.stringify({ id: big, price: JSON.rawJSON("0.10000000000000000001") }))
console.log(JSON.stringify([JSON.rawJSON("true"), JSON.rawJSON("null"), JSON.rawJSON('"a"')]))
console.log(JSON.stringify({ n: 1 }, (key, value) => (key === "n" ? JSON.rawJSON("1.0") : value)))
console.log(JSON.stringify(JSON.rawJSON(42)), JSON.stringify({ big }, null, 2))

console.log(big.rawJSON, Object.getPrototypeOf(big), Object.isFrozen(big))
console.log(Object.getOwnPropertyDescriptor(big, "rawJSON"))
console.log(big)

console.log(JSON.isRawJSON(big), JSON.isRawJSON({ rawJSON: "1" }), JSON.isRawJSON(1))

for (const text of ["", " 1", "1\n", "{}", "[1]", "1x", "nul"]) {
  try {
    JSON.rawJSON(text)
    console.log(JSON.stringify(text), "accepted")
  } catch (error) {
    console.log(JSON.stringify(text), error.name)
  }
}

//
// Comparing and converting strings: relational operators compare UTF-16 code units, localeCompare
// returns a sign, String and toString convert values, and the String wrapper object holds a
// primitive.
//

console.log("a" < "b", "B" < "a", "apple" < "apples", "10" < "9", "10" < 9)
console.log(
  Math.sign("apple".localeCompare("banana")),
  "same".localeCompare("same"),
  Math.sign("b".localeCompare("a")),
)
console.log(
  String(123),
  String(-0),
  String(null),
  String(undefined),
  String(true),
  String(Symbol("desc")),
)
console.log(String([1, [2, 3]]), String({}), String(12345678901234567890n))
console.log((255).toString(), (1e21).toString(), (1e-7).toString(), (123.456).toString())

const wrapped = new String("box")
console.log(
  typeof wrapped,
  typeof wrapped.valueOf(),
  wrapped.length,
  wrapped[1],
  wrapped == "box",
  wrapped === "box",
)
console.log(Object.keys(wrapped).join(","), JSON.stringify(wrapped))
wrapped.extra = 1
console.log(wrapped.extra)
console.log("abc".length, "abc"["length"], "abc".hasOwnProperty("length"))

//
// Truthiness, the Boolean wrapper and the equality operators: == converts types by fixed rules,
// while === and Object.is do not.
//

const values = [0, -0, 0n, "", "0", " ", NaN, null, undefined, [], {}, "false", Symbol(), -1]
console.log(values.map((value) => (value ? "T" : "F")).join(""))
console.log(
  Boolean(new Boolean(false)),
  typeof new Boolean(false),
  new Boolean(false).valueOf(),
  !!undefined,
)

console.log(null == undefined, null == 0, null >= 0, undefined == 0, NaN == NaN)
console.log(
  "1" == 1,
  1 == true,
  "true" == true,
  [1] == 1,
  [1, 2] == "1,2",
  [] == false,
  [0] == false,
)
console.log({} == "[object Object]", 0n == false, 1n == "1", null === null, undefined === void 0)
console.log(
  typeof null,
  typeof [],
  typeof function () {},
  typeof class {},
  typeof Symbol(),
  typeof 1n,
)
console.log(
  true + true,
  true + "1",
  null + 1,
  undefined + 1,
  "3" * "4",
  "10" / "4",
  "5" - 2,
  "5" + 2,
)
console.log(1 < 2 < 3, 3 > 2 > 1, "b" > "a", null < 1, undefined < 1, [2] > 1)

//
// Named capture groups, backreferences, lookahead, lookbehind, lazy and greedy quantifiers and
// character classes.
//

const date = /(?<year>\d{4})-(?<month>\d{2})-(?<day>\d{2})/.exec("on 2026-12-13")
console.log(
  date.groups.year,
  date.groups.month,
  date.groups.day,
  Object.getPrototypeOf(date.groups),
)
console.log(
  "2026-12-13".replace(/(?<year>\d+)-(?<month>\d+)-(?<day>\d+)/, "$<day>.$<month>.$<year>"),
)
console.log(
  "2026-12-13".replace(/(?<year>\d+)-(?<month>\d+)-(?<day>\d+)/, (...args) =>
    JSON.stringify(args.at(-1)),
  ),
)

console.log(
  /(\w)\1/.exec("hello")[0],
  /(?<letter>\w)\k<letter>/.exec("aabb")[0],
  /(a)|\1b/.exec("b")[0],
)
console.log(
  "price 100 USD 200 EUR".match(/\d+(?= EUR)/)[0],
  "price 100 USD 200 EUR".match(/\d+(?! USD)\b/)[0],
)
console.log(
  "$10 €20 $30".match(/(?<=\$)\d+/g).join(","),
  "$10 €20 $30".match(/(?<!\$)\b\d+/g).join(","),
)
console.log(
  "<a><b>".match(/<.+>/)[0],
  "<a><b>".match(/<.+?>/)[0],
  "aaaa".match(/a{2,3}/)[0],
  "aaaa".match(/a{2,3}?/)[0],
)
console.log(
  "a1_B-".match(/\w/g).join(""),
  "a b\tc".split(/\s/).length,
  "x9y".match(/\D/g).join(""),
  "a-b".match(/\W/)[0],
)
console.log(
  "café".match(/\bcaf\b/)?.[0],
  "cafe".match(/\bcaf/)[0],
  /[^abc]/.exec("abcd")[0],
  /[a-c-]/.test("-"),
)
console.log(/^[A-Z]+$/.test("ABC"), /\cJ/.test("\n"), /[\b]/.test("\b"), /\0/.test("\0"))
console.log(/(?:ab)+/.exec("ababx")[0], /(a+)+b/.test("aaaaaaaaaaaaaaaaaaab"), /a|ab/.exec("ab")[0])
console.log(JSON.stringify(/(z)?(y)*/.exec("x")))

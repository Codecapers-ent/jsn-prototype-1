//
// RegExp.prototype.exec and test, with and without the g and y flags: lastIndex records where a
// global or sticky search continues, and a failed search resets it to 0.
//

const pattern = /(\d+)-(\d+)/
const match = pattern.exec("ranges: 10-20 and 30-40")
console.log(match[0], match[1], match[2], match.index, match.length, match.groups)
console.log(pattern.exec("none"), pattern.test("5-6"), pattern.lastIndex)

const global = /o/g
const text = "foo boo"
let found
while ((found = global.exec(text)) !== null) {
  console.log("found o at " + found.index + ", lastIndex " + global.lastIndex)
}
console.log(global.lastIndex)

const tester = /a/g
console.log(
  tester.test("aa"),
  tester.lastIndex,
  tester.test("aa"),
  tester.lastIndex,
  tester.test("aa"),
  tester.lastIndex,
)

const sticky = /foo/y
console.log(
  sticky.test("foofoo bar"),
  sticky.lastIndex,
  sticky.test("foofoo bar"),
  sticky.lastIndex,
  sticky.test("foofoo bar"),
)
sticky.lastIndex = 1
console.log(sticky.exec("xfoo")?.index, sticky.lastIndex)

const words = /\w+/gy
console.log("one two".replace(words, "_"))

const empty = /(?:)/g
console.log(JSON.stringify("abc".match(empty)), "abc".replace(empty, "-"))

const optional = /(a)|(b)/.exec("b")
console.log(optional[1], optional[2], optional.length)

//
// The well-known symbol methods on RegExp.prototype, called directly instead of through the String
// methods that use them: Symbol.match, Symbol.search, Symbol.matchAll, Symbol.replace and
// Symbol.split. Each takes the string as its first argument and the RegExp as its this value.
//

const digits = /\d+/
const allDigits = /\d+/g
const text = "a1 b22 c333"

const once = digits[Symbol.match](text)
console.log(once[0], once.index, once.input)
console.log(allDigits[Symbol.match](text), allDigits.lastIndex)
console.log(/z/[Symbol.match](text))

// Symbol.search returns the index of the first match and leaves lastIndex as it was.
const sticky = /b/g
sticky.lastIndex = 5
console.log(sticky[Symbol.search](text), sticky.lastIndex, /q/[Symbol.search](text))

// Symbol.matchAll returns an iterator of match results. Called directly, it accepts a RegExp
// without the g flag and then yields the first match alone.
const iterator = allDigits[Symbol.matchAll](text)
console.log(Object.prototype.toString.call(iterator))
for (const match of iterator) {
  console.log(match[0], match.index)
}
console.log([.../(\w)(\d)/g[Symbol.matchAll]("x1 y2")].map((m) => m[1] + "=" + m[2]))
console.log([...digits[Symbol.matchAll](text)].map((m) => m[0]))

// Symbol.replace takes a replacement string with $ patterns or a function.
console.log(/(\w)(\d)/[Symbol.replace]("x1 y2", "$2$1"))
console.log(/(\w)(\d)/g[Symbol.replace]("x1 y2", "$2$1"))
console.log(/(?<letter>\w)(\d)/g[Symbol.replace]("x1 y2", "<$<letter>>"))
console.log(
  allDigits[Symbol.replace](text, (match, offset) => `${match.length}@${offset}`),
)

// Symbol.split splits on each match, keeps captures and honours the limit.
console.log(/,\s*/[Symbol.split]("a, b,c ,d"))
console.log(/(-)/[Symbol.split]("1-2-3"))
console.log(/-/[Symbol.split]("1-2-3", 2))
console.log(/x/[Symbol.split](""), /(?:)/[Symbol.split]("abc"))

// The String methods call the same functions, so both routes give the same result.
console.log("a1b2".replace(/\d/g, "#") === /\d/g[Symbol.replace]("a1b2", "#"))
console.log(RegExp.prototype[Symbol.split].name, RegExp.prototype[Symbol.replace].length)

// The methods read their this value as an object, so a primitive this throws a TypeError.
try {
  RegExp.prototype[Symbol.match].call("abc", "abc")
} catch (error) {
  console.log(error instanceof TypeError)
}

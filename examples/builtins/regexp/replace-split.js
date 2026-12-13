//
// RegExp.prototype[Symbol.replace] and [Symbol.split] through String.prototype.replace and split:
// the $ patterns, replacer function arguments and splitting with captures and limits.
//

const text = "John Smith, Jane Doe"
console.log(text.replace(/(\w+) (\w+)/g, "$2 $1"))
console.log(text.replace(/(\w+) (\w+)/, "[$&] [$`] [$'] [$$] [$3] [$01] [$10]"))
console.log(text.replace(/(?<first>\w+) (?<last>\w+)/g, "$<last>"))
console.log(
  text.replace(
    /(\w+) (\w+)/g,
    (match, first, last, offset, whole) => `${last.toUpperCase()}@${offset}/${whole.length}`,
  ),
)
console.log(
  "aaa".replace(/a/g, (match, offset) => offset),
  "abc".replace(/(x)?b/, (match, group) => String(group)),
)
console.log(
  "a.b.c".replace(/\./g, "$"),
  "tom".replace(/(?<n>o)/, (...args) => typeof args.at(-1)),
)

console.log(JSON.stringify("one, two;three".split(/[,;]\s*/)))
console.log(JSON.stringify("a1b2c3".split(/(\d)/, 4)))
console.log(JSON.stringify("abc".split(/(?:)/u)), JSON.stringify("😀x".split(/(?:)/u)))
console.log(JSON.stringify("test".split(/(t)/)))

const re = /x/g
re.lastIndex = 5
console.log("xax".replace(re, "y"), re.lastIndex)
console.log(RegExp.prototype[Symbol.replace].call(/b/, "abc", "B"))
console.log(RegExp.prototype[Symbol.split].call(/-/, "a-b-c", 2).join("|"))

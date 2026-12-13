//
// The String.prototype methods that take a regular expression: match, matchAll, search, replace
// and split, with and without the g flag.
//

const text = "cat bat rat"
console.log(JSON.stringify(text.match(/at/g)))
const first = text.match(/(\w)at/)
console.log(first[0], first[1], first.index, first.input === text)
console.log(text.match(/dog/), text.match(/dog/g))
console.log(text.search(/bat/), text.search(/dog/), text.search("rat"))
for (const match of text.matchAll(/(\w)at/g)) {
  console.log(match[0], match[1], match.index)
}
try {
  text.matchAll(/at/)
} catch (error) {
  console.log(error.constructor.name)
}
console.log(text.replace(/(\w)at/g, "$1og"))
console.log(text.replace(/(?<first>\w)at/g, "[$<first>]"))
console.log(text.replace(/\w+/g, (word, offset) => word.length + "@" + offset))
console.log("2026-12-13".replace(/(\d+)-(\d+)-(\d+)/, "$3/$2/$1"))

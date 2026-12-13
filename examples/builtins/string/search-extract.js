//
// The String.prototype methods that find and cut out text: indexOf, lastIndexOf, includes,
// startsWith, endsWith, at, charAt, charCodeAt, slice, substring and substr.
//

const text = "The quick brown fox jumps over the lazy dog"
console.log(
  text.indexOf("o"),
  text.indexOf("o", 13),
  text.lastIndexOf("o"),
  text.lastIndexOf("o", 20),
)
console.log(text.indexOf("cat"), text.indexOf(""), text.lastIndexOf(""), text.indexOf("", 100))
console.log(text.includes("fox"), text.includes("Fox"), text.includes("quick", 5))
console.log(
  text.startsWith("The"),
  text.startsWith("quick", 4),
  text.endsWith("dog"),
  text.endsWith("lazy", 39),
)
console.log(text.at(0), text.at(-1), text.at(100), text.charAt(4), JSON.stringify(text.charAt(100)))
console.log(text.charCodeAt(0), text.charCodeAt(100), text[1], text.length)
console.log(text.slice(4, 9), text.slice(-3), text.slice(-8, -4), JSON.stringify(text.slice(9, 4)))
console.log(text.substring(4, 9), text.substring(9, 4), text.substring(-5, 3), text.substring(40))
console.log(text.substr(4, 5), text.substr(-3, 2), JSON.stringify(text.substr(4, -1)))

try {
  text.startsWith(/The/)
} catch (error) {
  console.log(error.constructor.name)
}

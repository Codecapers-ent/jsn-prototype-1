//
// Strings are sequences of UTF-16 code units. codePointAt, fromCodePoint, String iteration,
// normalize, isWellFormed and toWellFormed work with whole code points and lone surrogates.
//

const emoji = "a😀b"
console.log(emoji.length, [...emoji].length)
console.log(emoji.charCodeAt(1).toString(16), emoji.charCodeAt(2).toString(16))
console.log(
  emoji.codePointAt(1).toString(16),
  emoji.codePointAt(2).toString(16),
  emoji.codePointAt(10),
)
for (const character of emoji) {
  console.log(character, character.length, character.codePointAt(0))
}
console.log(String.fromCodePoint(0x1f600, 97, 0x20ac))
console.log(String.fromCharCode(0xd83d, 0xde00, 72, 105))
console.log(String.fromCharCode(65.9, 65536 + 66))
try {
  String.fromCodePoint(0x110000)
} catch (error) {
  console.log(error.constructor.name)
}

const composed = "é"
const decomposed = "é"
console.log(composed === decomposed, composed.length, decomposed.length)
console.log(composed.normalize("NFD") === decomposed, decomposed.normalize() === composed)
console.log("ﬁ".normalize("NFKC"), "ﬁ".normalize("NFC") === "ﬁ", "Å".normalize("NFKD").length)
try {
  "x".normalize("NFX")
} catch (error) {
  console.log(error.constructor.name)
}

const lone = "ab\ud800c"
console.log(lone.isWellFormed(), emoji.isWellFormed(), "\udc00".isWellFormed())
console.log(lone.toWellFormed() === "ab�c", lone.toWellFormed().codePointAt(2).toString(16))
console.log([..."\ud800\ud800"].length, "\ud83d".codePointAt(0).toString(16))
console.log("ǅ".toLowerCase(), "ǅ".toUpperCase(), "İ".toLowerCase().length)

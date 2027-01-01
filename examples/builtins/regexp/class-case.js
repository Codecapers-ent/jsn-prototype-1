//
// The i flag in character classes: a class holds every character whose case pair is in one of its
// ranges, however wide the range is, and the u and v flags use Unicode's case folding in place of
// upper case.
//

const wide = [
  /^[\u0100-\uffff]$/i,
  /^[^\u0100-\uffff]$/i,
  /^[\u0100-\uffff]$/iu,
  /^[\u{100}-\u{10ffff}]$/iu,
  /^[\u{100}-\u{10ffff}]$/iv,
  /^[\u0061-\uffff]$/i,
  /^[\u{10000}-\u{1ffff}]$/iu,
  /^[\u0000-\u0060]$/i,
]
const characters = ["a", "K", "k", "\u212a", "s", "\u017f", "\u00b5", "\u03bc", "\u039c", "\u00ff", "\u0178", "\u00df", "\u1e9e", "\u01c5", "\u{10400}", "\u{10428}", "\u0130", "i", "1"]
for (const pattern of wide) {
  console.log(pattern.source, pattern.flags, characters.map((character) => (pattern.test(character) ? 1 : 0)).join(""))
}

const narrow = [/^[k]$/i, /^[k]$/iu, /^[\u212a]$/i, /^[\u212a]$/iu, /^[\u03c2]$/i, /^[\u03a3]$/iu, /^[a-z]$/iu, /^[^a-z]$/iu, /^[\w]$/iu]
for (const pattern of narrow) {
  const found = []
  for (let code = 0; code < 0x2200; code++) {
    if (pattern.test(String.fromCharCode(code))) found.push(code)
  }
  console.log(pattern.source, pattern.flags, found.length, found.slice(0, 60).join())
}

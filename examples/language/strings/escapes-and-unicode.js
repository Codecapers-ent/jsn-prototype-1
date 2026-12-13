// Shows escape sequences, code units and code points in string literals.
console.log("tab:\tend")
console.log("quotes: \"double\" and 'single' and \\backslash")
console.log('single quoted with \' inside')
console.log("hex \x41 and unicode \u0042 and code point \u{1F600}")
console.log("line one\nline two")
console.log("continued \
on the same line")
console.log("null character length:", "\0".length)

const emoji = "\u{1F600}"
console.log("emoji length in code units:", emoji.length)
console.log("code units:", emoji.charCodeAt(0), emoji.charCodeAt(1))
console.log("code point:", emoji.codePointAt(0))
console.log("characters by iteration:", [..."a\u{1F600}b"].length)
console.log("from char codes:", String.fromCharCode(72, 105), String.fromCodePoint(0x1F44D))
console.log("accented:", "caf\u00e9", "caf\u00e9".length, "cafe\u0301".length)
console.log("normalize:", "cafe\u0301".normalize() === "caf\u00e9")
console.log("compare:", "a" < "b", "B" < "a", "apple" < "apricot", "10" < "9")
console.log("localeCompare sign:", Math.sign("a".localeCompare("b")))

// Behaviour: Bun's string and terminal text functions
//
// Measures, wraps, cuts and strips text with ANSI codes and wide characters, and escapes HTML.
//

const red = "\u001b[31mred\u001b[39m"
console.log(Bun.stringWidth(red), Bun.stringWidth("日本"), Bun.stringWidth("👩‍👩‍👧"),
  Bun.stringWidth(red, { countAnsiEscapeCodes: true }))
console.log(Bun.stripANSI(red + " text"))
console.log(JSON.stringify(Bun.wrapAnsi("the " + red + " quick brown fox", 9)))
console.log(JSON.stringify(Bun.sliceAnsi("a" + red + "b", 1, 3)))
console.log(Bun.escapeHTML("<a href=\"x\">'&'</a>"), Bun.escapeHTML(5))
console.log(Bun.indexOfLine(Buffer.from("one\ntwo\n"), 0), Bun.indexOfLine(Buffer.from("none")))

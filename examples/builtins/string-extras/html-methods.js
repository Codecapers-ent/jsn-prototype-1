//
// The Annex B HTML methods wrap a string in a tag. anchor, fontcolor, fontsize and link also add
// an attribute, whose value is converted with String() and has each double quote replaced by
// &quot;. Other characters, such as < and &, are left as they are.
//

const text = "hi"
console.log(text.big(), text.blink(), text.bold(), text.fixed())
console.log(text.italics(), text.small(), text.strike(), text.sub(), text.sup())
console.log(text.anchor("top"), text.fontcolor("red"), text.fontsize(7), text.link("a.html"))
console.log(text.anchor('say "hi"'), text.link('x"y"z'))
console.log(text.fontcolor("<&>"), "<b>".bold())
console.log(text.anchor(), text.fontsize(undefined), text.link(null))
console.log(String.prototype.bold.call(42), String.prototype.sup.call(true))

const methods = [
  "anchor", "big", "blink", "bold", "fixed", "fontcolor", "fontsize",
  "italics", "link", "small", "strike", "sub", "sup",
]
console.log(methods.map((name) => `${name}/${String.prototype[name].length}`).join(" "))
try {
  String.prototype.big.call(undefined)
} catch (error) {
  console.log(error instanceof TypeError)
}

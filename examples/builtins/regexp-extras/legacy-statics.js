//
// RegExp's legacy static accessors read the last successful match of any regular expression:
// RegExp.input, lastMatch, lastParen, leftContext, rightContext and $1 to $9, with their short
// names such as $&. A failed match leaves them as they were.
//

const show = label =>
  console.log(label, [
    RegExp.input, RegExp.lastMatch, RegExp.lastParen, RegExp.leftContext, RegExp.rightContext,
    RegExp.$1, RegExp.$2, RegExp.$9,
  ])

show("start");
/(\d+)-(\d+)/.exec("call 555-0199 now")
show("exec")
console.log(RegExp["$_"], RegExp["$&"], RegExp["$+"], RegExp["$`"], RegExp["$'"]);
/missing/.test("nothing here")
show("failed")
"a,b,c".split(/(,)/)
show("split")
"hello".replace(/l(o)?/g, "L")
show("replace")
"x1y22".match(/\d+/g)
show("match")
RegExp.input = 42
show("assigned input")
RegExp.lastMatch = "ignored"
show("assigned lastMatch");
/(?<word>\w+) (\w+)/.test("first second third")
show("test")

const descriptor = Object.getOwnPropertyDescriptor(RegExp, "lastMatch")
console.log(typeof descriptor.get, typeof descriptor.set, descriptor.enumerable, descriptor.configurable)
console.log(descriptor.get.name, Object.getOwnPropertyDescriptor(RegExp, "$1").set.name)
console.log(Object.getOwnPropertyNames(RegExp).join(" "))

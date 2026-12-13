//
// RegExp flags and the properties that report them: flags, source, global, ignoreCase,
// multiline, dotAll, unicode, unicodeSets, sticky and hasIndices.
//

const all = /a.b/dgimsuy
console.log(
  all.flags,
  all.source,
  all.global,
  all.ignoreCase,
  all.multiline,
  all.dotAll,
  all.unicode,
  all.sticky,
  all.hasIndices,
)
console.log(/x/v.unicodeSets, /x/v.flags, /x/.flags === "", new RegExp("x", "yg").flags)
console.log(
  String(/a\/b/),
  new RegExp("a/b").source,
  new RegExp("").source,
  String(new RegExp("\n")),
)
console.log(
  new RegExp(/abc/gi).flags,
  new RegExp(/abc/gi, "m").flags,
  RegExp(/same/) instanceof RegExp,
)

console.log(/^b/m.test("a\nb"), /^b/.test("a\nb"), /a.b/.test("a\nb"), /a.b/s.test("a\nb"))
console.log(/ABC/i.test("abc"), /\u{1F600}/u.test("😀"), /^.$/.test("😀"), /^.$/u.test("😀"))

for (const bad of [
  ["a", "gg"],
  ["a", "x"],
  ["(", ""],
  ["a", "uv"],
]) {
  try {
    new RegExp(bad[0], bad[1])
  } catch (error) {
    console.log(
      "new RegExp(" +
        JSON.stringify(bad[0]) +
        ", " +
        JSON.stringify(bad[1]) +
        "): " +
        error.constructor.name,
    )
  }
}

const withIndices = /(?<word>b+)(c)?/d.exec("abbd")
console.log(JSON.stringify(withIndices.indices), JSON.stringify(withIndices.indices.groups))
console.log(
  RegExp.prototype.flags !== undefined,
  Object.prototype.toString.call(/x/),
  typeof RegExp.prototype.global,
)
console.log(/[/]/.source, /\d/.toString(), /a/g.lastIndex)

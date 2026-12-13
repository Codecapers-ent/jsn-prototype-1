//
// Unicode mode: the u flag matches code points and allows property escapes such as \p{L}, and the
// v flag adds set operations (intersection &&, subtraction --) and string properties in classes.
//

console.log("aé😀Ж1".match(/\p{L}/gu).join(","))
console.log("Ωmega αβγ".match(/\p{Script=Greek}+/gu).join(","))
console.log("a1٣".match(/\p{Nd}/gu).join(","), /\P{L}/u.exec("ab-")[0])
console.log(/^\p{Lu}\p{Ll}+$/u.test("Hello"), /\p{Emoji_Presentation}/u.test("😀"))
console.log(/[\p{L}--[a-z]]/v.test("a"), /[\p{L}--[a-z]]/v.test("Q"))
console.log("abc123".match(/[\w&&\d]/gv).join(""), "x-y_z".match(/[[a-z]--[y]]/gv).join(""))
console.log(/[\q{abc|d}]/v.exec("xxabc")[0], /^\p{RGI_Emoji}$/v.test("👍🏽"))
console.log(
  /\u{61}/u.test("a"),
  /\u{61}/.test("a"),
  /[😀-😂]/u.test("😁"),
  "😀".match(/./gu).length,
  "😀".match(/./g).length,
)
console.log(/\w/iu.test("ſ"), /\w/i.test("ſ"), /K/i.test("k"), /K/iu.test("k"))
try {
  new RegExp("\\p{L}")
  console.log("no u flag: \\p is a plain p")
} catch (error) {
  console.log(error.constructor.name)
}
try {
  new RegExp("\\p{NotAProperty}", "u")
} catch (error) {
  console.log("unknown property: " + error.constructor.name)
}

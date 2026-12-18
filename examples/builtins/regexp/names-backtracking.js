//
// Group names written with \u escapes, backreferences to a name that groups in different
// alternatives share, the d flag's indices.groups in source order, lastIndex inside a
// surrogate pair, and repeats of groups over long input.
//

console.log(/(?<\u0061b>x)\k<ab>/.exec("xx").groups)
console.log(/(?<\u{1D49C}>y)/u.exec("y").groups)

console.log(/(?:(?<x>a)|(?<x>b))\k<x>/.exec("bb"))
console.log(/(?:(?:(?<x>a)|(?<x>b))\k<x>){2}/.exec("aabb"))
console.log(/(?:(?<x>a)|(?<y>a)(?<x>b))(?:(?<z>c)|(?<z>d))/d.exec("abd").indices.groups)

const smile = /\u{1F600}/gu
smile.lastIndex = 1
console.log(smile.exec("\u{1F600}").index, smile.lastIndex)
const sticky = /./uy
sticky.lastIndex = 1
console.log(sticky.exec("\u{1F600}x")[0].length)

const runs = "ab".repeat(100000)
console.log(/^(?:ab|a)*$/.test(runs), /^(?:ab)*?$/.test(runs), /^(?:ab)*a$/.test(runs))
const family = "\u{1F468}\u200D\u{1F469}\u200D\u{1F467}".repeat(5000)
console.log(/^\p{RGI_Emoji}+$/v.test(family))


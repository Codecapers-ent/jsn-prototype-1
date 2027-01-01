//
// Matches that need a lot of backtracking: a repeated group over a long text, a pattern that
// tries many thousands of ways to split the text, and repeats and lookarounds with many groups, which
// put every one of them back.
//

const pairs = "ab".repeat(300000)
console.log(/(ab)*/.exec(pairs)[0].length, /(ab)*/.exec(pairs)[1])
console.log(/^(?:(a)|(b))*?$/.exec(pairs).slice(1))
console.log("x".repeat(200000).replace(/(x)+/g, "[$1]"))
console.log("ab,".repeat(50000).split(/(?:(a)|b|,)+/).length)

const letters = "a".repeat(18)
console.log(/^(?:(a+)+b|a{18}c)/.exec(letters + "c")[0].length)

const groups = "(a)".repeat(70)
const row = "a".repeat(70)
console.log(new RegExp(`(?:${groups}b)*`).exec(`${row}b${row}`).lastIndexOf("a"))
console.log(new RegExp(`(?:(?!${groups}b)a)*`).exec(row).lastIndexOf("a"))
console.log(new RegExp(`(?=${groups})b|a`).exec(row).lastIndexOf("a"))
console.log(new RegExp(`(?=${groups})a`).exec(row).lastIndexOf("a"))

//
// Searches that go back to the start of a long text from a lookbehind, or that can only match at
// its end. Each position is ruled out by the characters a match has to start with, or by how far
// from the end it can be, so none of them takes the square of the text's length.
//

const text = "x".repeat(200000)
console.log(/(?<=^x*)y/.exec(text + "y").index)
console.log(/(?<=^x*)z/.exec(text))
console.log(/(?<=^x*)$/.exec(text).index)
console.log(/(?<=^x*)x{3}$/.exec(text).index)
console.log(/(?<=^\w*)(?:b|[c-e])/.exec(text + "d").index)
console.log((text + "y" + text).split(/(?<=^x*)y/).map((part) => part.length))
console.log((text + "yy").replace(/(?<=^x*)y/g, "!").slice(-3))

//
// The same rules on short texts, where a match can take nothing, start with an optional part or
// end before the last line.
//
console.log(/a*$/.exec("baa").index, /(?:a|bc)$/.exec("abcbc").index, /(?:a$|b)/.exec("bca").index)
console.log(/$/m.exec("one\ntwo").index, /(?m:$)/.exec("one\ntwo").index, /(?-m:$)/m.exec("one\ntwo").index)
console.log(/.$/u.exec("a😀").index, /^.$/su.exec("😀").index, /\b$/.exec("a b").index)
console.log(/(a)?\1$/.exec("aaa").index, /(?=b)b?$/.exec("ab").index, /x?(?=y)/.exec("aay").index)
const sticky = /b$/y
sticky.lastIndex = 1
console.log(sticky.exec("abb"), sticky.lastIndex)
const global = /\w$/g
console.log("abc".match(global), global.lastIndex)

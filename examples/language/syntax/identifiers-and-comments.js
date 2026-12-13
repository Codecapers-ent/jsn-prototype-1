#!/usr/bin/env jsn
// Uses a hashbang line, Unicode identifiers, escapes in names, reserved words as property names and comments.
const café = "coffee"
const π = Math.PI
const $dollar = "dollar"
const _underscore = "underscore"
const abc = "escaped identifier"
const 変数 = "variable in Japanese"
console.log(café, π.toFixed(5), $dollar, _underscore, abc, 変数)

const reserved = { if: 1, class: 2, new: 3, return: 4, default: 5, let: 6, await: 7, yield: 8 }
console.log(reserved.if + reserved.class + reserved.new + reserved.return, reserved.default, reserved.let, reserved.await, reserved.yield)

class Keywords {
  static delete() {
    return "a method named delete"
  }
  get() {
    return "a method named get"
  }
  set = "a field named set"
  static = "a field named static"
}
console.log(Keywords.delete(), new Keywords().get(), new Keywords().set, new Keywords().static)

const of = [1, 2]
for (const let_ of of) {
  console.log("of as a variable name:", let_)
}
const async = "async as a name"
const get = "get as a name"
console.log(async, get)

/* A block comment
   over several lines */
const afterComment = /* inline */ "after comment" // trailing comment
console.log(afterComment)
console.log(1 /* comments */ + /* between */ 2)
const division = 10 / 2 / 5
console.log("division, not a regular expression:", division)

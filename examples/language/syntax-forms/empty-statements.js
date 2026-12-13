// Uses empty statements: a lone `;`, empty bodies for for, while, do-while, for-of and for-in loops, and an `if` whose branch is empty.
;;;
let i
for (i = 0; i < 5; i++);
console.log("for with an empty body leaves i at", i)

const queue = [3, 1, 4, 1, 5]
let taken = 0
function next() {
  if (queue.length === 0) return false
  taken += queue.shift()
  return true
}
while (next());
console.log("while (next()); took a total of", taken)

let tries = 0
do; while (++tries < 4)
console.log("do-while with an empty body ran", tries, "times")

let lastLetter
for (lastLetter of "abc");
console.log("for-of with an empty body ends on", lastLetter)

let lastKey
for (lastKey in { first: 1, second: 2 });
console.log("for-in with an empty body ends on", lastKey)

let checked = 0
function check() {
  checked++
  return true
}
if (check());
if (!check()); else;
console.log("if with empty branches still ran the condition", checked, "times")

function onlyEmpty() {
  ;
}
console.log("a function body of only `;` returns", onlyEmpty())

label: ;
console.log("a labelled empty statement runs", "and the program carries on")

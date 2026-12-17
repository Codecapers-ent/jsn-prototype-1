//
// util.diff: the differences between two strings or two arrays of strings, as node's Myers
// diff gives them, the errors for other inputs, and that changing a built-in afterwards does
// not change how the diff works, since node's modules reach built-ins through primordials.
//

import util from "node:util";

console.log(JSON.stringify(util.diff("abc", "abd")));
console.log(JSON.stringify(util.diff(["a", "b", "c"], ["a", "c", "d"])));
console.log(JSON.stringify(util.diff("same", "same")));
console.log(JSON.stringify(util.diff("", "x")));
console.log(JSON.stringify(util.diff(["a", "b"], ["a", "b", "c", "d"])));
for (const args of [[1, "x"], ["x", [1]], [null, "x"]]) {
  try {
    util.diff(args[0], args[1]);
    console.log("no throw");
  } catch (error) {
    console.log(error.name, error.code, error.message);
  }
}
const push = Array.prototype.push;
Array.prototype.push = () => {
  throw new Error("changed");
};
try {
  console.log(JSON.stringify(util.diff(["a"], ["b"])));
} finally {
  Array.prototype.push = push;
}

//
// Array.prototype.splice removes and inserts elements in place and returns what it removed, and
// slice copies a range. Negative positions count from the end.
//

const letters = ["a", "b", "c", "d", "e"]
console.log(letters.slice(1, 3).join(""), letters.slice(-2).join(""), letters.slice(3, 1).length)
console.log(letters.slice().join(""), letters.slice(-100, 100).join(""))

const removed = letters.splice(1, 2)
console.log(removed.join(""), letters.join(""))
letters.splice(1, 0, "x", "y")
console.log(letters.join(""))
letters.splice(-1, 1, "z")
console.log(letters.join(""))
const tail = letters.splice(2)
console.log(tail.join(""), letters.join(""))
console.log(letters.splice().length, letters.splice(0, 0).length, letters.join(""))

const numbers = [1, 2, 3, 4, 5, 6]
numbers.splice(1, Infinity, 9)
console.log(numbers.join(","))

const fromArguments = (function () {
  return Array.prototype.slice.call(arguments, 1)
})(1, 2, 3)
console.log(fromArguments.join(","))

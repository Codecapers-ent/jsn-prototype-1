//
// An error that no catch handles ends the program with exit code 1, after the output printed
// before the throw.
//

console.log("before the throw")
function fail() {
  throw new TypeError("nobody catches this")
}
fail()
console.log("never printed")

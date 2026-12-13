// Throws a plain string that no catch handles after a finally block runs, so the program exits with code 1.
function work() {
  try {
    console.log("working")
    throw "stopped without an Error object"
  } finally {
    console.log("cleaning up in finally")
  }
}
work()
console.log("never printed")

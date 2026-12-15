// Behaviour: process.stdout.write and process.stderr.write
//
// Writes text without a line break, then a line break.
//

process.stdout.write("no newline, ")
process.stdout.write("then one\n")
process.stderr.write("to standard error\n")
console.log(typeof process.stdout.isTTY)

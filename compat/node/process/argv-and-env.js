// Behaviour: process.argv, process.env and process.platform
//
// The program can read its arguments, its environment and where it runs.
//

console.log(Array.isArray(process.argv), process.argv.length >= 1)
console.log(typeof process.env.PATH, process.env.SURELY_NOT_SET_ANYWHERE)
console.log(["linux", "darwin", "win32"].includes(process.platform), typeof process.pid)
console.log(typeof process.cwd(), process.exitCode)

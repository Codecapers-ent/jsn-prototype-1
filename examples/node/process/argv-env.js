//
// process.argv, argv0, execPath and env: argv holds the executable's path and then
// the program's arguments, so it has at least one entry of text, and env reads,
// writes and deletes variables, converting values to text as node does.
//

import { argv, argv0, env, execPath } from "node:process"

console.log(argv === process.argv, env === process.env, execPath === process.execPath)
console.log(argv.length >= 1, typeof argv[0], typeof argv0, typeof execPath)
console.log(argv[0] === execPath, Object.getOwnPropertyDescriptor(process, "argv0").writable)

process.env.JSN_EXAMPLE = "one"
console.log(process.env.JSN_EXAMPLE, "JSN_EXAMPLE" in process.env)
process.env.JSN_EXAMPLE = 42
console.log(process.env.JSN_EXAMPLE, typeof process.env.JSN_EXAMPLE)
console.log(Object.keys(process.env).includes("JSN_EXAMPLE"))
console.log(Object.getOwnPropertyDescriptor(process.env, "JSN_EXAMPLE").enumerable)
delete process.env.JSN_EXAMPLE
console.log(process.env.JSN_EXAMPLE, "JSN_EXAMPLE" in process.env)
process.env[""] = "ignored"
process.env["A=B"] = "ignored"
console.log(process.env[""], process.env["A=B"], typeof process.env.toString)
try {
  process.env[Symbol("x")] = "y"
} catch (error) {
  console.log(error.constructor.name)
}
try {
  Object.defineProperty(process.env, "JSN_EXAMPLE", { value: "x", enumerable: false })
} catch (error) {
  console.log(error.code)
}

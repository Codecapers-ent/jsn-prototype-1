//
// Exports names in every declaration form: const, let, var, function, generator, async function,
// class, destructuring patterns and an export list with renames and string names.
//

//
// A constant exported by its declaration.
//
export const pi = 3.14159

//
// A let binding exported by its declaration.
//
export let version = "1.0"

//
// A var binding exported by its declaration.
//
export var legacy = "var export"

//
// Adds two numbers, exported by its declaration.
//
export function add(left, right) {
  return left + right
}

//
// Yields the numbers from 1 up to the limit, exported by its declaration.
//
export function* upTo(limit) {
  for (let value = 1; value <= limit; value += 1) {
    yield value
  }
}

//
// Resolves to the value, exported by its declaration.
//
export async function later(value) {
  return value
}

//
// Holds a name, exported by its declaration.
//
export class Tag {
  //
  // Stores the name.
  //
  constructor(name) {
    this.name = name
  }
}

//
// Each name in the patterns becomes its own export.
//
export const {
  width,
  height: tall,
} = {
  width: 640,
  height: 480,
}
export const [first, , third, ...rest] = ["one", "two", "three", "four", "five"]

const internal = "a value with several export names"
const spaced = "a value exported under a string name"

export { internal as external, internal as alias, spaced as "b c", spaced as "🙂" }

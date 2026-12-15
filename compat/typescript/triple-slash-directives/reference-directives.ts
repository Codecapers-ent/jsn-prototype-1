// Triple-slash reference directives
//
// Triple-Slash Directives: the directives are comments, so they change nothing at run time.
/// <reference lib="es2022" />
/// <reference types="this-type-package-does-not-exist" />

const values: number[] = [1, 2, 3]
console.log(values.at(-1), Object.hasOwn({ a: 1 }, "a"))

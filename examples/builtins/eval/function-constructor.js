//
// The Function constructor, and the constructors of the other function kinds, build functions from
// strings at run time. Those functions run in the global scope, so they cannot see module
// variables.
//

const add = new Function("a", "b", "return a + b")
console.log(add(2, 3), add.name, add.length, typeof add)
console.log(Function("return 'called without new'")())
console.log(new Function("a, b", "c", "return [a, b, c].join('-')")(1, 2, 3))
console.log(new Function("...values", "return values.length")(1, 2, 3, 4))
console.log(new Function("x = 10", "return x * 2")())
console.log(new Function()(), new Function().length)
console.log(add.toString())

const moduleOnly = "hidden from Function"
console.log(new Function("return typeof moduleOnly")())
console.log(new Function("return this")() === globalThis)
console.log(new Function("'use strict'; return this")())

const AsyncFunction = async function () {}.constructor
const GeneratorFunction = function* () {}.constructor
const AsyncGeneratorFunction = async function* () {}.constructor
console.log(AsyncFunction.name, GeneratorFunction.name, AsyncGeneratorFunction.name)
const asyncDouble = new AsyncFunction("value", "return await value * 2")
console.log(await asyncDouble(Promise.resolve(21)))
const range = new GeneratorFunction("limit", "for (let i = 0; i < limit; i++) yield i")
console.log([...range(4)].join(","))
const asyncRange = new AsyncGeneratorFunction("yield 'async'; yield 'generator'")
for await (const value of asyncRange()) {
  console.log(value)
}

for (const [parameters, body] of [
  ["a b", "return 1"],
  ["", "return ("],
  ["", "}"],
]) {
  try {
    new Function(parameters, body)
  } catch (error) {
    console.log(JSON.stringify([parameters, body]) + ": " + error.constructor.name)
  }
}

const operators = ["+", "-", "*", "/", "%", "**"]
const calculators = operators.map((operator) => new Function("a", "b", `return a ${operator} b`))
console.log(calculators.map((calculate) => calculate(7, 2)).join(" "))

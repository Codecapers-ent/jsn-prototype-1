//
// The Function constructor and the constructors of async, generator and async generator
// functions compile source text at run time. jsn compiles programs ahead of time, so each throws
// an EvalError, as the global eval function does. Function with no arguments still makes an empty
// function, because there is no source text to compile.
//

const AsyncFunction = async function () {}.constructor
const GeneratorFunction = function* () {}.constructor
const AsyncGeneratorFunction = async function* () {}.constructor
console.log(AsyncFunction.name, GeneratorFunction.name, AsyncGeneratorFunction.name)

for (const make of [
  () => new Function("a", "b", "return a + b"),
  () => Function("return 1"),
  () => new AsyncFunction("value", "return await value"),
  () => new GeneratorFunction("yield 1"),
  () => new AsyncGeneratorFunction("yield 1"),
]) {
  try {
    make()
    console.log("no error")
  } catch (error) {
    console.log(error instanceof EvalError, error.name, error.message)
  }
}

const empty = new Function()
console.log(typeof empty, empty(), empty.length, empty.name)

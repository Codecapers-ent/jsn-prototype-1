// The global eval function, reached by an indirect call, throws an EvalError: jsn compiles
// programs ahead of time. A property named eval, and other uses of the name, stay fine.
for (const call of [() => (0, eval)("1 + 1"), () => globalThis.eval(42)]) {
  try {
    call()
    console.log("no error")
  } catch (error) {
    console.log(error instanceof EvalError, error.name, error.message)
  }
}
const tools = { eval: (text) => `tools.eval(${text})` }
console.log(tools.eval("x"), typeof eval, eval.name, eval.length)

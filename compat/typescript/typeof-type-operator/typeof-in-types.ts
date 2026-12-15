// The typeof type operator and ReturnType
//
// Typeof Type Operator: `typeof value` in a type is erased; typeof in an expression still runs.

const defaults = { retries: 3, verbose: false }
type Options = typeof defaults
function make(): ReturnType<() => Options> {
  return { ...defaults, verbose: true }
}
console.log(typeof defaults, JSON.stringify(make()))

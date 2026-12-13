// A direct call of eval is a compile-time error: jsn compiles programs ahead of time, so it has no
// compiler at run time for source text in the caller's scope.
const value = 1
console.log(eval("value + 1"))

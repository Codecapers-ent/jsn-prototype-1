// Spread in arrays, calls, `new` and objects, and rest in parameters.
x = [...a]
x = [...a, ...b]
x = [1, ...a, 2]
x = [...a, , ...b]
f(...a)
f(a, ...b, c)
f(...a, ...b,)
new C(...args)
o.m(...[1, 2])
x = { ...a }
x = { ...a, b: 1, ...c }
x = { ...{ nested: true } }
x = [...f(), ...g()]
function h(...args) {}
const k = (...args) => args

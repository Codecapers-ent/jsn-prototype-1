// Arrow functions with a name, a parameter list or async, and an expression or block body. A
// line that starts with `(` continues the line before it, so those lines start with `;`.
a => a
;(a) => a
;() => 1
;(a, b) => a + b
;(a, b,) => a
;(a = 1, { b }, [c], ...d) => d
a => { return a }
a => ({ object: true })
a => b => c => a + b + c
async a => await a
async (a, b) => await a
async () => {}
async x => { for await (const y of x) {} }
;() => () => {}
f(a => a, (b) => b)
x = y => y ? 1 : 2
x = (y) => (z) => z
x = async => async
x = (async) => async
x = async (async) => async
x = () => {}
;({ a = 1, b: { c } }) => a + c
;([a, , b], { length }) => b
x = async ({ a }, [b] = []) => a
x = (a, { b } = {}, ...[c]) => c

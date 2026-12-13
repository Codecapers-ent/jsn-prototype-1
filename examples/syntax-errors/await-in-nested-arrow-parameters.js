// An arrow function's parameters cannot use `await`, even inside an async function.
async function f() { const g = (x = await 1) => x }

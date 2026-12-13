// An async function's parameters cannot hold `await`.
async function f(x = await 1) {}

// An async arrow function's parameters cannot use `await`.
const f = async (x = await 1) => x

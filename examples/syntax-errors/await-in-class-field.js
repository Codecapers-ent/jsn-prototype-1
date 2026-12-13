// A class field initializer inside an async function cannot use `await`.
async function f() {
  class C { x = await 1 }
}

// Async functions, methods and arrows with `await` and `for await`.
async function load(url) {
  const response = await fetch(url)
  const body = await response.json()
  return await body
}
async function loops(stream) {
  for await (const chunk of stream) {}
  for await (let chunk of stream) {}
  for await (chunk of stream) {}
  for await (const [key, value] of entries) {}
}
const object = {
  async method() { await 1 },
  async [key]() {},
  async "string"() {},
  async 1() {},
  async *generator() {},
  async: 1,
  async() { return "method named async" },
}
const arrow = async () => await value
const arrowWithBlock = async (a) => { await a }
async function nested() {
  await (async () => { await inner })()
  await await value
  x = await a + await b
  x = -(await a)
  x = typeof await a
  x = (await a)?.b
  x = await import("./module.js")
  x = [await a, ...(await b)]
}
async function awaitInCondition() {
  if (await test()) {}
  while (await test()) {}
  return await test() ? 1 : 2
}

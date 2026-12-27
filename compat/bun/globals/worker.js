// Behaviour: the Worker global, with messages both ways
//
// Starts a worker from a URL and trades messages with it.
//

const worker = new Worker(new URL("./worker/echo.js", import.meta.url).href)
const { promise, resolve } = Promise.withResolvers()
worker.onmessage = event => {
  console.log(event.data.twice, event.data.isMainThread)
  worker.terminate()
}
worker.addEventListener("close", () => resolve("closed"))
worker.postMessage({ value: 20 })
console.log(await promise)

//
// The worker of ../worker.js: answers each message with twice its value.
//

self.onmessage = event => {
  postMessage({ twice: event.data.value * 2, isMainThread: Bun.isMainThread })
}

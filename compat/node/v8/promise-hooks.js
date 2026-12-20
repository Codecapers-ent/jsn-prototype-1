// Behaviour: v8.promiseHooks
//
// Calls the init, settled, before and after hooks around promises in node's order.
//

import { promiseHooks } from "node:v8"

setTimeout(() => {
  const ids = new Map()
  const id = (promise) => ids.get(promise) ?? ids.set(promise, ids.size + 1).get(promise)
  const log = []
  const stop = promiseHooks.createHook({
    init: (promise, parent) => log.push(`init ${id(promise)} ${parent ? id(parent) : "-"}`),
    settled: (promise) => log.push(`settled ${id(promise)}`),
    before: (promise) => log.push(`before ${id(promise)}`),
    after: (promise) => log.push(`after ${id(promise)}`),
  })
  Promise.resolve(1).then((value) => value + 1)
  setTimeout(() => { stop(); console.log(log.join(" ")) }, 1)
}, 1)

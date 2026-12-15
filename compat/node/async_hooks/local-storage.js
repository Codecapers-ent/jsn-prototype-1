// Behaviour: AsyncLocalStorage
//
// Keeps a value for the work started inside run, across awaits and timers.
//

import { AsyncLocalStorage } from "node:async_hooks"

const storage = new AsyncLocalStorage()
await storage.run({ id: 1 }, async () => {
  await new Promise(resolve => setTimeout(resolve, 1))
  console.log("inside", storage.getStore().id)
  setTimeout(() => console.log("timer", storage.getStore().id), 1)
})
console.log("outside", storage.getStore())

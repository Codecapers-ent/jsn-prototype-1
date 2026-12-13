//
// A module that waits for nothing, imported after a.js. It runs while b.js waits for its timer, so
// its lines come before the end of b.js. Run alone as the entry, it only prints its own lines and
// queues a microtask, which runs after them.
//

console.log("c.js start")
queueMicrotask(() => console.log("c.js: its microtask runs"))

//
// The label this module gives to the module that imports it.
//
export const cLabel = "c.js did not wait"

console.log("c.js end")

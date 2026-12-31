//
// Imports waits.js with import() without waiting for it. A module that is already running because
// another module imports it gives its namespace at once, even while it waits at a top-level await.
//

console.log("asks-while-waiting.js starts")

import("./waits.js").then((namespace) => {
  console.log(`asks-while-waiting.js has waits.js: ${namespace.stage}`)
})

// import.meta
//
// Each module has its own import.meta object with a file URL, and import.meta.resolve gives the
// URL of a specifier.
//

import { meta } from "./lib.js"

console.log(typeof import.meta, Object.getPrototypeOf(import.meta) === null)
console.log(import.meta.url.startsWith("file:///"), import.meta.url.endsWith("/main.js"))
console.log(meta !== import.meta, meta.url.endsWith("/lib.js"))
console.log(typeof import.meta.resolve)
console.log(import.meta.resolve?.("./lib.js") === meta.url)

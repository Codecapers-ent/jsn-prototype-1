// Reads import.meta, an object each module gets with the file URL of that module.
console.log(typeof import.meta, typeof import.meta.url)
console.log("a file URL:", import.meta.url.startsWith("file:///"))
console.log("ends with the module's own name:", import.meta.url.endsWith("/import-meta/main.js"))
console.log("the same object each time:", import.meta === import.meta)
import.meta.custom = "modules can add properties"
console.log(import.meta.custom)

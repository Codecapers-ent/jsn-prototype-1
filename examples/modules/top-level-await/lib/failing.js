//
// Awaits a promise that rejects at its top level, so the import() of it rejects.
//

console.log("failing.js starts")
await Promise.reject(new Error("failing.js could not finish"))
console.log("never printed")

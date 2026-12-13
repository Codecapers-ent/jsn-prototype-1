//
// Throws while it runs, so every import() of it rejects with the same error.
//

console.log("broken.js runs once and throws")
throw new Error("broken.js failed to load")

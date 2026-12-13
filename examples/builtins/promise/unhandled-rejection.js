//
// A rejected promise with no handler ends the program with exit code 1 once the microtasks run
// out, after the synchronous code and the handled reactions have printed.
//

Promise.resolve().then(() => console.log("handled reaction runs"))
Promise.reject(new Error("nobody handles this"))
console.log("synchronous code finishes")

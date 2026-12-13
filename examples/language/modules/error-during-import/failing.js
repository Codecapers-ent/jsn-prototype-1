// Prints a line, then throws while the module body runs, which stops the whole program.
console.log("failing.js starts")
export const value = 1
throw new Error("failing.js could not finish")

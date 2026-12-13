//
// Runs only when dynamic-import.js imports it with import(), long after the static imports ran.
//

console.log("lazy.js runs only when import() loads it")

//
// The value the importer prints.
//
export const greeting = "hello from lazy.js"

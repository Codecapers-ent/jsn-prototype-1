//
// A module that other modules name by relative paths and by URLs. It runs once whatever names it.
//

console.log(`counter.js runs as ${import.meta.url.split("/").at(-1)}`)

export const counter = { count: 0 }

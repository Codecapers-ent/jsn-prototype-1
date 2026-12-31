//
// Counts how many times it runs, once for each URL that names it.
//
globalThis.instances = (globalThis.instances ?? 0) + 1
console.log(`instance.js runs as ${import.meta.url.split("/").at(-1)}, file name ${import.meta.filename.split(/[\\/]/).at(-1)}`)
export const number = globalThis.instances

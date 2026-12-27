// Behaviour: import.meta's dir, file, path, env and require
//
// Prints what import.meta gives of this module, and loads a CommonJS file.
//

console.log(import.meta.file, import.meta.path === import.meta.dir + "/" + import.meta.file)
console.log(import.meta.main, import.meta.env.PATH === process.env.PATH)
console.log(import.meta.dirname === import.meta.dir, import.meta.filename === import.meta.path)
console.log(import.meta.require("./data/common.cjs").name)

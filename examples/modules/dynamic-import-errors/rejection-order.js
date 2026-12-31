//
// Starts several import() calls at once, of modules that fail in different ways and of modules that
// load, and prints them in the order their promises settle, with how many jobs each took. node's
// loader rejects an import() that fails while its modules load before one that fails to link or to
// run, whichever call came first.
//

console.log("rejection-order.js starts")

let jobs = 0

//
// Prints when the import() promise settles.
//
function note(description, promise) {
  return promise.then(
    () => console.log(`after ${jobs} jobs: ${description} loaded`),
    (error) => console.log(`after ${jobs} jobs: ${description} rejected, ${error.name}`),
  )
}

const settled = Promise.all([
  note("a missing export", import("../link-errors/missing-export.js")),
  note("a module that throws", import("../dynamic-import/lib/broken.js")),
  note("a module that loads", import("../dynamic-import/lib/math.js")),
  note("a syntax error", import("../../syntax-errors/duplicate-function-declaration.js")),
  note("JSON without a type", import("./data/value.json")),
  note("options that are a number", import("./data/value.json", 1)),
  note("a source phase import", import.source("./data/plain.js")),
  note("a module of the Node.js API", import("node:path")),
])
while (jobs < 12) {
  await null
  jobs += 1
}
await settled

console.log("rejection-order.js ends")

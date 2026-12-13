//
// Calls an async function that throws after an await and never handles its promise, so the
// program ends with exit code 1 once that rejection is left without a handler.
//

//
// Throws after one await, so the rejection happens in a later microtask.
//
async function saveDocument(name) {
  console.log(`saving ${name}`)
  await null
  console.log("the save fails")
  throw new Error(`could not save ${name}`)
}

saveDocument("notes.txt")
console.log("the caller forgot to await the save")

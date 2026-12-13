//
// Calls import() with a specifier whose conversion to a string throws. The conversion happens
// inside import(), so the call does not throw: it returns a promise that rejects with the error
// the conversion threw.
//

console.log("specifier-to-string-throws.js starts")

const specifier = {
  toString() {
    throw new Error("the specifier cannot be a string")
  },
}

let promise
try {
  promise = import(specifier)
  console.log("import() did not throw synchronously")
} catch (error) {
  console.log(`import() threw synchronously: ${error.message}`)
}

try {
  await promise
  console.log("never printed")
} catch (error) {
  console.log(`rejected with ${error.message}`)
}

console.log("specifier-to-string-throws.js goes on after the rejection")

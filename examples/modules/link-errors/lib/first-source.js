//
// Exports sharedName, as second-source.js does, so the name is ambiguous in two-star-exports.js,
// which re-exports both with `export *`. It prints a line when it runs, which it never does in the
// link errors.
//

console.log("first-source.js runs")

//
// A name that second-source.js exports too.
//
export const sharedName = "first"

//
// Re-exports every name of first-source.js and second-source.js. Both export sharedName, so
// sharedName is ambiguous here: a module that imports it by name fails to link. A namespace import
// of this module, or `export *` from it, would leave sharedName out instead.
//

export * from "./first-source.js"
export * from "./second-source.js"

console.log("two-star-exports.js runs")

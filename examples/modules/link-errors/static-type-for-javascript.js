//
// Re-exports from a JavaScript module with the type of a JSON module, which node's loader refuses
// with ERR_IMPORT_ATTRIBUTE_TYPE_INCOMPATIBLE before any module runs.
//

export * from "./lib/first-source.js" with { type: "json" }

console.log("never printed")

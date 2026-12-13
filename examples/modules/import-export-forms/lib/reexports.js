//
// Passes on names from other modules without importing them into its own scope: single names,
// renamed names, string names, default exports, every name with export * and a namespace with
// export * as.
//

export { add, pi as PI } from "./named.js"
export { "b c" as "x y", "b c" as fromString } from "./named.js"
export { default } from "./default-function.js"
export { default as Point } from "./default-class.js"
export * from "./more.js"
export * as namedNamespace from "./named.js"

//
// A name this module declares itself beside the names it passes on.
//
export const own = "declared in reexports.js"

//
// Combines alpha.js, beta.js and alpha-again.js with export *, and declares one name of its own
// that wins over the one export * would bring in.
//

export * from "./alpha.js"
export * from "./beta.js"
export * from "./alpha-again.js"

//
// Declared here, so it wins over the name of alpha.js.
//
export const overridden = "declared in star.js"

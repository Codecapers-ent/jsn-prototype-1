//
// Exports names that star.js passes on with export *. The name both shares with beta.js is
// ambiguous there.
//

//
// A name beta.js exports too.
//
export const both = "both from alpha.js"

//
// A name only this module declares.
//
export const onlyAlpha = "only in alpha.js"

//
// A name star.js declares too, so its own declaration wins over this one.
//
export const overridden = "overridden from alpha.js"

//
// A default export, which export * leaves out.
//
export default "default of alpha.js"

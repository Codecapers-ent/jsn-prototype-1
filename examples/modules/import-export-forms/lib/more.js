//
// Exports names that reexports.js passes on with export *.
//

//
// A name only this module exports.
//
export const extra = "from more.js through export *"

//
// Returns its argument in upper case.
//
export function shout(text) {
  return text.toUpperCase()
}

//
// A default export, which export * leaves out.
//
export default "the default of more.js"

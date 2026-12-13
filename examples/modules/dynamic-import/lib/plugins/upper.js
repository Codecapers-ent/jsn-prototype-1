//
// One of two plugins that dynamic-import.js chooses between at run time.
//

//
// Returns the text in upper case.
//
export function transform(text) {
  return text.toUpperCase()
}

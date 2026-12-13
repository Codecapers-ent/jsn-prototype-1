//
// One of two plugins that dynamic-import.js chooses between at run time.
//

//
// Returns the text with its characters in reverse order.
//
export function transform(text) {
  return [...text].reverse().join("")
}

//
// Exports math functions that dynamic-import.js loads with import() and with a static import.
//

console.log("math.js runs when it is first imported")

//
// Returns the square of the number.
//
export function square(number) {
  return number * number
}

//
// The default export, which import() puts on the namespace as default.
//
export default "the default of math.js"

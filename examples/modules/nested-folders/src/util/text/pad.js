//
// Pads text to a width. It sits three folders down and imports config.js from the root.
//

import { separator } from "../../../config.js"

console.log("util/text/pad.js runs")

//
// Returns the text padded with spaces on the right to the width.
//
export function padRight(text, width) {
  return String(text).padEnd(width, " ")
}

//
// Joins the fields with the separator from config.js.
//
export function joinFields(fields) {
  return fields.join(separator)
}
